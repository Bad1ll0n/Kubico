import 'package:clock/clock.dart';
import 'package:flutter/material.dart';

import '../api/models.dart';
import '../l10n/strings.dart';
import 'design/components.dart';

/// Resultado do editor: guardar (com os dados) ou apagar.
sealed class ChoreEditorResult {
  const ChoreEditorResult();
}

class ChoreSaved extends ChoreEditorResult {
  const ChoreSaved(this.draft);
  final ChoreDraft draft;
}

class ChoreDeleteRequested extends ChoreEditorResult {
  const ChoreDeleteRequested();
}

/// Abre o editor como folha inferior (telemóvel) ou diálogo (PC).
Future<ChoreEditorResult?> showChoreEditor(
  BuildContext context, {
  required List<Member> members,
  Chore? chore,
  ChoreDraft? draft,
}) {
  final editor = _ChoreEditor(members: members, chore: chore, draft: draft);
  if (MediaQuery.sizeOf(context).width >= 700) {
    return showDialog<ChoreEditorResult>(
      context: context,
      builder: (_) => Dialog(
        child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 520), child: editor),
      ),
    );
  }
  return showModalBottomSheet<ChoreEditorResult>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => editor,
  );
}

class _ChoreEditor extends StatefulWidget {
  const _ChoreEditor({required this.members, this.chore, this.draft});

  final List<Member> members;
  final Chore? chore;

  /// O que já se sabe de uma tarefa nova (o que se escreveu no "Juntar").
  final ChoreDraft? draft;

  @override
  State<_ChoreEditor> createState() => _ChoreEditorState();
}

class _ChoreEditorState extends State<_ChoreEditor> {
  late final TextEditingController _title;
  late final TextEditingController _notes;
  late int _points;
  late DateTime? _dueDate;
  late ChoreRecurrence _recurrence;
  late String? _assignee;
  late List<String> _rotation;
  late bool _rotates;

  /// Na rotação, para quem fez menos (F4-23).
  late bool _fair;
  late ChoreTimeOfDay _timeOfDay;
  late bool _requiresPhoto;

  /// A que horas se lembra a quem a tem (null: sem lembrete). F4-11.
  ({int hour, int minute})? _remindAt;

  /// Os passos da rotina (cada um com a sua caixa de texto).
  final _steps = <TextEditingController>[];

  bool get _isNew => widget.chore == null;

