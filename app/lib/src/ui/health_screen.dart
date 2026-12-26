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
import 'dates_pt.dart';
import 'design/components.dart';
import 'design/house.dart';
import 'theme.dart';

class _HealthData {
  _HealthData(this.details, this.people);

  final HouseholdDetails details;
  final List<PersonHealth> people;
}

/// Saúde e emergência: a ficha de cada um (alergias, médico, contacto de emergência), os medicamentos com as horas e
/// o "já tomou?", e o cartão de emergência para mostrar numa urgência. Cada um vê a sua; os adultos veem a das
/// crianças e a dos adultos que a partilharam.
class HealthScreen extends StatefulWidget {
  const HealthScreen({super.key, required this.household});

  final HouseholdSummary household;

  @override
  State<HealthScreen> createState() => _HealthScreenState();
}

class _HealthScreenState extends State<HealthScreen> {
  late final LiveLoader<_HealthData> _loader = LiveLoader(
    realtime: context.read<HouseholdRealtime>(),
    when: (event) => event is HealthChanged || event is MembersChanged,
    fetch: () async {
      final api = context.read<ApiClient>();
      final (details, people) = await (api.getHousehold(widget.household.id), api.getHealth(widget.household.id)).wait;
      return _HealthData(details, people);
    },
  );

  ApiClient get _api => context.read<ApiClient>();

  String get _householdId => widget.household.id;

  @override
  void dispose() {
    _loader.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
      await _loader.load();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _editCard(PersonHealth person, String name, bool isMe) async {
    final saved = await showModalBottomSheet<(HealthCard, bool)>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _CardSheet(
        name: name,
        card: person.card ?? const HealthCard(),
        shared: person.sharedWithAdults,
        canShare: isMe && widget.household.role != HouseholdRole.child,
      ),
    );
    if (saved == null) return;
    await _run(() => _api.saveHealthCard(_householdId, person.userId, saved.$1, sharedWithAdults: saved.$2));
  }

