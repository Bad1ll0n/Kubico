import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';

import '../api/models.dart';
import '../l10n/strings.dart';
import 'calendar_free_time.dart';
import 'calendar_privacy.dart';
import 'calendar_reminder.dart';
import 'dates_pt.dart';
import 'design/components.dart';
import 'theme.dart';

/// Resultado do editor: guardar (com os dados) ou apagar.
sealed class CalendarEventEditorResult {
  const CalendarEventEditorResult();
}

class CalendarEventSaved extends CalendarEventEditorResult {
  const CalendarEventSaved(this.draft, {this.myReminder});
  final CalendarEventDraft draft;

  /// O lembrete escolhido só para mim; null se não se mexeu nele.
  final MyReminder? myReminder;
}

/// Só se mudou o meu lembrete: o evento fica como está (não vai para o histórico nem pergunta pelos outros dias).
class CalendarMyReminderSaved extends CalendarEventEditorResult {
  const CalendarMyReminderSaved(this.minutes);
  final List<int>? minutes;
}

class CalendarEventDeleteRequested extends CalendarEventEditorResult {
  const CalendarEventDeleteRequested();
}

/// Abre o editor como folha inferior (telemóvel) ou diálogo (PC). Um evento novo começa em [day]; num evento que
/// se repete, o editor mostra as datas da [occurrence] escolhida. [me] é quem está a usar a app (e, num evento só
/// dessa pessoa, o dono); num dia alterado de uma série, [seriesVisibility] é o mais aberto que pode ficar. Sem
/// [canManage] (as crianças), marcam-se só as próprias coisas: as outras pessoas e as boleias não aparecem.
Future<CalendarEventEditorResult?> showCalendarEventEditor(
  BuildContext context, {
  required String householdId,
  required List<Member> members,
  required DateTime day,
  CalendarEvent? event,
  CalendarOccurrence? occurrence,
  List<String> participants = const [],
  String? me,
  EventVisibility seriesVisibility = EventVisibility.household,
  bool canManage = true,
  List<int>? myReminder,
  CalendarEventDraft? draft,
}) {
  final editor = _CalendarEventEditor(
    householdId: householdId,
    canManage: canManage,
    myReminder: myReminder,
    draft: draft,
    members: members,
    day: day,
    event: event,
    occurrence: occurrence,
    participants: participants,
    me: members.where((m) => m.userId == me).firstOrNull,
    seriesVisibility: seriesVisibility,
  );
  if (MediaQuery.sizeOf(context).width >= 700) {
    return showDialog<CalendarEventEditorResult>(
      context: context,
      builder: (_) => Dialog(
        child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 560), child: editor),
      ),
    );
  }
  return showModalBottomSheet<CalendarEventEditorResult>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => editor,
  );
}

class _CalendarEventEditor extends StatefulWidget {
  const _CalendarEventEditor({
    required this.householdId,
    required this.canManage,
    required this.myReminder,
    required this.members,
    required this.day,
    this.event,
    this.draft,
    this.occurrence,
    this.participants = const [],
    this.me,
    this.seriesVisibility = EventVisibility.household,
  });

  final String householdId;
  final bool canManage;

  /// O lembrete que já tinha escolhido para mim neste evento (null: o do evento).
  final List<int>? myReminder;

  final Member? me;
  final EventVisibility seriesVisibility;

  final List<Member> members;
  final DateTime day;
  final CalendarEvent? event;

  /// O que já se sabe de um evento novo (o que se escreveu no "Juntar").
  final CalendarEventDraft? draft;
  final CalendarOccurrence? occurrence;

  /// Quem já vem escolhido num evento novo.
  final List<String> participants;

  @override
  State<_CalendarEventEditor> createState() => _CalendarEventEditorState();
}

class _CalendarEventEditorState extends State<_CalendarEventEditor> {
  late final TextEditingController _title;
  late final TextEditingController _location;
  late final TextEditingController _notes;
  late bool _allDay;
  late DateTime _start;
  late DateTime _end;
  RecurrenceFrequency? _frequency;
  var _interval = 1;
  int? _count;
  DateTime? _until;
  var _weekdays = <int>[];
  var _participants = <String>[];
  String? _dropOff;
  String? _pickUp;
  late var _visibility = widget.event?.visibility ?? EventVisibility.household;

  /// Muda quando se desiste da escolha, para o campo voltar a mostrar a anterior.
  var _visibilityField = 0;

  bool get _isHidden => _visibility != EventVisibility.household;

