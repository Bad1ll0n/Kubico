import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../l10n/strings.dart';
import '../notifications/open_notification.dart';
import '../realtime/coalesced_reload.dart';
import '../realtime/household_realtime.dart';
import '../session/session_controller.dart';
import 'calendar_event_editor.dart';
import 'calendar_feed_dialog.dart' deferred as feed;
import 'care_words.dart' show describeOutside;
import 'outside_calendars_screen.dart' deferred as outside;
import 'calendar_people.dart';
import 'calendar_privacy.dart';
import 'calendar_reminder.dart';
import 'calendar_week_grid.dart';
import 'dates_pt.dart';
import 'deferred.dart';
import 'design/components.dart';
import 'design/house.dart';
import 'payment_amounts.dart';
import 'payments_view.dart' show describeDue, paymentIcon;
import 'room_status.dart';
import 'theme.dart';

enum CalendarMode {
  day('Dia'),
  week('Semana'),
  month('Mês');

  const CalendarMode(this._label);
  final String _label;

  String get label => _label.tr;
}

/// Primeiro e último dia (inclusive) de cada vista. As semanas começam à segunda-feira
/// e o mês mostra sempre seis semanas completas.
(DateTime, DateTime) visibleRange(CalendarMode mode, DateTime focused) {
  final day = DateUtils.dateOnly(focused);
  switch (mode) {
    case CalendarMode.day:
      return (day, day);
    case CalendarMode.week:
      final monday = DateTime(day.year, day.month, day.day - day.weekday + 1);
      return (monday, DateTime(monday.year, monday.month, monday.day + 6));
    case CalendarMode.month:
      final start = DateTime(day.year, day.month, 2 - DateTime(day.year, day.month).weekday);
      return (start, DateTime(start.year, start.month, start.day + 41));
  }
}

/// O dia em foco depois de avançar ([delta] = 1) ou recuar (-1) uma vista.
DateTime shiftFocus(CalendarMode mode, DateTime focused, int delta) => switch (mode) {
  CalendarMode.day => DateTime(focused.year, focused.month, focused.day + delta),
  CalendarMode.week => DateTime(focused.year, focused.month, focused.day + 7 * delta),
  CalendarMode.month => DateTime(focused.year, focused.month + delta),
};

/// Título da vista: "Outubro de 2026", "12 – 18 de outubro" ou "Terça-feira, 20 de outubro".
String rangeTitle(CalendarMode mode, DateTime focused) {
  final (first, last) = visibleRange(mode, focused);
  return switch (mode) {
    CalendarMode.day => formatLongDate(focused),
    CalendarMode.week when first.month == last.month => '${first.day} – ${formatDayMonth(last)}',
    CalendarMode.week => '${formatDayMonth(first)} – ${formatDayMonth(last)}',
    CalendarMode.month => capitalize('${monthName(focused.month)} de ${focused.year}'.tr),
  };
}

/// Os dias de [first] a [last], inclusive.
List<DateTime> daysIn(DateTime first, DateTime last) {
  return [for (var d = first; !d.isAfter(last); d = DateTime(d.year, d.month, d.day + 1)) d];
}

/// Texto curto da repetição, ex.: "Todas as semanas (ter, qui) até 31/12/2026".
String describeRecurrence(Recurrence r) {
  final base = r.interval == 1 ? r.frequency.label : 'De ${r.interval} em ${r.interval} ${r.frequency.unit}'.tr;
  final text = StringBuffer(base);
  if (r.frequency == RecurrenceFrequency.weekly && r.weekdays.isNotEmpty) {
    final days = [...r.weekdays]..sort();
    text.write(' (${days.map((d) => weekdayShortNames[d - 1]).join(', ')})');
  }
  if (r.until != null) text.write(' até ${formatShortDate(r.until!)}'.tr);
  if (r.count != null) text.write(', ${r.count} vezes'.tr);
  return text.toString();
}

/// A que ocorrências de um evento que se repete se aplica uma alteração.
enum RecurringScope {
  onlyThis('Só este evento'),
  following('Este e os seguintes'),
  all('Todos os eventos');

  const RecurringScope(this._label);
  final String _label;

  String get label => _label.tr;
}

int _daysBetween(DateTime a, DateTime b) =>
    DateTime.utc(b.year, b.month, b.day).difference(DateTime.utc(a.year, a.month, a.day)).inDays;

/// Para "todos os eventos": o editor mostrou a [occurrence] escolhida, por isso a série muda com o mesmo desvio
/// (passar esta ocorrência das 18:00 para as 19:00 passa todas para as 19:00).
CalendarEventDraft draftForSeries(CalendarEventDraft edited, CalendarEvent series, CalendarOccurrence occurrence) {
  if (edited.isAllDay && series.isAllDay) {
    final shift = _daysBetween(occurrence.startDate!, edited.start);
    final span = _daysBetween(edited.start, edited.end);
    final first = series.startDate!;
    final start = DateTime(first.year, first.month, first.day + shift);
    return edited.copyWith(start: start, end: DateTime(start.year, start.month, start.day + span));
  }
  if (!edited.isAllDay && !series.isAllDay) {
    final start = series.startsAt!.add(edited.start.difference(occurrence.startsAt!));
    return edited.copyWith(start: start, end: start.add(edited.end.difference(edited.start)));
  }

  // Passou de dia inteiro para hora marcada (ou o contrário): fica no primeiro dia da série, com as horas novas.
  final first = series.startDate ?? series.startsAt!;
  final start = DateTime(first.year, first.month, first.day, edited.start.hour, edited.start.minute);
  if (edited.isAllDay) {
    // Em dias, não em horas: no dia da mudança de hora de outubro, "+ 24 h" ainda é o mesmo dia (QA-04).
    final span = _daysBetween(edited.start, edited.end);
    return edited.copyWith(start: start, end: DateTime(start.year, start.month, start.day + span));
  }
  return edited.copyWith(start: start, end: start.add(edited.end.difference(edited.start)));
}

