import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../l10n/strings.dart';
import '../realtime/household_realtime.dart';
import '../realtime/live_loader.dart';
import '../session/session_controller.dart';
import '../shopping/shopping_repository.dart' show newItemId;
import 'calendar_view.dart';
import 'chore_editor.dart';
import 'chores_view.dart' show describeChoreDue;
import 'complete_chore.dart';
import 'dates_pt.dart';
import 'design/components.dart';
import 'design/house.dart';
import 'meals_view.dart';
import 'money_view.dart';
import 'payment_amounts.dart';
import 'payments_view.dart' show describeDue, paymentIcon;
import 'responsibilities_screen.dart';
import 'theme.dart';

/// Um passo da reunião: a pergunta que se faz e o que se vê.
typedef _Step = ({IconData icon, String title, String hint, List<Widget> children});

/// A reunião da semana: cinco minutos dos adultos, num só telemóvel ou tablet, um passo de cada vez. O que é privado de
/// quem tem a sessão não aparece.
class MeetingScreen extends StatefulWidget {
  const MeetingScreen({super.key, required this.household});

  final HouseholdSummary household;

  @override
  State<MeetingScreen> createState() => _MeetingScreenState();
}

class _MeetingScreenState extends State<MeetingScreen> {
  late final LiveLoader<(HouseholdDetails, WeeklyMeeting)> _loader = LiveLoader(
    realtime: context.read<HouseholdRealtime>(),
    when: (event) =>
        event is PlanningChanged ||
        event is MembersChanged ||
        event is ChoreUpserted ||
        event is ChoreDeleted ||
        event is CalendarEventUpserted ||
        event is CalendarEventDeleted ||
        event is CalendarChanged ||
        event is MealsChanged ||
        event is PaymentsChanged,
    fetch: () async {
      final api = context.read<ApiClient>();
      final loaded = await (api.getHousehold(_household.id), api.getMeeting(_household.id)).wait;
      // O que já ficou escrito nesta semana, sem apagar o que se está a escrever.
      if (!_notesRead) {
        _notesRead = true;
        _notes.text = loaded.$2.done?.notes ?? '';
      }
      return loaded;
    },
  );
  final _notes = TextEditingController();
  final _scroll = ScrollController();
  var _notesRead = false;
  var _index = 0;
  var _saving = false;

  /// As tarefas combinadas agora, para se verem na lista.
  final _agreed = <Chore>[];

  HouseholdSummary get _household => widget.household;