  /// Os lembretes do evento, em minutos antes (F4-11), e o que quero só para mim.
  late var _reminders = widget.event?.reminderMinutes ?? const <int>[];
  late var _myReminder = widget.myReminder;

  /// O evento como estava ao abrir, para saber se mudou.
  late final String _opened;

  bool get _isNew => widget.event == null;

  /// Uma alteração a um só dia de uma série não se repete.
  bool get _canRepeat => widget.event?.seriesId == null;

  @override
  void initState() {
    super.initState();
    final event = widget.event;
    _title = TextEditingController(text: event?.title ?? widget.draft?.title ?? '');
    _location = TextEditingController(text: event?.location ?? '');
    _notes = TextEditingController(text: event?.notes ?? '');

    if (widget.draft case final draft? when event == null) {
      _allDay = draft.isAllDay;
      _start = draft.start;
      _end = draft.end;
    } else if (event == null) {
      _allDay = false;
      _start = _defaultStart(widget.day);
      _end = _start.add(const Duration(hours: 1));
    } else {
      final draft = CalendarEventDraft.from(event);
      final occurrence = widget.occurrence;
      _allDay = draft.isAllDay;
      _start = draft.start;
      _end = draft.end;
      if (occurrence != null && event.isRecurring) {
        _start = (occurrence.startDate ?? occurrence.startsAt)!;
        _end = (occurrence.endDate ?? occurrence.endsAt)!;
      }
    }

    final recurrence = Recurrence.parse(event?.recurrence ?? widget.draft?.recurrence);
    _frequency = recurrence?.frequency;
    _interval = recurrence?.interval ?? 1;
    _count = recurrence?.count;
    _until = recurrence?.until;
    _weekdays = [...?recurrence?.weekdays];
    _participants = [...event?.participantUserIds ?? widget.participants];
    _dropOff = event?.dropOffUserId;
    _pickUp = event?.pickUpUserId;
    _opened = jsonEncode(_draft().toJson());
  }

  @override
  void dispose() {
    _title.dispose();
    _location.dispose();
    _notes.dispose();
    super.dispose();
  }

  /// Um evento novo começa à próxima hora certa (se for hoje) ou às 9:00.
  static DateTime _defaultStart(DateTime day) {
    final now = clock.now();
    if (DateUtils.isSameDay(day, now)) return DateTime(now.year, now.month, now.day, now.hour + 1);
    return DateTime(day.year, day.month, day.day, 9);
  }

  /// Dias de calendário entre duas datas, sem contar com a mudança de hora.
  static int _daysBetween(DateTime a, DateTime b) =>
      DateTime.utc(b.year, b.month, b.day).difference(DateTime.utc(a.year, a.month, a.day)).inDays;

  String? get _dateError {
    if (_allDay) return _end.isBefore(_start) ? 'O último dia não pode ser antes do primeiro.'.tr : null;
    return _end.isAfter(_start) ? null : 'O fim tem de ser depois do início.'.tr;
  }

  Future<DateTime?> _pickDate(DateTime initial) => showDatePicker(
    context: context,
    initialDate: initial,
    firstDate: DateTime(initial.year - 5),
    lastDate: DateTime(initial.year + 10),
  );