/// Calendário da casa, visto por pessoa: "Eu" (o habitual), "Casa" ou outra pessoa, com o que lhe diz respeito
/// (participa, leva ou vai buscar) e, se quiser, o que é da casa toda. Vistas de dia, semana e mês, com a cor de cada
/// membro, feriados nacionais e avisos de conflito. Sincroniza em tempo real.
class CalendarView extends StatefulWidget {
  const CalendarView({super.key, required this.household, this.initialDate, this.showEveryone = false});

  final HouseholdSummary household;

  /// Dia aberto ao início; por omissão, hoje.
  final DateTime? initialDate;

  /// Abre com a casa toda à vista (o que se procurou pode ser de outra pessoa), sem mudar a escolha guardada.
  final bool showEveryone;

  @override
  State<CalendarView> createState() => _CalendarViewState();
}

/// A partir desta largura (tablet, PC): mês e dia lado a lado, barra numa só linha e filtro de membros.
const wideBreakpoint = 840.0;

class _CalendarViewState extends State<CalendarView> {
  final _subscriptions = <StreamSubscription<Object?>>[];
  var _mode = CalendarMode.month;
  late DateTime _selected = DateUtils.dateOnly(widget.initialDate ?? clock.now());
  CalendarRange? _calendar;
  (DateTime, DateTime)? _loadedRange;
  HouseholdDetails? _details;
  Object? _error;

  /// Os membros escondidos pelo filtro (ecrã largo): os eventos só deles deixam de aparecer.
  final _hidden = <String>{};

  /// Quem está a usar a app, e de quem é o calendário à vista.
  late final String? _me = context.read<SessionController>().user?.id;
  late CalendarPerson _chosen = widget.showEveryone
      ? (personId: null, wholeHouse: CalendarPeople.of(_me).wholeHouse)
      : CalendarPeople.of(_me);

  /// A pessoa escolhida; null é a casa toda. Quem já não está na casa dá lugar a mim, e quem vive sozinho não escolhe.
  String? get _person {
    final details = _details;
    if (_chosen.personId == null || details == null || details.members.length < 2) return null;
    return [_chosen.personId, _me].where((id) => details.member(id) != null).firstOrNull;
  }

  void _choose(CalendarPerson choice, {bool remember = true}) {
    setState(() => _chosen = choice);
    if (remember) CalendarPeople.choose(_me, choice);
  }

  /// Só conta a resposta do pedido mais recente (ao navegar depressa, as anteriores chegam tarde).
  var _request = 0;

  /// As alterações que chegam em tempo real (de outra pessoa, ou uma sincronização do Google com 20 eventos) juntam-se
  /// numa só recarga do intervalo, sem voltar a pedir a casa (P2).
  late final _reload = CoalescedReload(() => _load(withDetails: false));

  ApiClient get _api => context.read<ApiClient>();
  String get _householdId => widget.household.id;

  @override
  void initState() {
    super.initState();
    final realtime = context.read<HouseholdRealtime>();
    _subscriptions
      ..add(realtime.events.listen(_onEvent))
      ..add(realtime.reconnected.listen((_) => _load()));
    _load();
  }

  @override
  void dispose() {
    for (final s in _subscriptions) {
      s.cancel();
    }
    _reload.dispose();
    super.dispose();
  }

  /// O intervalo à vista e (com [withDetails], ou se ainda não se tem) os membros da casa, para as cores e os nomes.
  Future<void> _load({bool withDetails = true}) async {
    final range = visibleRange(_mode, _selected);
    final request = ++_request;
    final needsDetails = withDetails || _details == null;
    try {
      final results = await Future.wait([
        _api.getCalendar(_householdId, range.$1, range.$2),
        if (needsDetails) _api.getHousehold(_householdId),
      ]);
      if (!mounted || request != _request) return;
      setState(() {
        _calendar = results[0] as CalendarRange;
        if (needsDetails) _details = results[1] as HouseholdDetails;
        _loadedRange = range;
        _error = null;
      });
    } catch (e) {
      if (mounted && request == _request) setState(() => _error = e);
    }
  }

  Future<void> _loadDetails() async {
    try {
      final details = await _api.getHousehold(_householdId);
      if (mounted) setState(() => _details = details);
    } catch (_) {
      // Ficam os nomes e as cores que já se tinham.
    }
  }

  void _onEvent(HouseholdEvent event) {
    switch (event) {
      case CalendarEventUpserted(event: final changed) when changed.householdId == _householdId:
        // Ignora versões que já temos (por exemplo, o eco das nossas próprias alterações).
        final known = _calendar?.events[changed.id];
        if (known == null || changed.updatedAt.isAfter(known.updatedAt)) _reload.request();
      case CalendarEventDeleted(:final eventId) when _calendar?.events.containsKey(eventId) ?? false:
        _reload.request();
      case CalendarEventsDeleted(:final eventIds) when eventIds.any((id) => _calendar?.events.containsKey(id) ?? false):
        _reload.request();
      case CalendarChanged(:final householdId) when householdId == _householdId:
        _reload.request();
      case PaymentsChanged() || AbsencesChanged():
        _reload.request();
      case ChoreUpserted(:final chore) when chore.householdId == _householdId && _isOnCalendar(chore):
        _reload.request();
      case ChoreDeleted(:final choreId) when _calendar?.chores.any((c) => c.id == choreId) ?? false:
        _reload.request();
      // Os nomes e as cores vêm dos membros: só se voltam a pedir quando eles mudam.
      case MembersChanged(:final householdId) when householdId == _householdId:
        _loadDetails();
      default:
        break;
    }
  }

  /// Se a tarefa está no calendário, ou passou a ter prazo no intervalo à vista.
  bool _isOnCalendar(Chore chore) {
    if (_calendar?.chores.any((c) => c.id == chore.id) ?? false) return true;
    final (due, range) = (chore.dueDate, _loadedRange);
    return due != null && range != null && !due.isBefore(range.$1) && !due.isAfter(range.$2);
  }