  Future<void> _editMedication(String userId, MedicationInfo? medication) async {
    final result = await showModalBottomSheet<_MedicationResult>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _MedicationSheet(medication: medication),
    );
    switch (result) {
      case null:
        return;
      case _DeleteMedication():
        await _run(() => _api.deleteMedication(_householdId, medication!.id));
      case _SaveMedication(:final name, :final dose, :final times, :final endDate, :final notes):
        await _run(
          () => _api.saveMedication(
            _householdId,
            userId,
            id: medication?.id ?? newItemId(),
            isNew: medication == null,
            name: name,
            dose: dose,
            times: times,
            startDate: medication?.startDate,
            endDate: endDate,
            notes: notes,
          ),
        );
    }
  }

  void _openEmergency(PersonHealth person, String name) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => EmergencyCardScreen(name: name, person: person),
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('Saúde e emergência'.tr)),
    body: LiveLoaderView(loader: _loader, builder: _content),
  );

  Widget _content(BuildContext context, _HealthData data) {
    final me = context.read<SessionController>().user?.id;
    return ListView(
      padding: readablePadding(context, bottom: 24),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: KubicoSpace.s8),
          child: Text(
            widget.household.role.canManageContent
                ? 'Vês a tua ficha, a das crianças e a dos adultos que a partilham contigo. Fica guardada cifrada.'.tr
                : 'Só tu e os adultos que tratam de ti veem a tua ficha. Fica guardada cifrada.'.tr,
            style: Theme.of(context).textTheme.bodyMedium
                ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
        ),
        for (final person in data.people) _person(data, person, me),
      ],
    );
  }

  Widget _person(_HealthData data, PersonHealth person, String? me) {
    final theme = Theme.of(context);
    final member = data.details.member(person.userId);
    final isMe = person.userId == me;
    final name = member?.displayName ?? '';
    final card = person.card;
    final empty = card == null || card.isEmpty;
    final kubico = context.kubico;
    return Card(
      margin: const EdgeInsets.only(bottom: KubicoSpace.s16),
      child: Padding(
        padding: const EdgeInsets.all(KubicoSpace.s16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (member != null)
                  MemberAvatar(
                    name: member.displayName,
                    color: member.color,
                    emoji: member.avatar,
                    photo: member.photo,
                    size: 40,
                  ),
                const SizedBox(width: KubicoSpace.s12),
                Expanded(child: Text(isMe ? 'A minha saúde'.tr : name, style: theme.textTheme.titleLarge)),
              ],
            ),
            const SizedBox(height: KubicoSpace.s12),
            if (card?.allergies case final allergies?)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(KubicoSpace.s12),
                margin: const EdgeInsets.only(bottom: KubicoSpace.s8),
                decoration: BoxDecoration(
                  color: kubico.warningContainer,
                  borderRadius: BorderRadius.circular(KubicoRadius.field),
                ),
                child: Text(
                  'Alergias: $allergies'.tr,
                  style: theme.textTheme.bodyLarge?.copyWith(color: kubico.onWarningContainer),
                ),
              ),
            if (empty)
              Text('Ainda sem ficha de saúde.'.tr, style: theme.textTheme.bodyMedium)
            else ...[
              if (card.bloodType case final v?) _Fact('Grupo sanguíneo'.tr, v),
              if (card.conditions case final v?) _Fact('Doenças e cuidados'.tr, v),
              if (card.doctor case final v?) _Fact('Médico'.tr, [v, ?card.doctorPhone].join(' · ')),
              if (card.emergencyContact != null || card.emergencyPhone != null)
                _Fact('Contacto de emergência'.tr, [?card.emergencyContact, ?card.emergencyPhone].join(' · ')),
            ],
            const SizedBox(height: KubicoSpace.s8),
            Wrap(
              spacing: KubicoSpace.s8,
              runSpacing: KubicoSpace.s8,
              children: [
                // Sem nada para mostrar numa urgência, o que importa é preencher.
                if (!empty || person.medications.isNotEmpty)
                  FilledButton.tonalIcon(
                    onPressed: () => _openEmergency(person, name),
                    icon: const Icon(Icons.emergency_rounded),
                    label: Text('Cartão de emergência'.tr),
                  ),
                if (person.canEdit && empty)
                  FilledButton.tonalIcon(
                    onPressed: () => _editCard(person, name, isMe),
                    icon: const Icon(Icons.edit_rounded),
                    label: Text('Preencher a ficha'.tr),
                  )
                else if (person.canEdit)
                  TextButton.icon(
                    onPressed: () => _editCard(person, name, isMe),
                    icon: const Icon(Icons.edit_rounded),
                    label: Text('Mudar a ficha'.tr),
                  ),
              ],
            ),
            const Divider(height: KubicoSpace.s24),
            Text('Medicamentos'.tr, style: theme.textTheme.titleMedium),
            if (person.medications.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: KubicoSpace.s4),
                child: Text('Nenhum medicamento.'.tr, style: theme.textTheme.bodyMedium),
              ),
            for (final m in person.medications)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.medication_rounded),
                title: Text(m.dose == null ? m.name : '${m.name} (${m.dose})'),
                subtitle: Text(
                  [m.times.join(' · '), if (m.endDate case final end?) 'até ${formatShortDate(end)}'.tr].join(' · '),
                ),
                trailing: person.canEdit
                    ? IconButton(
                        tooltip: 'Mudar «${m.name}»'.tr,
                        icon: const Icon(Icons.edit_rounded),
                        onPressed: () => _editMedication(person.userId, m),
                      )
                    : null,
              ),
            if (person.today.isNotEmpty) ...[
              const SizedBox(height: KubicoSpace.s8),
              Text('Hoje'.tr, style: theme.textTheme.titleSmall),
              for (final d in person.today)
                WindowCheckTheme(
                  child: CheckboxListTile(
                    checkboxScaleFactor: WindowCheckTheme.scale,
                    contentPadding: EdgeInsets.zero,
                    value: d.taken,
                    title: Text('${d.time} · ${d.label}'),
                    subtitle: d.taken ? Text('Tomado às ${formatTime(d.takenAt!.toLocal())}'.tr) : null,
                    onChanged: (taken) => _run(() => _api.markDose(_householdId, d, taken: taken ?? false)),
                  ),
                ),
            ],
            if (person.canEdit)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => _editMedication(person.userId, null),
                  icon: const Icon(Icons.add_rounded),
                  label: Text('Juntar medicamento'.tr),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Fact extends StatelessWidget {
  const _Fact(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: KubicoSpace.s4),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: '$label: ',
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
            TextSpan(text: value),
          ],
        ),
        style: theme.textTheme.bodyLarge,
      ),
    );
  }
}

/// O cartão de emergência: o que importa numa urgência, em letra grande e sem nada à volta.
class EmergencyCardScreen extends StatelessWidget {
  const EmergencyCardScreen({super.key, required this.name, required this.person});