  @override
  void dispose() {
    _loader.dispose();
    _notes.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _go(int index) {
    FocusScope.of(context).unfocus();
    setState(() => _index = index);
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _finish(WeeklyMeeting meeting) async {
    if (_saving) return;
    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await context.read<ApiClient>().finishMeeting(_household.id, meeting.weekOf, _notes.text.trim());
      if (!mounted) return;
      Navigator.pop(context);
      messenger.showSnackBar(SnackBar(content: Text('Reunião feita. Boa semana!'.tr)));
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      showError(context, e);
    }
  }

  /// Abre uma área por cima da reunião; ao voltar, a reunião está no mesmo passo e atualizada.
  Future<void> _open(String title, Widget view) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(title: Text(title)),
          body: view,
        ),
      ),
    );
    if (mounted) await _loader.load();
  }

  Future<void> _agree(HouseholdDetails details) async {
    final result = await showChoreEditor(context, members: details.members);
    if (result is! ChoreSaved || !mounted) return;
    try {
      final saved = await context.read<ApiClient>().createChore(_household.id, result.draft, id: newItemId());
      if (mounted) setState(() => _agreed.add(saved));
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('Reunião da semana'.tr)),
    body: LiveLoaderView(
      loader: _loader,
      builder: (context, data) {
        final (details, meeting) = data;
        final steps = _steps(details, meeting);
        final index = _index.clamp(0, steps.length - 1);
        final step = steps[index];
        final last = index == steps.length - 1;
        final theme = Theme.of(context);
        return Column(
          children: [
            Expanded(
              child: ListView(
                controller: _scroll,
                padding: readablePadding(context, bottom: KubicoSpace.s24),
                children: [
                  Semantics(
                    label: 'Passo ${index + 1} de ${steps.length}'.tr,
                    excludeSemantics: true,
                    // Uma janela por passo: acesas as que já se viram.
                    child: Wrap(
                      spacing: KubicoSpace.s8,
                      runSpacing: KubicoSpace.s8,
                      children: [
                        for (var i = 0; i < steps.length; i++)
                          Icon(
                            steps[i].icon,
                            size: 22,
                            color: i == index
                                ? theme.colorScheme.primary
                                : i < index
                                ? theme.colorScheme.onSurfaceVariant
                                : theme.colorScheme.outlineVariant,
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: KubicoSpace.s16),
                  Semantics(
                    header: true,
                    liveRegion: true,
                    child: Text(step.title, style: theme.textTheme.headlineSmall),
                  ),
                  const SizedBox(height: KubicoSpace.s4),
                  Text(
                    step.hint,
                    style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: KubicoSpace.s16),
                  ...step.children,
                ],
              ),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.all(KubicoSpace.s16),
                child: OverflowBar(
                  alignment: MainAxisAlignment.spaceBetween,
                  overflowAlignment: OverflowBarAlignment.end,
                  overflowSpacing: KubicoSpace.s8,
                  children: [
                    if (index > 0)
                      TextButton(onPressed: () => _go(index - 1), child: Text('Anterior'.tr))
                    else
                      const SizedBox.shrink(),
                    if (last)
                      FilledButton(
                        onPressed: _saving ? null : () => _finish(meeting),
                        child: Text('Acabar a reunião'.tr),
                      )
                    else
                      FilledButton(onPressed: () => _go(index + 1), child: Text('Seguinte'.tr)),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    ),
  );

  List<_Step> _steps(HouseholdDetails details, WeeklyMeeting meeting) {
    final today = details.todayAt(clock.now());
    return [
      _leftovers(details, meeting, today),
      if (meeting.calendar case final calendar?) ...[_week(details, meeting, calendar), ?_rides(details, calendar)],
      if (meeting.meals case final meals?) _food(meeting, meals),
      if (meeting.payments case final due?) _bills(due, today),
      if (meeting.responsibilities case final all?) _topics(details, all),
      _agreements(details, meeting, today),
    ];
  }

  Widget _calm(String text) => Padding(
    padding: const EdgeInsets.symmetric(vertical: KubicoSpace.s12),
    child: Row(
      children: [
        Icon(Icons.check_circle_rounded, color: context.kubico.success),
        const SizedBox(width: KubicoSpace.s12),
        Expanded(child: Text(text, style: Theme.of(context).textTheme.bodyLarge)),
      ],
    ),
  );

  Widget _button(IconData icon, String label, VoidCallback onPressed) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: Padding(
      padding: const EdgeInsets.only(top: KubicoSpace.s12),
      child: FilledButton.tonalIcon(onPressed: onPressed, icon: Icon(icon), label: Text(label)),
    ),
  );

  Widget? _avatar(HouseholdDetails details, String? userId) => switch (details.member(userId)) {
    final m? => MemberAvatar(name: m.displayName, color: m.color, emoji: m.avatar, photo: m.photo, size: 32),
    null => null,
  };

  /// O que ficou por fazer, e o que se combinou da última vez.
  _Step _leftovers(HouseholdDetails details, WeeklyMeeting meeting, DateTime today) {
    final me = context.read<SessionController>().user?.id;
    final access = _household.accessTo(HouseholdModule.chores);
    final late = [
      for (final c in meeting.chores ?? const <Chore>[])
        if (!c.isDone && c.dueDate != null && c.dueDate!.isBefore(today)) c,
    ]..sort((a, b) => a.dueDate!.compareTo(b.dueDate!));
    return (
      icon: Icons.history_rounded,
      title: 'O que ficou'.tr,
      hint: 'Ainda faz falta? Marca o que já está feito e combinem quem trata do resto.'.tr,
      children: [
        if (meeting.done != null)
          _calm('Já fizeram a reunião desta semana. Podem rever e mudar o que ficou escrito.'.tr),
        if (meeting.choresDone case final n? when n > 0)
          _calm(
            n == 1 ? 'Nos últimos 7 dias, a casa fez 1 tarefa.'.tr : 'Nos últimos 7 dias, a casa fez $n tarefas.'.tr,
          ),
        if (meeting.previous?.notes case final notes?) ...[
          SectionHeader('Combinado da última vez'.tr, icon: Icons.handshake_rounded),
          Text(notes, style: Theme.of(context).textTheme.bodyLarge),
        ],
        if (meeting.chores != null) ...[
          SectionHeader('Em atraso'.tr, icon: Icons.schedule_rounded, count: late.isEmpty ? null : late.length),
          if (late.isEmpty) _calm('Nada em atraso.'.tr),
          for (final c in late)
            ListTile(
              key: ValueKey(c.id),
              contentPadding: EdgeInsets.zero,
              leading: canCompleteChore(c, access: access, me: me, today: today) && !c.isRoutine && !c.requiresPhoto
                  ? IconButton(
                      tooltip: 'Marcar «${c.title}» como feita'.tr,
                      icon: const WindowPane(),
                      onPressed: () => completeChore(
                        context,
                        household: _household,
                        chore: c,
                        details: details,
                        onChanged: (_) {
                          if (mounted) _loader.load();
                        },
                      ),
                    )
                  : const Icon(Icons.task_alt_rounded),
              title: Text(c.title),
              subtitle: Text(describeChoreDue(c.dueDate!, today), style: TextStyle(color: context.kubico.warning)),
              trailing: _avatar(details, c.assigneeUserId),
              onTap: access.canManage ? () => _editChore(details, c) : null,
            ),
        ],
      ],
    );
  }

  /// Mudar o dia ou a pessoa de uma tarefa, sem sair da reunião.
  Future<void> _editChore(HouseholdDetails details, Chore chore) async {
    final result = await showChoreEditor(context, members: details.members, chore: chore);
    if (result == null || !mounted) return;
    final api = context.read<ApiClient>();
    try {
      switch (result) {
        case ChoreSaved(:final draft):
          await api.updateChore(_household.id, chore.id, draft);
        case ChoreDeleteRequested():
          final sure = await confirmAction(
            context,
            'Apagar «${chore.title}»?'.tr,
            'A tarefa sai da lista da casa.'.tr,
            'Apagar'.tr,
          );
          if (!sure) return;
          await api.deleteChore(_household.id, chore.id);
      }
    } catch (e) {
      if (mounted) showError(context, e);
    }
    if (mounted) await _loader.load();
  }

  /// O que ainda não acabou.
  static bool _isAhead(CalendarOccurrence o) => o.isAllDay || o.endsAt!.isAfter(clock.now());

  String _whenOf(CalendarOccurrence o) => o.isAllDay ? 'Dia todo'.tr : formatTime(o.startsAt!.toLocal());

  _Step _week(HouseholdDetails details, WeeklyMeeting meeting, CalendarRange calendar) {
    final days = [
      for (final day in daysIn(meeting.from, meeting.to))
        (day: day, events: [...calendar.on(day).where(_isAhead)], holiday: calendar.holidayOn(day)),
    ].where((d) => d.events.isNotEmpty || d.holiday != null);
    final theme = Theme.of(context);
    return (
      icon: Icons.calendar_month_rounded,
      title: 'A semana que vem'.tr,
      hint: 'De hoje a ${formatDayMonth(meeting.to)}. Falta alguma coisa? Há dias cheios demais?'.tr,
      children: [
        if (days.isEmpty) _calm('Nada marcado: uma semana livre.'.tr),
        for (final d in days) ...[
          Padding(
            padding: const EdgeInsets.only(top: KubicoSpace.s12, bottom: KubicoSpace.s4),
            child: Text(formatLongDate(d.day), style: theme.textTheme.titleMedium),
          ),
          if (d.holiday case final holiday?)
            Text('${holiday.name} · ${'Feriado'.tr}', style: TextStyle(color: context.kubico.info)),
          for (final o in d.events)
            if (calendar.events[o.eventId] case final event?)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: KubicoSpace.s4),
                child: Text(
                  [
                    _whenOf(o),
                    event.title,
                    if (!event.isForWholeHouse)
                      event.participantUserIds.map((id) => details.member(id)?.displayName).nonNulls.join(', '),
                  ].where((t) => t.isNotEmpty).join(' · '),
                  style: theme.textTheme.bodyLarge,
                ),
              ),
        ],
        _button(
          Icons.calendar_month_rounded,
          'Abrir o calendário'.tr,
          () => _open('Calendário'.tr, CalendarView(household: _household, showEveryone: true)),
        ),
      ],
    );
  }

  /// Os eventos com hora em que vai uma criança e a que falta quem leve ou vá buscar; null se ninguém precisa de boleia.
  _Step? _rides(HouseholdDetails details, CalendarRange calendar) {
    final children = {
      for (final m in details.members)
        if (m.role == HouseholdRole.child) m.userId,
    };
    final trips = [
      for (final o in calendar.occurrences)
        if (!o.isAllDay && _isAhead(o))
          if (calendar.events[o.eventId] case final e?
              when !e.isRedacted && e.participantUserIds.any(children.contains))
            (when: o, event: e),
    ];
    if (trips.isEmpty) return null;
    final missing = [...trips.where((t) => t.event.dropOffUserId == null || t.event.pickUpUserId == null)];
    return (
      icon: Icons.directions_car_rounded,
      title: 'Quem leva e quem vai buscar'.tr,
      hint: 'Os compromissos das crianças a que falta alguém.'.tr,
      children: [
        if (missing.isEmpty) _calm('Está tudo combinado.'.tr),
        for (final t in missing)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: _avatar(details, t.event.participantUserIds.firstWhere(children.contains)),
            title: Text(t.event.title),
            subtitle: Text(
              [
                '${formatLongDate(t.when.startsAt!.toLocal())}, ${_whenOf(t.when)}',
                switch ((t.event.dropOffUserId, t.event.pickUpUserId)) {
                  (null, null) => 'falta quem leve e quem vá buscar'.tr,
                  (null, _) => 'falta quem leve'.tr,
                  _ => 'falta quem vá buscar'.tr,
                },
              ].join(' · '),
            ),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => _open(
              'Calendário'.tr,
              CalendarView(household: _household, initialDate: t.when.startsAt!.toLocal(), showEveryone: true),
            ),
          ),
      ],
    );
  }

  _Step _food(WeeklyMeeting meeting, List<MealPlanEntry> meals) {
    final planned = {
      for (final m in meals)
        if (m.slot == MealSlot.dinner && !m.isEmpty) CalendarRange.dayKey(m.date),
    };
    final empty = [
      for (final day in daysIn(meeting.from, meeting.to))
        if (!planned.contains(CalendarRange.dayKey(day))) day,
    ];
    return (
      icon: Icons.restaurant_rounded,
      title: 'O que se come'.tr,
      hint: 'Pensar agora em três ou quatro jantares poupa a semana.'.tr,
      children: [
        if (empty.isEmpty)
          _calm('Os jantares estão todos pensados.'.tr)
        else ...[
          Text('Dias sem jantar pensado:'.tr, style: Theme.of(context).textTheme.titleMedium),
          for (final day in empty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: KubicoSpace.s4),
              child: Text(formatLongDate(day), style: Theme.of(context).textTheme.bodyLarge),
            ),
        ],
        _button(
          Icons.restaurant_rounded,
          'Pensar nas refeições'.tr,
          () => _open('Refeições'.tr, MealsView(household: _household, initialDay: meeting.weekOf)),
        ),
      ],
    );
  }

  _Step _bills(List<DuePayment> due, DateTime today) => (
    icon: Icons.receipt_long_rounded,
    title: 'Contas a pagar'.tr,
    hint: 'O que está em atraso e o que vence até domingo.'.tr,
    children: [
      if (due.isEmpty) _calm('Não há contas para esta semana.'.tr),
      ValueListenableBuilder(
        valueListenable: PaymentAmounts.hidden,
        builder: (context, _, _) => Column(
          children: [
            for (final p in due)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(paymentIcon(p.category)),
                title: Text(p.name),
                subtitle: Text(
                  describeDue(p, today),
                  style: p.state == DueState.overdue ? TextStyle(color: context.kubico.warning) : null,
                ),
                trailing: Text(PaymentAmounts.text(p.amountCents, estimate: p.isEstimate)),
              ),
          ],
        ),
      ),
      _button(
        Icons.receipt_long_rounded,
        'Abrir os pagamentos'.tr,
        () => _open('Dinheiro'.tr, MoneyView(household: _household)),
      ),
    ],
  );

  _Step _topics(HouseholdDetails details, Responsibilities all) {
    final free = all.topics.where((t) => t.isRelevant && t.userId == null).length;
    return (
      icon: Icons.balance_rounded,
      title: 'Quem trata do quê'.tr,
      hint: 'Está bem dividido? Um assunto pode mudar de mãos por uma semana ou de vez.'.tr,
      children: [
        if (free == 0) _calm('Todos os assuntos têm alguém.'.tr),
        TopicList(
          householdId: _household.id,
          details: details,
          topics: all.topics,
          canChange: true,
          onChanged: _loader.load,
        ),
      ],
    );
  }

  _Step _agreements(HouseholdDetails details, WeeklyMeeting meeting, DateTime today) => (
    icon: Icons.handshake_rounded,
    title: 'O que fica combinado'.tr,
    hint:
        'O que é para fazer vira uma tarefa de alguém. O resto fica escrito e volta a aparecer na próxima reunião.'.tr,
    children: [
      for (final c in _agreed)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.check_circle_rounded, color: context.kubico.success),
          title: Text(c.title),
          subtitle: c.dueDate == null ? null : Text(describeChoreDue(c.dueDate!, today)),
          trailing: _avatar(details, c.assigneeUserId),
        ),
      if (_household.accessTo(HouseholdModule.chores).canManage)
        _button(Icons.add_task_rounded, 'Juntar uma tarefa'.tr, () => _agree(details)),
      const SizedBox(height: KubicoSpace.s16),
      TextField(
        controller: _notes,
        minLines: 3,
        maxLines: null,
        maxLength: 1000,
        buildCounter: quietCounter,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(
          labelText: 'Combinámos que…'.tr,
          helperText: 'Os adultos da casa veem isto na próxima reunião.'.tr,
          helperMaxLines: 3,
        ),
      ),
      const SizedBox(height: KubicoSpace.s16),
      _ReminderTile(reminder: meeting.reminder, onSave: _saveReminder),
    ],
  );

  Future<void> _saveReminder(MeetingReminder? reminder) async {
    try {
      await context.read<ApiClient>().saveMeetingReminder(_household.id, reminder);
    } catch (e) {
      if (mounted) showError(context, e);
    }
    if (mounted) await _loader.load();
  }
}