  void _go(DateTime day, [CalendarMode? mode]) {
    setState(() {
      _selected = DateUtils.dateOnly(day);
      _mode = mode ?? _mode;
    });
    if (visibleRange(_mode, _selected) != _loadedRange) _load();
  }

  String? _nameOf(String userId) => _details?.member(userId)?.displayName;

  /// A cor de um evento é a do primeiro participante; sem participantes, a da app. O tempo ocupado dos outros é cinzento.
  Color _colorFor(CalendarEvent event) {
    if (event.isRedacted) return Theme.of(context).colorScheme.outline;
    for (final id in event.participantUserIds) {
      final member = _details?.member(id);
      if (member != null) return memberColor(context, member.color);
    }
    return Theme.of(context).colorScheme.primary;
  }

  /// Ex.: "Ana e Rui têm outro compromisso a essa hora".
  String _unavailable(Iterable<String> userIds) {
    final names = [for (final id in userIds) _details?.member(id)?.displayName ?? 'Alguém'.tr];
    final who = names.length == 1 ? names.single : '${names.take(names.length - 1).join(', ')} e ${names.last}'.tr;
    return '$who ${names.length == 1 ? 'tem'.tr : 'têm'.tr} outro compromisso a essa hora'.tr;
  }

  ModuleAccess get _access => widget.household.accessTo(HouseholdModule.calendar);

  /// Quem gere muda tudo; quem só usa o calendário (as crianças), o que marcou.
  bool _canEdit(CalendarEvent event) =>
      !event.isRedacted && (_access.canManage || _access.canParticipate && _me != null && event.createdByUserId == _me);

  /// Abre o evento: para o mudar ou, para quem só o vê, para escolher o seu lembrete.
  Future<void> _open(CalendarEvent event, CalendarOccurrence occurrence) async {
    if (_canEdit(event)) return _edit(event, occurrence);
    final day = occurrence.startDate ?? occurrence.startsAt!;
    final current = _calendar?.myReminders[event.id];
    final choice = await showMyReminderSheet(
      context,
      event: event,
      when: occurrence.isAllDay
          ? formatLongDate(day)
          : '${formatLongDate(day)}, ${formatTime(occurrence.startsAt!)}–${formatTime(occurrence.endsAt!)}',
      current: current,
    );
    if (choice == null || !mounted || choice.minutes?.join(',') == current?.join(',')) return;
    await _setMyReminder(event.id, choice.minutes);
  }