  final String name;
  final PersonHealth person;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final card = person.card ?? const HealthCard();
    final kubico = context.kubico;
    final big = theme.textTheme.headlineSmall;
    Widget line(String label, String? value, {String? phone}) => value == null
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(bottom: KubicoSpace.s16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: theme.textTheme.titleMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                Text(value, style: big),
                if (phone != null)
                  phoneUri(phone) == null
                      ? Text(phone, style: big)
                      : Padding(
                          padding: const EdgeInsets.only(top: KubicoSpace.s8),
                          child: CallButton(phone),
                        ),
              ],
            ),
          );
    return Scaffold(
      appBar: AppBar(title: Text('Cartão de emergência'.tr)),
      body: ListView(
        padding: readablePadding(context, top: 16, bottom: 32),
        children: [
          Text(name, style: theme.textTheme.headlineMedium),
          const SizedBox(height: KubicoSpace.s16),
          if (card.allergies case final allergies?)
            Container(
              padding: const EdgeInsets.all(KubicoSpace.s16),
              margin: const EdgeInsets.only(bottom: KubicoSpace.s16),
              decoration: BoxDecoration(
                color: kubico.warningContainer,
                borderRadius: BorderRadius.circular(KubicoRadius.field),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Alergias'.tr, style: theme.textTheme.titleMedium?.copyWith(color: kubico.onWarningContainer)),
                  Text(allergies, style: big?.copyWith(color: kubico.onWarningContainer)),
                ],
              ),
            ),
          line('Grupo sanguíneo'.tr, card.bloodType),
          line('Doenças e cuidados'.tr, card.conditions),
          line(
            'Medicamentos'.tr,
            person.medications.isEmpty
                ? null
                : person.medications.map((m) => m.dose == null ? m.name : '${m.name} (${m.dose})').join('\n'),
          ),
          line(
            'Contacto de emergência'.tr,
            card.emergencyContact ?? (card.emergencyPhone == null ? null : name),
            phone: card.emergencyPhone,
          ),
          line('Médico'.tr, card.doctor ?? card.doctorPhone, phone: card.doctorPhone),
          line('Número de utente'.tr, card.healthNumber),
          line('Notas'.tr, card.notes),
          const Divider(),
          Text('Numa emergência, liga 112.'.tr, style: theme.textTheme.titleLarge),
          const SizedBox(height: KubicoSpace.s8),
          const Align(alignment: Alignment.centerLeft, child: CallButton('112')),
        ],
      ),
    );
  }
}

/// Mudar a ficha de saúde (e, para a própria pessoa adulta, se os outros adultos a veem).
class _CardSheet extends StatefulWidget {
  const _CardSheet({required this.name, required this.card, required this.shared, required this.canShare});

  final String name;
  final HealthCard card;
  final bool shared;
  final bool canShare;

  @override
  State<_CardSheet> createState() => _CardSheetState();
}

class _CardSheetState extends State<_CardSheet> {
  late final _fields = <String, TextEditingController>{
    for (final e in widget.card.toJson().entries) e.key: TextEditingController(text: e.value ?? ''),
  };
  late var _shared = widget.shared;

  @override
  void dispose() {
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  String? _value(String key) {
    final text = _fields[key]!.text.trim();
    return text.isEmpty ? null : text;
  }

  Widget _field(String key, String label, {int maxLength = 100, int lines = 1, TextInputType? keyboard}) => Padding(
    padding: const EdgeInsets.only(bottom: KubicoSpace.s8),
    child: TextField(
      controller: _fields[key],
      maxLength: maxLength,
      buildCounter: quietCounter,
      minLines: 1,
      maxLines: lines,
      keyboardType: keyboard,
      textCapitalization: TextCapitalization.sentences,
      decoration: InputDecoration(labelText: label),
    ),
  );

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Ficha de saúde de ${widget.name}'.tr, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: KubicoSpace.s12),
          _field('allergies', 'Alergias'.tr, maxLength: 500, lines: 3),
          _field('conditions', 'Doenças e cuidados'.tr, maxLength: 500, lines: 3),
          _field('bloodType', 'Grupo sanguíneo'.tr, maxLength: 10),
          _field('doctor', 'Médico'.tr),
          _field('doctorPhone', 'Telefone do médico'.tr, maxLength: 40, keyboard: TextInputType.phone),
          _field('emergencyContact', 'Contacto de emergência'.tr),
          _field('emergencyPhone', 'Telefone de emergência'.tr, maxLength: 40, keyboard: TextInputType.phone),
          _field('healthNumber', 'Número de utente'.tr, maxLength: 40),
          _field('notes', 'Notas'.tr, maxLength: 1000, lines: 4),
          if (widget.canShare)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _shared,
              onChanged: (v) => setState(() => _shared = v),
              title: Text('Os outros adultos da casa também a veem'.tr),
              subtitle: Text('Útil numa emergência. Podes mudar quando quiseres.'.tr),
            ),
          const SizedBox(height: KubicoSpace.s8),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: () => Navigator.pop(context, (
                HealthCard(
                  bloodType: _value('bloodType'),
                  allergies: _value('allergies'),
                  conditions: _value('conditions'),
                  doctor: _value('doctor'),
                  doctorPhone: _value('doctorPhone'),
                  emergencyContact: _value('emergencyContact'),
                  emergencyPhone: _value('emergencyPhone'),
                  healthNumber: _value('healthNumber'),
                  notes: _value('notes'),
                ),
                _shared,
              )),
              child: Text('Guardar'.tr),
            ),
          ),
        ],
      ),
    ),
  );
}

