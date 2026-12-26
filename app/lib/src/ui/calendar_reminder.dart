import 'package:flutter/material.dart';

import '../api/models.dart';
import '../l10n/strings.dart';

/// O lembrete que alguém escolheu para si num evento: null é "como no evento", uma lista vazia é "não me lembres".
typedef MyReminder = ({List<int>? minutes});

String _one(int minutes, {required bool allDay}) => switch (minutes) {
  0 when allDay => 'No próprio dia, às 9h'.tr,
  1440 when allDay => 'Na véspera, às 9h'.tr,
  2880 when allDay => 'Dois dias antes'.tr,
  0 => 'À hora do evento'.tr,
  60 => '1 hora antes'.tr,
  1440 => '1 dia antes'.tr,
  _ when minutes % 1440 == 0 => '${minutes ~/ 1440} dias antes'.tr,
  _ when minutes % 60 == 0 => '${minutes ~/ 60} horas antes'.tr,
  _ => '$minutes minutos antes'.tr,
};

/// "30 minutos antes", ou "30 minutos antes + 1 dia antes" quando são vários.
String describeReminders(List<int> minutes, {required bool allDay}) =>
    minutes.isEmpty ? 'Sem lembrete'.tr : minutes.map((m) => _one(m, allDay: allDay)).join(' + ');

const _timed = [0, 10, 30, 60, 1440];
const _allDayOptions = [0, 1440, 2880];

/// O lembrete do evento, para quem participa. Um evento com vários (vindos da API) mostra-os todos e não os perde.
class ReminderField extends StatelessWidget {
  const ReminderField({
    super.key,
    required this.label,
    required this.value,
    required this.allDay,
    required this.onChanged,
  });

  final String label;
  final List<int> value;
  final bool allDay;
  final ValueChanged<List<int>> onChanged;

  @override
  Widget build(BuildContext context) => DropdownButtonFormField<String>(
    isExpanded: true,
    initialValue: value.join(','),
    decoration: InputDecoration(labelText: label, prefixIcon: const Icon(Icons.notifications_active_rounded)),
    items: _reminderItems(value, allDay: allDay),
    onChanged: (v) => onChanged(_parse(v!)),
  );
}

/// "O meu lembrete": como no evento, nenhum, ou outro só para mim.
class MyReminderField extends StatelessWidget {
  const MyReminderField({
    super.key,
    required this.value,
    required this.eventReminders,
    required this.allDay,
    required this.onChanged,
  });

  final List<int>? value;

  /// O que vale se não se escolher nada, para se saber o que se está a mudar.
  final List<int> eventReminders;
  final bool allDay;
  final ValueChanged<List<int>?> onChanged;

  static const _asEvent = 'event';

  @override
  Widget build(BuildContext context) {
    final like = describeReminders(eventReminders, allDay: allDay);
    return DropdownButtonFormField<String>(
      isExpanded: true,
      initialValue: value?.join(',') ?? _asEvent,
      decoration: InputDecoration(
        labelText: 'O meu lembrete'.tr,
        helperText: 'Só muda para ti. Os outros não o veem.'.tr,
        helperMaxLines: 3,
        prefixIcon: const Icon(Icons.person_rounded),
      ),
      items: [
        DropdownMenuItem(
          value: _asEvent,
          child: Text('Como no evento: $like'.tr, overflow: TextOverflow.ellipsis),
        ),
        ..._reminderItems(value ?? const [], allDay: allDay, none: 'Não me lembres'.tr),
      ],
      onChanged: (v) => onChanged(v == _asEvent ? null : _parse(v!)),
    );
  }
}

List<int> _parse(String value) => [
  for (final m in value.split(','))
    if (m.isNotEmpty) int.parse(m),
];

List<DropdownMenuItem<String>> _reminderItems(List<int> current, {required bool allDay, String? none}) {
  final options = [
    const <int>[],
    for (final m in allDay ? _allDayOptions : _timed) [m],
  ];
  // O que está escolhido e não é uma das opções habituais também aparece.
  if (!options.any((o) => o.join(',') == current.join(','))) options.add(current);
  return [
    for (final o in options)
      DropdownMenuItem(
        value: o.join(','),
        child: Text(
          o.isEmpty ? none ?? 'Sem lembrete'.tr : describeReminders(o, allDay: allDay),
          overflow: TextOverflow.ellipsis,
        ),
      ),
  ];
}

/// Para quem vê um evento mas não o muda (as crianças e os convidados, nos eventos dos outros): escolher o seu lembrete.
/// Devolve null se fechar sem guardar.
Future<MyReminder?> showMyReminderSheet(
  BuildContext context, {
  required CalendarEvent event,
  required String when,
  required List<int>? current,
}) {
  var chosen = current;
  return showModalBottomSheet<MyReminder>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(event.title, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 4),
            Text([when, ?event.location].join(' · ')),
            if (event.notes case final notes?) ...[const SizedBox(height: 8), Text(notes)],
            const SizedBox(height: 16),
            StatefulBuilder(
              builder: (context, setState) => MyReminderField(
                value: chosen,
                eventReminders: event.reminderMinutes,
                allDay: event.isAllDay,
                onChanged: (v) => setState(() => chosen = v),
              ),
            ),
            if (event.isRecurring)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'Vale para todos os dias em que se repete.'.tr,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ),
            const SizedBox(height: 16),
            FilledButton(onPressed: () => Navigator.pop(context, (minutes: chosen)), child: Text('Guardar'.tr)),
          ],
        ),
      ),
    ),
  );
}