  Future<void> _setMyReminder(String eventId, List<int>? minutes) async {
    try {
      await _api.setMyReminder(_householdId, eventId, minutes);
      await _load(withDetails: false);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _edit([CalendarEvent? event, CalendarOccurrence? occurrence]) async {
    final details = _details;
    if (details == null) return;
    final result = await showCalendarEventEditor(
      context,
      householdId: _householdId,
      canManage: _access.canManage,
      myReminder: _calendar?.myReminders[event?.id],
      members: details.members,
      day: _selected,
      event: event,
      occurrence: occurrence,
      // No calendário de uma pessoa, um evento novo já é dela.
      participants: [_access.canManage ? _person : _me].nonNulls.toList(),
      me: _me,
      seriesVisibility: _calendar?.events[event?.seriesId]?.visibility ?? EventVisibility.household,
    );
    if (result == null || !mounted) return;
    if (result is CalendarMyReminderSaved) return _setMyReminder(event!.id, result.minutes);

    // Num evento que se repete, pergunta se a alteração é só desta ocorrência, das seguintes ou de todas.
    final repeats = event != null && occurrence != null && event.isRecurring;
    final scope = repeats
        ? await _askScope(
            deleting: result is CalendarEventDeleteRequested,
            // Um só dia não pode ficar mais aberto do que a série.
            onlyThis: result is! CalendarEventSaved || result.draft.visibility.index >= event.visibility.index,
          )
        : RecurringScope.all;
    if (scope == null || !mounted) return;

    Future<void> saved(CalendarEvent saved, CalendarEventSaved result) async {
      if (result.myReminder case final mine?) await _api.setMyReminder(_householdId, saved.id, mine.minutes);
      await _afterSave(saved);
    }

    try {
      switch (result) {
        case CalendarMyReminderSaved():
          break;
        case CalendarEventSaved(:final draft) when event == null:
          await saved(await _api.createEvent(_householdId, draft), result);
        case CalendarEventSaved(:final draft) when !repeats || scope == RecurringScope.all:
          final series = repeats ? draftForSeries(draft, event, occurrence) : draft;
          await saved(await _api.updateEvent(_householdId, event!.id, series), result);
        case CalendarEventSaved(:final draft):
          final following = scope == RecurringScope.following;
          final date = occurrence!.occurrenceDate;
          await saved(await _api.updateOccurrence(_householdId, event!.id, date, draft, following: following), result);
        case CalendarEventDeleteRequested() when !repeats || scope == RecurringScope.all:
          await _api.deleteEvent(_householdId, event!.id);
          await _load();
        case CalendarEventDeleteRequested():
          final following = scope == RecurringScope.following;
          await _api.deleteOccurrence(_householdId, event!.id, occurrence!.occurrenceDate, following: following);
          await _load();
      }
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<RecurringScope?> _askScope({required bool deleting, required bool onlyThis}) {
    return showDialog<RecurringScope>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(deleting ? 'Apagar evento que se repete'.tr : 'Alterar evento que se repete'.tr),
        children: [
          for (final scope in RecurringScope.values)
            if (onlyThis || scope != RecurringScope.onlyThis)
              SimpleDialogOption(onPressed: () => Navigator.pop(context, scope), child: Text(scope.label)),
        ],
      ),
    );
  }

  /// Depois de guardar, abre o dia do evento e avisa se alguém não está disponível.
  Future<void> _afterSave(CalendarEvent saved) async {
    setState(() => _selected = DateUtils.dateOnly(saved.isAllDay ? saved.startDate! : saved.startsAt!));
    await _load();
    if (!mounted) return;
    // O que se acabou de guardar nunca parece que desapareceu: se não é desta pessoa, mostra-se a casa.
    if (!_isVisible(saved)) _choose((personId: null, wholeHouse: _chosen.wholeHouse), remember: false);
    final busy = _calendar?.conflictsFor(saved.id) ?? const <String>{};
    if (busy.isEmpty) return;
    // Um diálogo (não um SnackBar, que desaparece em 4 s): o conflito é para ler e decidir. Fica também no evento.
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        icon: Icon(Icons.warning_rounded, color: context.kubico.warning),
        title: Text('Há um conflito'.tr),
        content: Text('${_unavailable(busy)}.'),
        actions: [FilledButton(onPressed: () => Navigator.pop(context), child: Text('Percebi'.tr))],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final calendar = _calendar;
    final today = _details?.todayAt(clock.now());
    // Só com o dia de hoje carregado: noutro mês, o topo fica com o que já dizia.
    if ((calendar, _loadedRange, today) case (final range?, (final first, final last), final today?)
        when !today.isBefore(first) && !today.isAfter(last)) {
      final me = context.read<SessionController>().user?.id;
      RoomStatus.report(
        context,
        _householdId,
        HouseRoomKind.calendar,
        RoomStatus.calendar(range, me: me, today: today),
      );
    }
    return Scaffold(
      floatingActionButton: _access.canParticipate
          ? FloatingActionButton.extended(
              onPressed: _edit,
              icon: const Icon(Icons.add_rounded),
              label: Text('Novo evento'.tr),
            )
          : null,
      body: Column(
        children: [
          _toolbar(context),
          if (_details case final details?
              when details.members.length > 1 && MediaQuery.sizeOf(context).width >= wideBreakpoint)
            Align(
              alignment: Alignment.centerLeft,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
                child: Row(
                  children: [
                    ..._people(details),
                    if (_person == null) ..._memberFilter(details) else _wholeHouseChip(),
                  ],
                ),
              ),
            ),
          // Trocar de vista ou de intervalo é uma transição curta, não um salto (sem ela com menos movimento pedido).
          Expanded(
            child: AnimatedSwitcher(
              duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 200),
              child: KeyedSubtree(
                key: ValueKey((_mode, visibleRange(_mode, _selected))),
                child: calendar == null ? _placeholder() : _content(calendar),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _toolbar(BuildContext context) {
    final large = hasLargeText(context);
    final title = Text(
      rangeTitle(_mode, _selected),
      textAlign: TextAlign.center,
      style: Theme.of(context).textTheme.titleMedium,
    );
    final wide = MediaQuery.sizeOf(context).width >= wideBreakpoint;
    final details = _details;
    final modes = wide && !large
        ? SegmentedButton<CalendarMode>(
            segments: [for (final m in CalendarMode.values) ButtonSegment(value: m, label: Text(m.label))],
            selected: {_mode},
            showSelectedIcon: false,
            onSelectionChanged: (selection) => _go(_selected, selection.single),
          )
        : _modeMenu(context);
    // Num ecrã largo, as vistas e a navegação numa só linha (no telemóvel, duas).
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
      child: Flex(
        direction: wide ? Axis.horizontal : Axis.vertical,
        children: [
          if (wide)
            Flexible(child: modes)
          else
            Row(
              children: [
                Expanded(
                  child: details == null || details.members.length < 2
                      ? const SizedBox.shrink()
                      : Wrap(children: _people(details)),
                ),
                modes,
              ],
            ),
          // O mês por inteiro numa linha só dele, em vez de partido entre as setas.
          if (large && !wide) title,
          if (wide) const SizedBox(width: 16),
          _ExpandedIf(
            wide,
            child: Row(
              children: [
                IconButton(
                  tooltip: 'Anterior'.tr,
                  onPressed: () => _go(shiftFocus(_mode, _selected, -1)),
                  icon: const Icon(Icons.chevron_left_rounded),
                ),
                Expanded(child: large && !wide ? const SizedBox.shrink() : title),
                IconButton(
                  tooltip: 'Seguinte'.tr,
                  onPressed: () => _go(shiftFocus(_mode, _selected, 1)),
                  icon: const Icon(Icons.chevron_right_rounded),
                ),
                TextButton(onPressed: () => _go(clock.now()), child: Text('Hoje'.tr)),
                // As crianças veem o calendário só na app (o endereço funcionaria fora dela, sem sessão).
                if (widget.household.role != HouseholdRole.child)
                  PopupMenuButton<VoidCallback>(
                    tooltip: 'Outros calendários'.tr,
                    icon: const Icon(Icons.sync_alt_rounded),
                    onSelected: (open) => open(),
                    itemBuilder: (_) => [
                      PopupMenuItem(value: _openFeed, child: Text('Ver este noutra app'.tr)),
                      PopupMenuItem(
                        value: () => pushDeferred<void>(
                          context,
                          outside.loadLibrary,
                          () => outside.OutsideCalendarsScreen(household: widget.household),
                        ),
                        child: Text('Juntar o da escola, do clube…'.tr),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// O endereço subscrito e as ligações ao Google, Outlook e iCloud carregam-se só quando se abrem.
  Future<void> _openFeed() async {
    try {
      await feed.loadLibrary();
    } catch (e) {
      if (mounted) showError(context, e);
      return;
    }
    if (mounted) await feed.showCalendarFeedDialog(context, householdId: _householdId);
  }

  /// No telemóvel, dia, semana e mês ficam num menu (dois grupos de botões não cabiam), com o que se mostra.
  Widget _modeMenu(BuildContext context) => PopupMenuButton<Object>(
    tooltip: 'Vista'.tr,
    onSelected: (value) => value is CalendarMode ? _go(_selected, value) : _toggleWholeHouse(),
    itemBuilder: (_) => [
      for (final m in CalendarMode.values) CheckedPopupMenuItem(value: m, checked: m == _mode, child: Text(m.label)),
      if (_person != null) ...[
        const PopupMenuDivider(),
        CheckedPopupMenuItem(
          value: 'whole-house',
          checked: _chosen.wholeHouse,
          child: Text('Com o que é da casa toda'.tr),
        ),
      ],
    ],
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(_mode.label, style: Theme.of(context).textTheme.labelLarge),
          const Icon(Icons.arrow_drop_down_rounded),
        ],
      ),
    ),
  );

  void _toggleWholeHouse() => _choose((personId: _chosen.personId, wholeHouse: !_chosen.wholeHouse));

  Widget _wholeHouseChip() => FilterChip(
    label: Text('Com o que é da casa toda'.tr),
    selected: _chosen.wholeHouse,
    onSelected: (_) => _toggleWholeHouse(),
  );

  /// "Eu", "Casa" e "Pessoa" (que abre a lista e fica com o nome de quem se escolheu).
  List<Widget> _people(HouseholdDetails details) {
    final person = _person;
    final other = person == _me ? null : details.member(person);
    Widget chip(Widget label, bool selected, VoidCallback onTap, {Widget? avatar}) => Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        avatar: avatar,
        label: label,
        selected: selected,
        showCheckmark: false,
        onSelected: (_) => onTap(),
      ),
    );
    return [
      if (details.member(_me) != null)
        chip(Text('Eu'.tr), person == _me, () => _choose((personId: _me, wholeHouse: _chosen.wholeHouse))),
      chip(Text('Casa'.tr), person == null, () => _choose((personId: null, wholeHouse: _chosen.wholeHouse))),
      chip(
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: Text(other?.displayName.trim().split(' ').first ?? 'Pessoa'.tr)),
            const Icon(Icons.arrow_drop_down_rounded, size: 18),
          ],
        ),
        other != null,
        () => _pickPerson(details),
        avatar: other == null
            ? null
            : MemberAvatar(
                name: other.displayName,
                color: other.color,
                emoji: other.avatar,
                photo: other.photo,
                size: 24,
              ),
      ),
    ];
  }

  Future<void> _pickPerson(HouseholdDetails details) async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final m in details.members)
              if (m.userId != _me)
                ListTile(
                  leading: MemberAvatar(name: m.displayName, color: m.color, emoji: m.avatar, photo: m.photo),
                  title: Text(m.displayName),
                  selected: m.userId == _person,
                  onTap: () => Navigator.pop(context, m.userId),
                ),
          ],
        ),
      ),
    );
    if (picked != null && mounted) _choose((personId: picked, wholeHouse: _chosen.wholeHouse));
  }

  Widget _placeholder() {
    return _error == null
        ? const Center(child: CircularProgressIndicator())
        : StateView.error(message: errorText(_error!), offline: isOffline(_error!), onRetry: _load);
  }

  /// Se um evento se vê com a escolha atual: no calendário de uma pessoa, o que lhe diz respeito (e o da casa toda, se
  /// quiser); no da casa, o que o filtro de membros não esconde.
  bool _isVisible(CalendarEvent event) {
    final person = _person;
    if (person != null) return event.concerns(person) || _chosen.wholeHouse && event.isForWholeHouse;
    return event.isForWholeHouse || event.participantUserIds.any((id) => !_hidden.contains(id));
  }

  /// O intervalo só com os eventos que se veem com a escolha atual.
  CalendarRange _filtered(CalendarRange calendar) {
    if (_person == null && _hidden.isEmpty && calendar.payments.isEmpty) return calendar;
    // O que vem de fora é de quem se escolheu ao juntá-lo; sem ninguém, é da casa toda.
    bool fromOutside(OutsideEvent o) => switch ((_person, o.userId)) {
      (null, final owner) => !_hidden.contains(owner),
      (_, null) => _chosen.wholeHouse,
      (final person, final owner) => owner == person,
    };
    // Os pagamentos só meus veem-se no meu calendário, não no da casa; os da casa, no de quem trata deles.
    bool shows(DuePayment p) => switch (_person) {
      null => !p.isPersonal || (_details?.members.length ?? 0) < 2,
      final person when p.isPersonal => person == _me,
      final person => p.responsibleUserId == person || p.responsibleUserId == null && _chosen.wholeHouse,
    };
    // Uma tarefa é de quem a tem; sem ninguém, é da casa toda.
    bool due(DueChore c) => switch ((_person, c.assigneeUserId)) {
      (null, final assignee) => !_hidden.contains(assignee),
      (_, null) => _chosen.wholeHouse,
      (final person, final assignee) => assignee == person,
    };
    bool visible(CalendarOccurrence o) => switch (calendar.events[o.eventId]) {
      final event? => _isVisible(event),
      null => false,
    };

    return CalendarRange(
      events: calendar.events,
      occurrences: calendar.occurrences.where(visible).toList(),
      holidays: calendar.holidays,
      payments: calendar.payments.where(shows).toList(),
      chores: calendar.chores.where(due).toList(),
      absences: [
        for (final a in calendar.absences)
          if (_person == null ? !_hidden.contains(a.userId) : a.userId == _person) a,
      ],
      myReminders: calendar.myReminders,
      outside: calendar.outside.where(fromOutside).toList(),
    );
  }

  /// O filtro de membros (na Casa, em ecrã largo): um chip com o avatar de cada um, que liga e desliga os eventos dele.
  List<Widget> _memberFilter(HouseholdDetails details) => [
    const SizedBox(height: 32, child: VerticalDivider(width: 17)),
    for (final m in details.members)
      Padding(
        padding: const EdgeInsets.only(right: 8),
        child: FilterChip(
          avatar: MemberAvatar(name: m.displayName, color: m.color, emoji: m.avatar, photo: m.photo, size: 24),
          label: Text(m.displayName),
          selected: !_hidden.contains(m.userId),
          showCheckmark: false,
          onSelected: (on) => setState(() => on ? _hidden.remove(m.userId) : _hidden.add(m.userId)),
        ),
      ),
  ];

  Widget _content(CalendarRange all) {
    final calendar = _filtered(all);
    final (first, last) = visibleRange(_mode, _selected);
    if (_mode == CalendarMode.week) {
      return RefreshIndicator(
        onRefresh: _load,
        child: WeekTimeGrid(
          days: daysIn(first, last),
          calendar: calendar,
          colorFor: _colorFor,
          focusedDay: _selected,
          unavailable: _unavailable,
          nameOf: _nameOf,
          onOpenDay: (day) => _go(day, CalendarMode.day),
          extrasOn: (day) => _extrasOn(calendar, day),
          onTapEvent: (event, occurrence) => event.isRedacted
              ? _go(occurrence.startDate ?? occurrence.startsAt!, CalendarMode.day)
              : _open(event, occurrence),
        ),
      );
    }
    final wide = MediaQuery.sizeOf(context).width >= wideBreakpoint;
    if (_mode == CalendarMode.month && wide) {
      // Num tablet ou PC, o mês à esquerda e a agenda do dia escolhido ao lado (em vez de por baixo).
      final dayRows = _daySection(calendar, _selected);
      return RefreshIndicator(
        onRefresh: _load,
        child: LayoutBuilder(
          builder: (context, constraints) => Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: (constraints.maxWidth * 0.5).clamp(420.0, 640.0),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
                  children: [
                    _MonthGrid(
                      start: first,
                      month: _selected.month,
                      selected: _selected,
                      calendar: calendar,
                      colorFor: _colorFor,
                      nameOf: _nameOf,
                      onSelect: _go,
                    ),
                  ],
                ),
              ),
              const VerticalDivider(width: 1),
              Expanded(
                child: ListView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 96),
                  itemCount: dayRows.length,
                  itemBuilder: (context, index) => dayRows[index](context),
                ),
              ),
            ],
          ),
        ),
      );
    }
    final days = _mode == CalendarMode.month ? [_selected] : daysIn(first, last);
    // Na semana de uma casa cheia são centenas de ocorrências: só se constroem as que aparecem no ecrã (P10).
    final rows = <WidgetBuilder>[
      if (_mode == CalendarMode.month)
        (_) => _MonthGrid(
          start: first,
          month: _selected.month,
          selected: _selected,
          calendar: calendar,
          colorFor: _colorFor,
          nameOf: _nameOf,
          onSelect: _go,
        ),
      for (final day in days) ..._daySection(calendar, day),
    ];
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
        itemCount: rows.length,
        itemBuilder: (context, index) => rows[index](context),
      ),
    );
  }

  /// No calendário de uma pessoa, se nesse dia há eventos que são só dos outros.
  bool _hiddenOn(DateTime day) => _person != null && (_calendar?.on(day).isNotEmpty ?? false);

  List<WidgetBuilder> _daySection(CalendarRange calendar, DateTime day) {
    final theme = Theme.of(context);
    final holiday = calendar.holidayOn(day);
    final occurrences = calendar.on(day);
    final extras = _extrasOn(calendar, day);
    return [
      (_) => Padding(
        padding: const EdgeInsets.fromLTRB(8, 16, 8, 4),
        child: Text(
          holiday == null ? formatLongDate(day) : '${formatLongDate(day)} · ${holiday.name}',
          style: theme.textTheme.titleSmall?.copyWith(color: holiday == null ? null : context.kubico.info),
        ),
      ),
      if (occurrences.isEmpty && (extras.isEmpty || _hiddenOn(day)))
        (_) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: _hiddenOn(day)
              // Há eventos, mas são de outros: diz-se, para ninguém pensar que desapareceram.
              ? Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      _person == _me
                          ? 'Nada marcado para ti.'.tr
                          : 'Nada marcado para ${_details?.member(_person)?.displayName ?? ''}.'.tr,
                      style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                    ),
                    TextButton(
                      onPressed: () => _choose((personId: null, wholeHouse: _chosen.wholeHouse)),
                      child: Text('Ver a casa'.tr),
                    ),
                  ],
                )
              : Text('Sem eventos.'.tr, style: TextStyle(color: theme.colorScheme.onSurfaceVariant)),
        ),
      for (final o in occurrences) (_) => _tile(o, calendar.events[o.eventId]!, day),
      for (final e in extras)
        (_) => ListTile(
          leading: Icon(e.icon, color: e.color),
          title: Text(e.title),
          subtitle: e.detail.isEmpty ? null : Text(e.detail),
          onTap: e.onTap,
        ),
    ];
  }

  /// O que também conta nesse dia e não é um evento: quem está fora, as tarefas e os pagamentos. Veem-se aqui; tratam-se
  /// na área deles, que se abre ao tocar.
  List<CalendarExtra> _extrasOn(CalendarRange calendar, DateTime day) {
    void open(HouseholdModule module) =>
        OpenNotification.open(NotificationTarget(householdId: _householdId, module: module));
    final today = _details?.todayAt(clock.now()) ?? DateUtils.dateOnly(clock.now());
    return [
      for (final a in calendar.absences)
        if (a.covers(day))
          CalendarExtra(
            icon: Icons.luggage_rounded,
            color: context.kubico.info,
            title: '${_nameOf(a.userId) ?? 'Alguém'.tr} está fora'.tr,
            detail: ['até ${formatShortDate(a.endDate)}'.tr, ?a.reason].join(' · '),
          ),
      for (final o in calendar.outsideOn(day))
        CalendarExtra(
          icon: o.isBusy ? Icons.lock_rounded : Icons.event_repeat_rounded,
          color: context.kubico.area(KubicoArea.calendar).color,
          title: o.title,
          detail: describeOutside(o, who: o.userId == null ? null : _nameOf(o.userId!)),
        ),
      for (final c in calendar.choresOn(day))
        CalendarExtra(
          icon: Icons.radio_button_unchecked_rounded,
          color: context.kubico.area(KubicoArea.chores).color,
          title: c.title,
          detail: [
            if (c.assigneeUserId == null) 'Qualquer pessoa'.tr else ?_nameOf(c.assigneeUserId!),
            if (day.isBefore(today)) 'em atraso'.tr,
          ].join(' · '),
          onTap: () => open(HouseholdModule.chores),
        ),
      for (final p in calendar.paymentsOn(day))
        CalendarExtra(
          icon: p.isPersonal ? Icons.lock_rounded : paymentIcon(p.category),
          color: context.kubico.area(KubicoArea.money).color,
          title: p.name,
          detail: [
            describeDue(p, today),
            if (p.amountCents != null) PaymentAmounts.text(p.amountCents, estimate: p.isEstimate),
          ].join(' · '),
          onTap: () => open(HouseholdModule.expenses),
        ),
    ];
  }

  Widget _tile(CalendarOccurrence occurrence, CalendarEvent event, DateTime day) {
    return _OccurrenceTile(
      occurrence: occurrence,
      event: event,
      day: day,
      color: _colorFor(event),
      details: _details,
      conflicts: occurrence.conflictUserIds.isEmpty ? null : _unavailable(occurrence.conflictUserIds),
      myReminder: _calendar?.myReminders[event.id],
      onTap: event.isRedacted ? null : () => _open(event, occurrence),
    );
  }
}