  @override
  void initState() {
    super.initState();
    final chore = widget.chore;
    final draft = widget.draft;
    _title = TextEditingController(text: chore?.title ?? draft?.title ?? '');
    _notes = TextEditingController(text: chore?.notes ?? '');
    _points = chore?.points ?? 1;
    _dueDate = chore?.dueDate ?? draft?.dueDate;
    _recurrence = chore?.recurrence ?? draft?.recurrence ?? ChoreRecurrence.none;
    _assignee = chore?.assigneeUserId ?? draft?.assigneeUserId;
    _rotation = [...?chore?.rotationUserIds];
    _rotates = _rotation.isNotEmpty;
    _timeOfDay = chore?.timeOfDay ?? ChoreTimeOfDay.any;
    _requiresPhoto = chore?.requiresPhoto ?? false;
    _fair = chore?.fairRotation ?? false;
    _remindAt = chore?.remindAt ?? draft?.remindAt;
    for (final step in chore?.steps ?? const <String>[]) {
      _steps.add(TextEditingController(text: step));
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _notes.dispose();
    for (final s in _steps) {
      s.dispose();
    }
    super.dispose();
  }

  void _addStep() => setState(() {
    // Uma rotina é quase sempre de todos os dias (a começar hoje, para aparecer nas tarefas do dia).
    if (_steps.isEmpty && _recurrence == ChoreRecurrence.none) _setRecurrence(ChoreRecurrence.daily);
    _steps.add(TextEditingController());
  });

  /// Uma tarefa que se repete tem sempre prazo: sem ele, começa hoje.
  void _setRecurrence(ChoreRecurrence recurrence) {
    _recurrence = recurrence;
    if (recurrence != ChoreRecurrence.none) _dueDate ??= DateUtils.dateOnly(clock.now());
  }

  void _removeStep(int index) => setState(() => _steps.removeAt(index).dispose());

  Future<void> _pickDate() async {
    final now = clock.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _dueDate ?? now,
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 5),
    );
    if (picked != null) setState(() => _dueDate = picked);
  }

  Future<void> _pickRemindAt() async {
    final current = _remindAt ?? (hour: 19, minute: 0);
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: current.hour, minute: current.minute),
    );
    if (picked != null) setState(() => _remindAt = (hour: picked.hour, minute: picked.minute));
  }

  void _save() {
    final title = _title.text.trim();
    if (title.isEmpty) return;
    final rotation = _rotates && _recurrence != ChoreRecurrence.none ? _rotation : <String>[];
    Navigator.pop(
      context,
      ChoreSaved(
        ChoreDraft(
          title: title,
          notes: _notes.text.trim(),
          points: _points,
          dueDate: _dueDate,
          recurrence: _recurrence,
          // Com rotação, o servidor começa pelo primeiro da lista.
          assigneeUserId: rotation.isNotEmpty ? (rotation.contains(_assignee) ? _assignee : null) : _assignee,
          rotationUserIds: rotation,
          timeOfDay: _timeOfDay,
          requiresPhoto: _requiresPhoto,
          remindAt: _remindAt,
          fairRotation: rotation.length > 1 && _fair,
          steps: [
            for (final s in _steps)
              if (s.text.trim().isNotEmpty) s.text.trim(),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final localizations = MaterialLocalizations.of(context);
    final canRotate = _recurrence != ChoreRecurrence.none && widget.members.length > 1;

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_isNew ? 'Nova tarefa'.tr : 'Editar tarefa'.tr, style: theme.textTheme.titleLarge),
            const SizedBox(height: 16),
            TextField(
              controller: _title,
              autofocus: _isNew,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(labelText: 'O que há para fazer?'.tr, hintText: 'Ex.: Tirar o lixo'.tr),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _notes,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(labelText: 'Notas (opcional)'.tr),
              maxLines: 2,
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _pickDate,
                    icon: const Icon(Icons.event_rounded),
                    label: Text(_dueDate == null ? 'Sem prazo'.tr : localizations.formatMediumDate(_dueDate!)),
                  ),
                ),
                if (_dueDate != null)
                  IconButton(
                    tooltip: 'Remover prazo'.tr,
                    onPressed: () => setState(() => _dueDate = null),
                    icon: const Icon(Icons.close_rounded),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            // O lembrete chega a quem tem a tarefa no dia em que é para fazer, se ainda não estiver feita.
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _pickRemindAt,
                    icon: const Icon(Icons.notifications_active_rounded),
                    label: Text(
                      _remindAt == null
                          ? 'Sem lembrete'.tr
                          : 'Lembrar às ${MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay(hour: _remindAt!.hour, minute: _remindAt!.minute), alwaysUse24HourFormat: true)}'
                                .tr,
                    ),
                  ),
                ),
                if (_remindAt != null)
                  IconButton(
                    tooltip: 'Remover lembrete'.tr,
                    onPressed: () => setState(() => _remindAt = null),
                    icon: const Icon(Icons.close_rounded),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<ChoreRecurrence>(
              key: ValueKey(_recurrence),
              initialValue: _recurrence,
              decoration: InputDecoration(labelText: 'Repetição'.tr),
              items: [for (final r in ChoreRecurrence.values) DropdownMenuItem(value: r, child: Text(r.label))],
              onChanged: (value) => setState(() => _setRecurrence(value ?? ChoreRecurrence.none)),
            ),
            const SizedBox(height: 12),
            if (canRotate)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('Rodar entre membros'.tr),
                subtitle: Text('Cada vez que é feita, passa para a pessoa seguinte.'.tr),
                value: _rotates,
                onChanged: (value) => setState(() {
                  _rotates = value;
                  if (value && _rotation.isEmpty) _rotation = [for (final m in widget.members) m.userId];
                }),
              ),
            if (canRotate && _rotates)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('Para quem fez menos'.tr),
                subtitle: Text(
                  'Em vez da ordem da lista, vai para quem fez menos tarefas nas últimas duas semanas.'.tr,
                ),
                value: _fair,
                onChanged: (value) => setState(() => _fair = value),
              ),
            if (canRotate && _rotates)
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
                      selected: _rotation.contains(m.userId),
                      onSelected: (selected) => setState(() {
                        selected ? _rotation.add(m.userId) : _rotation.remove(m.userId);
                      }),
                    ),
                ],
              )
            else
              DropdownButtonFormField<String?>(
                initialValue: widget.members.any((m) => m.userId == _assignee) ? _assignee : null,
                decoration: InputDecoration(labelText: 'Responsável'.tr),
                items: [
                  DropdownMenuItem<String?>(value: null, child: Text('Qualquer pessoa'.tr)),
                  for (final m in widget.members)
                    DropdownMenuItem<String?>(value: m.userId, child: Text(m.displayName)),
                ],
                onChanged: (value) => setState(() => _assignee = value),
              ),
            const SizedBox(height: 16),
            Text('Altura do dia'.tr, style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            SegmentedButton<ChoreTimeOfDay>(
              // Sem o visto, "Qualquer" cabe numa linha no telemóvel (a escolha fica preenchida).
              showSelectedIcon: false,
              segments: [
                ButtonSegment(
                  value: ChoreTimeOfDay.morning,
                  icon: const Icon(Icons.wb_sunny_rounded),
                  label: Text('Manhã'.tr),
                ),
                ButtonSegment(value: ChoreTimeOfDay.any, label: Text('Qualquer'.tr)),
                ButtonSegment(
                  value: ChoreTimeOfDay.evening,
                  icon: const Icon(Icons.bedtime_rounded),
                  label: Text('Noite'.tr),
                ),
              ],
              selected: {_timeOfDay},
              onSelectionChanged: (s) => setState(() => _timeOfDay = s.single),
            ),
            const SizedBox(height: 16),
            Text('Passos (para uma rotina)'.tr, style: theme.textTheme.titleSmall),
            Text(
              'Ex.: lavar os dentes, vestir, fazer a cama. Ao marcar o último passo, a tarefa fica feita.'.tr,
              style: theme.textTheme.bodySmall,
            ),
            for (final (i, step) in _steps.indexed)
              Row(
                children: [
                  SizedBox(width: 24, child: Text('${i + 1}.')),
                  Expanded(
                    child: TextField(
                      key: ValueKey(step),
                      controller: step,
                      autofocus: step.text.isEmpty,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: InputDecoration(hintText: 'Passo'.tr),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Tirar este passo'.tr,
                    onPressed: () => _removeStep(i),
                    icon: const Icon(Icons.remove_circle_outline_rounded),
                  ),
                ],
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _steps.length >= 20 ? null : _addStep,
                icon: const Icon(Icons.add_rounded),
                label: Text('Adicionar passo'.tr),
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              secondary: const Icon(Icons.photo_camera_rounded),
              title: Text('Pedir foto de prova'.tr),
              subtitle: Text('Para a dar como feita, é preciso uma foto do trabalho.'.tr),
              value: _requiresPhoto,
              onChanged: (value) => setState(() => _requiresPhoto = value),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Text('Pontos'.tr, style: theme.textTheme.titleSmall),
                Expanded(
                  child: Slider(
                    value: _points.toDouble(),
                    min: 0,
                    max: 20,
                    divisions: 20,
                    label: '$_points',
                    onChanged: (v) => setState(() => _points = v.round()),
                  ),
                ),
                SizedBox(width: 28, child: Text('$_points', textAlign: TextAlign.end)),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                if (!_isNew)
                  TextButton.icon(
                    onPressed: () => Navigator.pop(context, const ChoreDeleteRequested()),
                    icon: Icon(Icons.delete_outline_rounded, color: theme.colorScheme.error),
                    label: Text('Apagar'.tr, style: TextStyle(color: theme.colorScheme.error)),
                  ),
                const Spacer(),
                TextButton(onPressed: () => Navigator.pop(context), child: Text('Cancelar'.tr)),
                const SizedBox(width: 8),
                ValueListenableBuilder(
                  valueListenable: _title,
                  builder: (context, value, _) => FilledButton(
                    onPressed: value.text.trim().isEmpty || (_rotates && canRotate && _rotation.length < 2)
                        ? null
                        : _save,
                    child: Text('Guardar'.tr),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