  Future<TimeOfDay?> _pickTime(DateTime initial) =>
      showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(initial));

  Future<void> _pickStart({required bool time}) async {
    final date = time ? _start : await _pickDate(_start);
    final clock = time ? await _pickTime(_start) : TimeOfDay.fromDateTime(_start);
    if (date == null || clock == null || !mounted) return;
    setState(() {
      final duration = _end.difference(_start);
      final days = _daysBetween(_start, _end);
      _start = DateTime(date.year, date.month, date.day, clock.hour, clock.minute);
      // Mudar o início arrasta o fim, para o evento manter a duração.
      _end = _allDay ? DateTime(_start.year, _start.month, _start.day + days) : _start.add(duration);
    });
  }

  Future<void> _pickEnd({required bool time}) async {
    final date = time ? _end : await _pickDate(_end);
    final clock = time ? await _pickTime(_end) : TimeOfDay.fromDateTime(_end);
    if (date == null || clock == null || !mounted) return;
    setState(() => _end = DateTime(date.year, date.month, date.day, clock.hour, clock.minute));
  }

  Future<void> _pickUntil() async {
    final picked = await _pickDate(_until ?? _start);
    if (picked == null || !mounted) return;
    setState(() {
      _until = picked;
      _count = null;
    });
  }

  void _setAllDay(bool value) {
    setState(() {
      _allDay = value;
      if (value) {
        _start = DateUtils.dateOnly(_start);
        _end = DateUtils.dateOnly(_end);
      } else {
        _start = _defaultStart(_start);
        _end = _start.add(const Duration(hours: 1));
      }
    });
  }

  void _setFrequency(RecurrenceFrequency? value) {
    if (value == _frequency) return;
    setState(() {
      _frequency = value;
      _interval = 1;
      _count = null;
      // Por omissão, repete-se no dia da semana em que começa.
      if (value == RecurrenceFrequency.weekly && _weekdays.isEmpty) _weekdays = [_start.weekday];
    });
  }

  Recurrence? _recurrence() {
    final frequency = _frequency;
    if (frequency == null || !_canRepeat) return null;
    final weekdays = frequency == RecurrenceFrequency.weekly ? _weekdays : const <int>[];
    return Recurrence(frequency, interval: _interval, weekdays: weekdays, count: _count, until: _until);
  }

  CalendarEventDraft _draft() => CalendarEventDraft(
    title: _title.text.trim(),
    start: _start,
    end: _end,
    isAllDay: _allDay,
    location: _location.text.trim(),
    notes: _notes.text.trim(),
    recurrence: _recurrence()?.toRule(),
    // Um evento que não é da casa é só de quem o tem, sem boleias.
    participantUserIds: _isHidden ? [?widget.event?.ownerUserId ?? widget.me?.userId] : _participants,
    // As boleias só fazem sentido em eventos com hora.
    dropOffUserId: _allDay || _isHidden ? null : _dropOff,
    pickUpUserId: _allDay || _isHidden ? null : _pickUp,
    reminderMinutes: _reminders,
    visibility: _visibility,
  );

  void _save() {
    final draft = _draft();
    final mine = !_hasMyReminder || _myReminder?.join(',') == widget.myReminder?.join(',')
        ? null
        : (minutes: _myReminder);
    Navigator.pop(
      context,
      mine != null && jsonEncode(draft.toJson()) == _opened
          ? CalendarMyReminderSaved(mine.minutes)
          : CalendarEventSaved(draft, myReminder: mine),
    );
  }

  /// Num evento só meu, o lembrete do evento já é o meu; e num novo, escolhe-se depois de existir.
  bool get _hasMyReminder => !_isNew && !_isHidden && widget.members.length > 1;

  /// Procura uma hora em que todos podem, e passa o evento para lá com essas pessoas.
  Future<void> _findFreeTime() async {
    final today = DateUtils.dateOnly(clock.now());
    final day = DateUtils.dateOnly(_start);
    final choice = await showFreeTimeSheet(
      context,
      householdId: widget.householdId,
      members: widget.members,
      people: _participants.isEmpty ? [for (final m in widget.members) m.userId] : _participants,
      duration: _end.difference(_start),
      from: day.isBefore(today) ? today : day,
    );
    if (choice == null || !mounted) return;
    setState(() {
      _start = choice.start;
      _end = choice.start.add(choice.duration);
      _participants = choice.people;
    });
  }

  /// Esconder um evento tira-o a quem lá estava: pergunta-se antes, com os nomes.
  Future<void> _setVisibility(EventVisibility value) async {
    final rides = !_allDay && (_dropOff != null || _pickUp != null);
    final others = [
      for (final m in widget.members)
        if (m.userId != widget.me?.userId && _participants.contains(m.userId)) m.displayName,
    ];
    final names = others.join(', ');
    if (value != EventVisibility.household && !_isHidden && (others.isNotEmpty || rides)) {
      final confirmed = await confirmAction(
        context,
        'Fica só para ti?'.tr,
        [if (others.isNotEmpty) 'Saem deste evento: $names.'.tr, if (rides) 'As boleias também saem.'.tr].join(' '),
        'Continuar'.tr,
      );
      if (!mounted) return;
      if (!confirmed) return setState(() => _visibilityField++);
    }
    setState(() => _visibility = value);
  }

  /// "Quem vê?" (fase 5F). As crianças não escolhem, e um evento da casa só quem o criou o pode esconder.
  Widget? _visibilitySection(ThemeData theme) {
    final me = widget.me;
    final event = widget.event;
    if (me == null || (widget.members.length < 2 && !_isHidden)) return null;
    Widget note(String text) =>
        Text(text, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant));
    if (me.role == HouseholdRole.child && !_isHidden) return note('Os adultos da casa veem os teus eventos.'.tr);
    if (event != null && !event.isHidden && event.createdByUserId != me.userId) {
      return note('Só quem criou este evento o pode tornar privado.'.tr);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        VisibilityField(
          key: ValueKey('visibility-$_visibilityField'),
          value: _visibility,
          minimum: widget.seriesVisibility,
          onChanged: _setVisibility,
        ),
        VisibilityPreview(
          visibility: _visibility,
          when: _allDay ? 'Dia todo'.tr : '${formatTime(_start)}–${formatTime(_end)}',
          owner: me.displayName,
        ),
      ],
    );
  }

  Widget _rideField(String label, String? value, ValueChanged<String?> onChanged) {
    // As crianças não levam nem vão buscar ninguém.
    final drivers = widget.members.where((m) => m.role != HouseholdRole.child).toList();
    return DropdownButtonFormField<String?>(
      key: ValueKey(label),
      isExpanded: true,
      initialValue: drivers.any((m) => m.userId == value) ? value : null,
      decoration: InputDecoration(labelText: label, prefixIcon: const Icon(Icons.directions_car_rounded)),
      items: [
        DropdownMenuItem<String?>(value: null, child: Text('Ninguém'.tr)),
        for (final m in drivers) DropdownMenuItem<String?>(value: m.userId, child: Text(m.displayName)),
      ],
      onChanged: onChanged,
    );
  }

  /// Apagar à esquerda, cancelar e guardar à direita; com letra grande, passam para baixo em vez de transbordar.
  Widget _actions(ThemeData theme) {
    final delete = _isNew
        ? null
        : TextButton.icon(
            onPressed: () => Navigator.pop(context, const CalendarEventDeleteRequested()),
            icon: Icon(Icons.delete_outline_rounded, color: theme.colorScheme.error),
            label: Text('Apagar'.tr, style: TextStyle(color: theme.colorScheme.error)),
          );
    final cancel = TextButton(onPressed: () => Navigator.pop(context), child: Text('Cancelar'.tr));
    final save = ValueListenableBuilder(
      valueListenable: _title,
      builder: (context, value, _) => FilledButton(
        onPressed: value.text.trim().isEmpty || _dateError != null ? null : _save,
        child: Text('Guardar'.tr),
      ),
    );
    return hasLargeText(context)
        ? Wrap(alignment: WrapAlignment.end, spacing: 8, runSpacing: 8, children: [?delete, cancel, save])
        : Row(children: [?delete, const Spacer(), cancel, const SizedBox(width: 8), save]);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_isNew ? 'Novo evento'.tr : 'Editar evento'.tr, style: theme.textTheme.titleLarge),
            const SizedBox(height: 16),
            TextField(
              controller: _title,
              autofocus: _isNew,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(labelText: 'O que é?'.tr, hintText: 'Ex.: Natação da Rita'.tr),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('Todo o dia'.tr),
              value: _allDay,
              onChanged: _setAllDay,
            ),
            _DateTimeRow(
              label: _allDay ? 'Primeiro dia'.tr : 'Início'.tr,
              value: _start,
              showTime: !_allDay,
              onPickDate: () => _pickStart(time: false),
              onPickTime: () => _pickStart(time: true),
            ),
            const SizedBox(height: 8),
            _DateTimeRow(
              label: _allDay ? 'Último dia'.tr : 'Fim'.tr,
              value: _end,
              showTime: !_allDay,
              onPickDate: () => _pickEnd(time: false),
              onPickTime: () => _pickEnd(time: true),
            ),
            if (_dateError case final error?)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(error, style: TextStyle(color: theme.colorScheme.error)),
              ),
            if (_visibilitySection(theme) case final section?) ...[const SizedBox(height: 16), section],
            const SizedBox(height: 16),
            TextField(
              controller: _location,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(labelText: 'Local (opcional)'.tr),
            ),
            const SizedBox(height: 12),
            ReminderField(
              key: ValueKey('reminder-$_allDay'),
              label: _hasMyReminder ? 'Lembrete para todos'.tr : 'Lembrete'.tr,
              value: _reminders,
              allDay: _allDay,
              onChanged: (v) => setState(() => _reminders = v),
            ),
            if (_hasMyReminder) ...[
              const SizedBox(height: 12),
              MyReminderField(
                key: ValueKey('my-reminder-$_allDay-${_reminders.join(',')}'),
                value: _myReminder,
                eventReminders: _reminders,
                allDay: _allDay,
                onChanged: (v) => setState(() => _myReminder = v),
              ),
            ],
            if (_isHidden && _reminders.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'No telemóvel, o aviso só diz a que horas tens um compromisso.'.tr,
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
            if (_canRepeat) ...[
              const SizedBox(height: 12),
              DropdownButtonFormField<RecurrenceFrequency?>(
                isExpanded: true,
                initialValue: _frequency,
                decoration: InputDecoration(labelText: 'Repetição'.tr),
                items: [
                  DropdownMenuItem<RecurrenceFrequency?>(value: null, child: Text('Não se repete'.tr)),
                  for (final f in RecurrenceFrequency.values) DropdownMenuItem(value: f, child: Text(f.label)),
                ],
                onChanged: _setFrequency,
              ),
            ],
            if (_canRepeat && _frequency == RecurrenceFrequency.weekly) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (var day = DateTime.monday; day <= DateTime.sunday; day++)
                    FilterChip(
                      label: Text(weekdayShortNames[day - 1]),
                      selected: _weekdays.contains(day),
                      onSelected: (selected) => setState(() {
                        selected ? _weekdays.add(day) : _weekdays.remove(day);
                      }),
                    ),
                ],
              ),
            ],
            if (_canRepeat && _frequency != null)
              Row(
                children: [
                  Expanded(
                    child: TextButton.icon(
                      onPressed: _pickUntil,
                      icon: const Icon(Icons.event_repeat_rounded),
                      label: Text(_until == null ? 'Repete-se sem fim'.tr : 'Até ${formatShortDate(_until!)}'.tr),
                    ),
                  ),
                  if (_until != null)
                    IconButton(
                      tooltip: 'Repetir sem fim'.tr,
                      onPressed: () => setState(() => _until = null),
                      icon: const Icon(Icons.close_rounded),
                    ),
                ],
              ),
            if (!widget.canManage && !_isHidden) ...[
              const SizedBox(height: 16),
              Text(
                'Quem gere o calendário também vê e pode mudar isto. Pede-lhe para juntar outras pessoas ou combinar uma boleia.'
                    .tr,
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ],
            if (widget.canManage && !_isHidden) ...[
              const SizedBox(height: 16),
              Text('Quem participa'.tr, style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final m in widget.members)
                    FilterChip(
                      avatar: MemberAvatar(
                        name: m.displayName,
                        color: m.color,
                        emoji: m.avatar,
                        photo: m.photo,
                        size: 24,
                      ),
                      label: Text(m.displayName),
                      selected: _participants.contains(m.userId),
                      onSelected: (selected) => setState(() {
                        selected ? _participants.add(m.userId) : _participants.remove(m.userId);
                      }),
                    ),
                ],
              ),
              if (!_allDay && widget.members.length > 1)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    onPressed: _findFreeTime,
                    icon: const Icon(Icons.manage_search_rounded),
                    label: Text('Encontrar uma hora livre'.tr),
                  ),
                ),
            ],
            if (widget.canManage && !_allDay && !_isHidden) ...[
              const SizedBox(height: 16),
              _rideField('Quem leva'.tr, _dropOff, (value) => setState(() => _dropOff = value)),
              const SizedBox(height: 12),
              _rideField('Quem vai buscar'.tr, _pickUp, (value) => setState(() => _pickUp = value)),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _notes,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(labelText: 'Notas (opcional)'.tr),
              maxLines: 2,
            ),
            const SizedBox(height: 16),
            _actions(theme),
          ],
        ),
      ),
    );
  }
}

/// Uma linha com o dia (e a hora, se [showTime]) do início ou do fim.
class _DateTimeRow extends StatelessWidget {
  const _DateTimeRow({
    required this.label,
    required this.value,
    required this.showTime,
    required this.onPickDate,
    required this.onPickTime,
  });

  final String label;
  final DateTime value;
  final bool showTime;
  final VoidCallback onPickDate;
  final VoidCallback onPickTime;

  @override
  Widget build(BuildContext context) {
    final date = OutlinedButton(onPressed: onPickDate, child: Text(formatShortDate(value)));
    final time = OutlinedButton(onPressed: onPickTime, child: Text(formatTime(value)));
    if (hasLargeText(context)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(label),
          const SizedBox(height: 4),
          Wrap(spacing: 8, runSpacing: 4, children: [date, if (showTime) time]),
        ],
      );
    }
    return Row(
      children: [
        SizedBox(width: 96, child: Text(label)),
        Expanded(child: date),
        if (showTime) ...[const SizedBox(width: 8), time],
      ],
    );
  }
}
