import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../l10n/strings.dart';
import 'dates_pt.dart';
import 'design/components.dart';
import 'theme.dart';

/// A hora escolhida, quanto tempo e para quem.
typedef FreeTimeChoice = ({DateTime start, Duration duration, List<String> people});

/// "Encontrar uma hora livre" (fase 5G): até 5 horas em que todos os escolhidos podem, a partir de [from].
Future<FreeTimeChoice?> showFreeTimeSheet(
  BuildContext context, {
  required String householdId,
  required List<Member> members,
  required List<String> people,
  required Duration duration,
  required DateTime from,
}) => showModalBottomSheet<FreeTimeChoice>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) =>
      _FreeTimeSheet(householdId: householdId, members: members, people: people, duration: duration, from: from),
);

/// As horas do dia em que se procura (a meia-noite é o fim do dia).
enum _PartOfDay {
  any('A qualquer hora', 8, 22),
  morning('De manhã', 8, 13),
  afternoon('À tarde', 13, 19),
  evening('À noite', 19, 0);

  const _PartOfDay(this._label, this.first, this.last);
  final String _label;
  final int first;
  final int last;

  String get label => _label.tr;
}

class _FreeTimeSheet extends StatefulWidget {
  const _FreeTimeSheet({
    required this.householdId,
    required this.members,
    required this.people,
    required this.duration,
    required this.from,
  });

  final String householdId;
  final List<Member> members;
  final List<String> people;
  final Duration duration;
  final DateTime from;

  @override
  State<_FreeTimeSheet> createState() => _FreeTimeSheetState();
}

class _FreeTimeSheetState extends State<_FreeTimeSheet> {
  static const _durations = [30, 60, 90, 120, 180];

  late final _people = {...widget.people};
  late var _minutes = widget.duration.inMinutes.clamp(15, 12 * 60);
  var _days = 7;
  var _part = _PartOfDay.any;
  List<FreeSlot>? _slots;
  Object? _error;

  /// Só conta a resposta à última escolha.
  var _request = 0;

  @override
  void initState() {
    super.initState();
    _search();
  }

  void _change(VoidCallback change) {
    setState(change);
    _search();
  }

  Future<void> _search() async {
    final request = ++_request;
    setState(() => _slots = _error = null);
    if (_people.isEmpty) return;
    try {
      final slots = await context.read<ApiClient>().findFreeSlots(
        widget.householdId,
        people: _people,
        minutes: _minutes,
        from: widget.from,
        to: DateTime(widget.from.year, widget.from.month, widget.from.day + _days - 1),
        firstHour: _part.first,
        lastHour: _part.last,
      );
      if (mounted && request == _request) setState(() => _slots = slots);
    } catch (e) {
      if (mounted && request == _request) setState(() => _error = e);
    }
  }

  static String _length(int minutes) => switch ((minutes ~/ 60, minutes % 60)) {
    (0, final m) => '$m min',
    (final h, 0) => '$h h',
    (final h, final m) => '$h h $m min',
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget menu<T>(String label, T value, Map<T, String> options, ValueChanged<T> onChanged) =>
        DropdownButtonFormField<T>(
          isExpanded: true,
          initialValue: value,
          decoration: InputDecoration(labelText: label),
          items: [
            for (final e in options.entries)
              DropdownMenuItem(
                value: e.key,
                child: Text(e.value, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: (v) => _change(() => onChanged(v as T)),
        );
    final length = menu('Quanto tempo'.tr, _minutes, {
      for (final m in {..._durations, _minutes}.toList()..sort()) m: _length(m),
    }, (v) => _minutes = v);
    final days = menu('Em que dias'.tr, _days, {
      7: 'Numa semana'.tr,
      14: 'Em duas semanas'.tr,
      31: 'Num mês'.tr,
    }, (v) => _days = v);

    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
      children: [
        Text('Encontrar uma hora livre'.tr, style: theme.textTheme.titleLarge),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final m in widget.members)
              FilterChip(
                avatar: MemberAvatar(name: m.displayName, color: m.color, emoji: m.avatar, photo: m.photo, size: 24),
                label: Text(m.displayName),
                selected: _people.contains(m.userId),
                onSelected: (on) => _change(() => on ? _people.add(m.userId) : _people.remove(m.userId)),
              ),
          ],
        ),
        const SizedBox(height: 16),
        if (hasLargeText(context)) ...[
          length,
          const SizedBox(height: 12),
          days,
        ] else
          Row(
            children: [
              Expanded(child: length),
              const SizedBox(width: 12),
              Expanded(child: days),
            ],
          ),
        const SizedBox(height: 12),
        menu('A que horas'.tr, _part, {for (final p in _PartOfDay.values) p: p.label}, (v) => _part = v),
        const SizedBox(height: 16),
        ..._results(theme),
        const SizedBox(height: 8),
        // Diz-se o que a procura não sabe, sem dizer de quem nem se existe.
        Text(
          'Conta com os eventos, as boleias e as ausências. Os eventos privados dos outros não entram nas contas: confirma com eles.'
              .tr,
          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }

  List<Widget> _results(ThemeData theme) {
    Widget message(String text) => Padding(padding: const EdgeInsets.symmetric(vertical: 16), child: Text(text));
    if (_people.isEmpty) return [message('Escolhe pelo menos uma pessoa.'.tr)];
    if (_error case final error?) {
      return [message(errorText(error)), TextButton(onPressed: _search, child: Text('Tentar de novo'.tr))];
    }
    final slots = _slots;
    if (slots == null) {
      return const [
        Padding(
          padding: EdgeInsets.all(24),
          child: Center(child: CircularProgressIndicator()),
        ),
      ];
    }
    if (slots.isEmpty) {
      return [
        message('Não há nenhuma hora em que todos possam. Experimenta menos tempo, mais dias ou outras horas.'.tr),
      ];
    }
    return [
      for (final s in slots)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.event_available_rounded, color: context.kubico.success),
          title: Text(formatLongDate(s.start)),
          subtitle: Text('Livre das ${formatTime(s.start)} às ${formatTime(s.freeUntil)}'.tr),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => Navigator.pop(context, (
            start: s.start,
            duration: Duration(minutes: _minutes),
            people: [
              for (final m in widget.members)
                if (_people.contains(m.userId)) m.userId,
            ],
          )),
        ),
    ];
  }
}