class _MonthGrid extends StatelessWidget {
  const _MonthGrid({
    required this.start,
    required this.month,
    required this.selected,
    required this.calendar,
    required this.colorFor,
    required this.nameOf,
    required this.onSelect,
  });

  final String? Function(String userId) nameOf;

  /// Segunda-feira da primeira semana mostrada.
  final DateTime start;
  final int month;
  final DateTime selected;
  final CalendarRange calendar;
  final Color Function(CalendarEvent event) colorFor;
  final ValueChanged<DateTime> onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final today = DateUtils.dateOnly(clock.now());
    return Column(
      children: [
        Row(
          children: [
            for (final name in weekdayShortNames)
              Expanded(
                child: Center(child: Text(name, style: theme.textTheme.labelSmall)),
              ),
          ],
        ),
        for (var week = 0; week < 6; week++) _week(week, today),
      ],
    );
  }

  Widget _week(int week, DateTime today) {
    final days = [for (var i = 0; i < 7; i++) DateTime(start.year, start.month, start.day + 7 * week + i)];
    return Row(children: [for (final day in days) Expanded(child: _cell(day, today))]);
  }

  Widget _cell(DateTime day, DateTime today) {
    final occurrences = calendar.on(day);
    final payments = calendar.paymentsOn(day);
    final chores = calendar.choresOn(day);
    final outside = calendar.outsideOn(day);
    return _DayCell(
      key: ValueKey(day),
      day: day,
      inMonth: day.month == month,
      isToday: day == today,
      isSelected: day == selected,
      isHoliday: calendar.holidayOn(day) != null,
      label: [
        formatLongDate(day),
        if (day == today) 'hoje'.tr,
        ?calendar.holidayOn(day)?.name,
        switch (occurrences.length) {
          0 => 'sem eventos'.tr,
          1 => '1 evento'.tr,
          final n => '$n eventos'.tr,
        },
        for (final o in occurrences.take(3)) eventTitle(calendar.events[o.eventId]!, nameOf),
        for (final a in calendar.absences)
          if (a.covers(day)) '${nameOf(a.userId) ?? 'Alguém'.tr} está fora'.tr,
        for (final o in outside.take(3)) o.title,
        for (final c in chores) 'tarefa: ${c.title}'.tr,
        for (final p in payments) 'pagamento: ${p.name}'.tr,
        if (occurrences.any((o) => o.conflictUserIds.isNotEmpty)) 'há um conflito'.tr,
      ].join(', '),
      dots: [for (final o in occurrences.take(3)) colorFor(calendar.events[o.eventId]!)],
      hasPayment: payments.isNotEmpty,
      hasChore: chores.isNotEmpty,
      hasOutside: outside.isNotEmpty,
      more: occurrences.length - 3,
      onTap: () => onSelect(day),
    );
  }
}