sealed class _MedicationResult {
  const _MedicationResult();
}

class _DeleteMedication extends _MedicationResult {
  const _DeleteMedication();
}

class _SaveMedication extends _MedicationResult {
  const _SaveMedication(this.name, this.dose, this.times, this.endDate, this.notes);

  final String name;
  final String? dose;
  final List<String> times;
  final DateTime? endDate;
  final String? notes;
}

/// Juntar ou mudar um medicamento: nome, dose, as horas do dia e até quando.
class _MedicationSheet extends StatefulWidget {
  const _MedicationSheet({required this.medication});

  final MedicationInfo? medication;

  @override
  State<_MedicationSheet> createState() => _MedicationSheetState();
}

class _MedicationSheetState extends State<_MedicationSheet> {
  late final _name = TextEditingController(text: widget.medication?.name ?? '');
  late final _dose = TextEditingController(text: widget.medication?.dose ?? '');
  late final _notes = TextEditingController(text: widget.medication?.notes ?? '');
  late final _times = [...?widget.medication?.times];
  late DateTime? _endDate = widget.medication?.endDate;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _dose.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _addTime() async {
    final picked = await showTimePicker(context: context, initialTime: const TimeOfDay(hour: 8, minute: 0));
    if (picked == null) return;
    final text = '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
    setState(() {
      if (!_times.contains(text)) _times.add(text);
      _times.sort();
      _error = null;
    });
  }

  Future<void> _pickEnd() async {
    final now = clock.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _endDate ?? DateTime(now.year, now.month, now.day + 7),
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 5),
    );
    if (picked != null) setState(() => _endDate = picked);
  }

  void _save() {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Diz o nome do medicamento.'.tr);
      return;
    }
    if (_times.isEmpty) {
      setState(() => _error = 'Escolhe pelo menos uma hora.'.tr);
      return;
    }
    String? optional(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();
    Navigator.pop(context, _SaveMedication(name, optional(_dose), _times, _endDate, optional(_notes)));
  }

  Future<void> _delete() async {
    final sure = await confirmAction(
      context,
      'Apagar «${widget.medication!.name}»?'.tr,
      'As tomas marcadas também se apagam.'.tr,
      'Apagar'.tr,
    );
    if (sure && mounted) Navigator.pop(context, const _DeleteMedication());
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.medication == null ? 'Juntar medicamento'.tr : 'Mudar medicamento'.tr,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: KubicoSpace.s12),
          TextField(
            controller: _name,
            maxLength: 80,
            buildCounter: quietCounter,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(labelText: 'Nome'.tr),
          ),
          TextField(
            controller: _dose,
            maxLength: 80,
            buildCounter: quietCounter,
            decoration: InputDecoration(labelText: 'Dose (opcional)'.tr, hintText: '1 comprimido, 5 ml…'.tr),
          ),
          Text('Horas'.tr, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: KubicoSpace.s4),
          Wrap(
            spacing: KubicoSpace.s8,
            runSpacing: KubicoSpace.s8,
            children: [
              for (final t in _times)
                InputChip(
                  label: Text(t),
                  onDeleted: () => setState(() => _times.remove(t)),
                  deleteButtonTooltipMessage: 'Tirar as $t'.tr,
                ),
              if (_times.length < 6)
                ActionChip(avatar: const Icon(Icons.add_rounded), label: Text('Hora'.tr), onPressed: _addTime),
            ],
          ),
          const SizedBox(height: KubicoSpace.s8),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.event_rounded),
            title: Text(_endDate == null ? 'Sem data para acabar'.tr : 'Até ${formatShortDate(_endDate!)}'.tr),
            trailing: _endDate == null
                ? null
                : IconButton(
                    tooltip: 'Sem data para acabar'.tr,
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => setState(() => _endDate = null),
                  ),
            onTap: _pickEnd,
          ),
          TextField(
            controller: _notes,
            maxLength: 500,
            buildCounter: quietCounter,
            minLines: 1,
            maxLines: 3,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(labelText: 'Notas'.tr, hintText: 'Depois de comer…'.tr),
          ),
          if (_error case final error?)
            Padding(
              padding: const EdgeInsets.only(bottom: KubicoSpace.s8),
              child: Text(error, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
          Row(
            children: [
              if (widget.medication != null)
                TextButton(
                  onPressed: _delete,
                  style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
                  child: Text('Apagar'.tr),
                ),
              const Spacer(),
              FilledButton(onPressed: _save, child: Text('Guardar'.tr)),
            ],
          ),
        ],
      ),
    ),
  );
}