/// Lembrar a reunião todas as semanas, no dia e à hora que se escolher.
class _ReminderTile extends StatelessWidget {
  const _ReminderTile({required this.reminder, required this.onSave});

  final MeetingReminder? reminder;
  final Future<void> Function(MeetingReminder? reminder) onSave;

  /// Ao ligar: domingo às 18h.
  static const MeetingReminder _usual = (weekday: DateTime.sunday, hour: 18, minute: 0);

  Future<void> _pickTime(BuildContext context, MeetingReminder current) async {
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: current.hour, minute: current.minute),
    );
    if (time != null) await onSave((weekday: current.weekday, hour: time.hour, minute: time.minute));
  }

  @override
  Widget build(BuildContext context) {
    final current = reminder;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('Lembrar todas as semanas'.tr),
          subtitle: Text('Um aviso aos adultos da casa, e a reunião aparece no Hoje.'.tr),
          value: current != null,
          onChanged: (on) => onSave(on ? _usual : null),
        ),
        if (current != null)
          Wrap(
            spacing: KubicoSpace.s12,
            runSpacing: KubicoSpace.s8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              DropdownMenu<int>(
                label: Text('Dia'.tr),
                initialSelection: current.weekday,
                requestFocusOnTap: false,
                dropdownMenuEntries: [
                  for (var d = DateTime.monday; d <= DateTime.sunday; d++)
                    DropdownMenuEntry(value: d, label: capitalize(weekdayName(d))),
                ],
                onSelected: (day) {
                  if (day != null) onSave((weekday: day, hour: current.hour, minute: current.minute));
                },
              ),
              OutlinedButton.icon(
                onPressed: () => _pickTime(context, current),
                icon: const Icon(Icons.schedule_rounded),
                label: Text(formatTime(DateTime(2000, 1, 1, current.hour, current.minute))),
              ),
            ],
          ),
      ],
    );
  }
}