class _DayCell extends StatelessWidget {
  const _DayCell({
    super.key,
    required this.day,
    required this.inMonth,
    required this.isToday,
    required this.isSelected,
    required this.isHoliday,
    required this.label,
    required this.dots,
    required this.hasPayment,
    required this.hasChore,
    this.hasOutside = false,
    required this.more,
    required this.onTap,
  });

  final DateTime day;
  final bool inMonth;
  final bool isToday;
  final bool isSelected;
  final bool isHoliday;

  /// O que o leitor de ecrã diz: a data por inteiro e o que há nesse dia (os pontos só se veem).
  final String label;

  /// Cores dos primeiros eventos do dia.
  final List<Color> dots;

  /// Vence um pagamento neste dia.
  final bool hasPayment;

  /// Há uma tarefa para fazer neste dia.
  final bool hasChore;

  /// Há algo de um calendário de fora (a escola, o clube).
  final bool hasOutside;

  /// Quantos eventos há além dos pontos (mostra-se "+N").
  final int more;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Feriado em cor de informação (não de erro); os dias de fora do mês em onSurfaceVariant (o outline falhava AA).
    final dayColor = isToday
        ? scheme.onPrimary
        : isHoliday
        ? context.kubico.info
        : (inMonth ? scheme.onSurface : scheme.onSurfaceVariant);
    return Semantics(
      button: true,
      selected: isSelected,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.all(2),
        child: Material(
          color: isSelected ? scheme.primaryContainer : Colors.transparent,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide.none),
          child: InkWell(
            onTap: onTap,
            customBorder: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            // Altura mínima, não fixa: com letra grande a célula cresce em vez de cortar o número.
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 56),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    // O hoje num círculo cheio (não só um contorno), para se ver de relance.
                    Container(
                      padding: const EdgeInsets.all(4),
                      constraints: const BoxConstraints(minWidth: 28),
                      decoration: isToday ? BoxDecoration(color: scheme.primary, shape: BoxShape.circle) : null,
                      child: Text(
                        '${day.day}',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.labelLarge
                            ?.copyWith(color: dayColor, fontFeatures: tabularFigures),
                      ),
                    ),
                    const SizedBox(height: 2),
                    // Num telemóvel estreito, num dia cheio, passam para a linha de baixo em vez de transbordar.
                    Wrap(
                      alignment: WrapAlignment.center,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        for (final color in dots) _Dot(color: color),
                        // Um traço, e não um ponto: vem de fora, só para ver.
                        if (hasOutside)
                          Container(
                            width: 8,
                            height: 3,
                            margin: const EdgeInsets.all(2),
                            color: context.kubico.area(KubicoArea.calendar).color,
                          ),
                        if (hasChore)
                          Icon(Icons.check_rounded, size: 10, color: context.kubico.area(KubicoArea.chores).color),
                        // Um losango, e não um ponto: um pagamento não é um evento.
                        if (hasPayment)
                          Transform.rotate(
                            angle: 0.785,
                            child: Container(
                              width: 6,
                              height: 6,
                              margin: const EdgeInsets.all(1),
                              color: context.kubico.area(KubicoArea.money).color,
                            ),
                          ),
                        if (more > 0)
                          Text(
                            '+$more',
                            style: Theme.of(context).textTheme.labelSmall
                                ?.copyWith(color: scheme.onSurfaceVariant, fontSize: 10, height: 1),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 6,
      height: 6,
      margin: const EdgeInsets.symmetric(horizontal: 1),
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}

class _OccurrenceTile extends StatelessWidget {
  const _OccurrenceTile({
    required this.occurrence,
    required this.event,
    required this.day,
    required this.color,
    required this.details,
    required this.conflicts,
    this.myReminder,
    this.onTap,
  });

  /// O lembrete que escolhi para mim (null: o do evento).
  final List<int>? myReminder;

  final CalendarOccurrence occurrence;
  final CalendarEvent event;
  final DateTime day;
  final Color color;
  final HouseholdDetails? details;

  /// Aviso de conflito, se houver (ex.: "Ana tem outro compromisso a essa hora").
  final String? conflicts;
  final VoidCallback? onTap;

  String _name(String? userId) => details?.member(userId)?.displayName ?? '?';

  /// Hora de início e de fim neste dia; "…" quando o evento começa ou acaba noutro dia.
  (String, String?) _times() {
    if (occurrence.isAllDay) return ('Todo o dia'.tr, null);
    final start = occurrence.startsAt!;
    final end = occurrence.endsAt!;
    final nextDay = DateTime(day.year, day.month, day.day + 1);
    return (
      DateUtils.isSameDay(start, day) ? formatTime(start) : '…',
      DateUtils.isSameDay(end, day) || end == nextDay ? formatTime(end) : '…',
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (from, to) = _times();
    final recurrence = Recurrence.parse(event.recurrence);
    final subtitle = [
      ?event.privacyText,
      if (event.isRedacted) _name(event.ownerUserId),
      if (event.location != null) event.location!,
      if (recurrence != null) describeRecurrence(recurrence),
      if (event.dropOffUserId != null) 'Leva: ${_name(event.dropOffUserId)}'.tr,
      if (event.pickUpUserId != null) 'Vai buscar: ${_name(event.pickUpUserId)}'.tr,
      if (myReminder case final mine?)
        'O teu lembrete: ${describeReminders(mine, allDay: event.isAllDay).toLowerCase()}'.tr,
    ].join(' · ');
    final participants = [for (final id in event.participantUserIds) details?.member(id)].whereType<Member>();

    // Sem ListTile (que limita a altura do que vai à esquerda): com letra grande, as horas, o título e o conflito
    // crescem em vez de cortar.
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(KubicoRadius.md),
        child: BusyStripes(
          enabled: event.isRedacted,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    width: 4,
                    decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2)),
                  ),
                  const SizedBox(width: 12),
                  ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: 52),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(from, style: theme.textTheme.labelLarge?.copyWith(fontFeatures: tabularFigures)),
                        if (to != null)
                          Text(
                            to,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                              fontFeatures: tabularFigures,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Row(
                          children: [
                            if (event.privacyText != null) ...[
                              Icon(Icons.lock_rounded, size: 16, color: theme.colorScheme.onSurfaceVariant),
                              const SizedBox(width: 4),
                            ],
                            Flexible(child: Text(event.title, style: theme.textTheme.titleMedium)),
                          ],
                        ),
                        if (subtitle.isNotEmpty)
                          Text(
                            subtitle,
                            style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                          ),
                        // O conflito vê-se sempre (não só numa tooltip, que não aparece com toque).
                        if (conflicts != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(Icons.error_rounded, size: 18, color: context.kubico.warning),
                                const SizedBox(width: 4),
                                Expanded(
                                  child: Text(
                                    conflicts!,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: context.kubico.onWarningContainer,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                  for (final member in participants.take(3))
                    Padding(
                      padding: const EdgeInsets.only(left: 4),
                      child: Center(
                        child: MemberAvatar(
                          name: member.displayName,
                          color: member.color,
                          emoji: member.avatar,
                          photo: member.photo,
                          size: 24,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// [child] num Expanded quando [expand] (numa linha), ou sozinho (numa coluna sem altura limitada).
class _ExpandedIf extends StatelessWidget {
  const _ExpandedIf(this.expand, {required this.child});

  final bool expand;
  final Widget child;

  @override
  Widget build(BuildContext context) => expand ? Expanded(child: child) : child;
}
