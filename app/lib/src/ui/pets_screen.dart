import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../l10n/strings.dart';
import '../realtime/household_realtime.dart';
import '../realtime/live_loader.dart';
import '../shopping/shopping_repository.dart' show newItemId;
import 'dates_pt.dart';
import 'design/components.dart';
import 'design/house.dart';
import 'pet_words.dart';
import 'theme.dart';

class _PetsData {
  _PetsData(this.details, this.pets);

  final HouseholdDetails details;
  final List<Pet> pets;
}

/// Os animais da casa: se já comeram hoje, os cuidados com data (vacinas, desparasitação, ração…), o que já se fez e os
/// dados para o veterinário. Segue as permissões da área Casa: quem só a usa (as crianças) marca as refeições.
class PetsScreen extends StatefulWidget {
  const PetsScreen({super.key, required this.household});

  final HouseholdSummary household;

  @override
  State<PetsScreen> createState() => _PetsScreenState();
}

class _PetsScreenState extends State<PetsScreen> {
  late final LiveLoader<_PetsData> _loader = LiveLoader(
    realtime: context.read<HouseholdRealtime>(),
    when: (event) => event is PetsChanged || event is MembersChanged,
    fetch: () async {
      final api = context.read<ApiClient>();
      final (details, pets) = await (api.getHousehold(_id), api.getPets(_id)).wait;
      return _PetsData(details, pets);
    },
  );

  ApiClient get _api => context.read<ApiClient>();

  String get _id => widget.household.id;

  ModuleAccess get _access => widget.household.accessTo(HouseholdModule.home);

  @override
  void dispose() {
    _loader.dispose();
    super.dispose();
  }

  /// Devolve se correu bem; uma falha mostra-se e volta a ler (outra pessoa pode já ter marcado).
  Future<bool> _run(Future<void> Function() action) async {
    var ok = true;
    try {
      await action();
    } catch (e) {
      ok = false;
      if (mounted) showError(context, e);
    }
    if (mounted) await _loader.load();
    return ok;
  }

  Future<T?> _sheet<T>(Widget child) =>
      showModalBottomSheet<T>(context: context, isScrollControlled: true, showDragHandle: true, builder: (_) => child);

  Future<void> _editPet(Pet? pet, DateTime today) async {
    final result = await _sheet<_PetResult>(_PetSheet(pet: pet, today: today));
    switch (result) {
      case null:
        return;
      case _DeletePet():
        await _run(() => _api.deletePet(_id, pet!.id));
      case _SavePet(pet: final saved):
        await _run(() => _api.savePet(_id, saved, isNew: pet == null));
    }
  }

  Future<void> _editCare(Pet pet, PetCare? care, DateTime today) async {
    final result = await _sheet<_CareResult>(_CareSheet(petName: pet.name, care: care, today: today));
    switch (result) {
      case null:
        return;
      case _DeleteCare():
        await _run(() => _api.deletePetCare(_id, care!.id));
      case _SaveCare(care: final saved):
        await _run(() => _api.savePetCare(_id, pet.id, saved, isNew: care == null));
    }
  }

  Future<void> _complete(PetCare care, DateTime today) async {
    final done = await _sheet<PetRecord>(_RecordSheet(care: care, today: today));
    if (done == null || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    if (!await _run(() => _api.completePetCare(_id, care, done))) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('«${care.title}» está feito.'.tr),
          persist: false,
          duration: const Duration(seconds: 6),
          action: SnackBarAction(
            label: 'Desfazer'.tr,
            onPressed: () {
              if (mounted) _run(() => _api.deletePetRecord(_id, done.id));
            },
          ),
        ),
      );
  }

  Future<void> _addRecord(Pet pet, DateTime today) async {
    final record = await _sheet<PetRecord>(_RecordSheet(care: null, today: today));
    if (record != null) await _run(() => _api.addPetRecord(_id, pet.id, record));
  }

  Future<void> _deleteRecord(PetRecord record) async {
    final sure = await confirmAction(
      context,
      'Apagar «${record.title}»?'.tr,
      'Se foi o último registo deste cuidado, ele volta à data que tinha.'.tr,
      'Apagar'.tr,
    );
    if (sure) await _run(() => _api.deletePetRecord(_id, record.id));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('Animais'.tr)),
    body: LiveLoaderView(loader: _loader, builder: _content),
  );

  Widget _content(BuildContext context, _PetsData data) {
    final today = data.details.todayAt(clock.now());
    return ListView(
      padding: readablePadding(context, bottom: 24),
      children: [
        if (data.pets.isEmpty)
          StateView(
            icon: Icons.pets_rounded,
            title: 'Ainda não há animais'.tr,
            message: _access.canManage
                ? 'Junta o cão, o gato ou o peixe: a app lembra as vacinas e mostra a todos se já comeu.'.tr
                : 'Quando um adulto juntar um animal, aparece aqui.'.tr,
            inList: true,
          ),
        for (final pet in data.pets) _pet(data, pet, today),
        if (_access.canManage)
          TextButton.icon(
            onPressed: () => _editPet(null, today),
            icon: const Icon(Icons.add_rounded),
            label: Text('Juntar animal'.tr),
          ),
      ],
    );
  }

  Widget _pet(_PetsData data, Pet pet, DateTime today) {
    final theme = Theme.of(context);
    final canManage = _access.canManage;
    final about = [pet.species.label, ?pet.breed, ?pet.age(today)].join(' · ');
    final facts = [
      if (pet.food case final v?) ('Ração'.tr, v),
      if (pet.vetName case final v?) ('Veterinário'.tr, v),
      if (pet.vetPhone case final v?) ('Telefone do veterinário'.tr, v),
      if (pet.chip case final v?) ('Número do chip'.tr, v),
      if (pet.birthDate case final v?) ('Data de nascimento'.tr, formatShortDate(v)),
      if (pet.notes case final v?) ('Notas'.tr, v),
    ];
    return Card(
      key: ValueKey('pet-${pet.id}'),
      margin: const EdgeInsets.only(bottom: KubicoSpace.s16),
      child: Padding(
        padding: const EdgeInsets.all(KubicoSpace.s16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 20,
                  backgroundColor: theme.colorScheme.secondaryContainer,
                  foregroundColor: theme.colorScheme.onSecondaryContainer,
                  child: Icon(pet.species.icon),
                ),
                const SizedBox(width: KubicoSpace.s12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(pet.name, style: theme.textTheme.titleLarge),
                      Text(
                        about,
                        style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                if (canManage)
                  IconButton(
                    tooltip: 'Mudar «${pet.name}»'.tr,
                    icon: const Icon(Icons.edit_rounded),
                    onPressed: () => _editPet(pet, today),
                  ),
              ],
            ),
            if (pet.mealsPerDay > 0) ...[
              const SizedBox(height: KubicoSpace.s12),
              Text('Refeições de hoje'.tr, style: theme.textTheme.titleMedium),
              for (var n = 1; n <= pet.mealsPerDay; n++) _meal(data, pet, n),
            ],
            const SizedBox(height: KubicoSpace.s12),
            Text('Cuidados'.tr, style: theme.textTheme.titleMedium),
            if (pet.care.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: KubicoSpace.s4),
                child: Text('Nada marcado.'.tr, style: theme.textTheme.bodyMedium),
              ),
            for (final care in pet.care) _care(pet, care, today),
            if (canManage)
              TextButton.icon(
                onPressed: () => _editCare(pet, null, today),
                icon: const Icon(Icons.add_rounded),
                label: Text('Juntar cuidado'.tr),
              ),
            _section('O que já se fez'.tr, [
              if (pet.records.isEmpty) Text('Ainda nada registado.'.tr, style: theme.textTheme.bodyMedium),
              for (final r in pet.records) _record(r),
              if (canManage)
                TextButton.icon(
                  onPressed: () => _addRecord(pet, today),
                  icon: const Icon(Icons.add_rounded),
                  label: Text('Registar peso ou visita'.tr),
                ),
            ]),
            if (facts.isNotEmpty)
              _section('Dados e veterinário'.tr, [
                if (pet.vetPhone case final phone?) ...[CallButton(phone), const SizedBox(height: KubicoSpace.s8)],
                for (final (label, value) in facts) _Fact(label, value),
              ]),
          ],
        ),
      ),
    );
  }

  Widget _section(String title, List<Widget> children) => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    shape: const Border(),
    expandedAlignment: Alignment.centerLeft,
    expandedCrossAxisAlignment: CrossAxisAlignment.start,
    title: Text(title, style: Theme.of(context).textTheme.titleMedium),
    children: children,
  );

  Widget _meal(_PetsData data, Pet pet, int number) {
    final meal = pet.meal(number);
    final who = meal == null ? null : data.details.member(meal.userId)?.displayName;
    return WindowCheckTheme(
      child: CheckboxListTile(
        checkboxScaleFactor: WindowCheckTheme.scale,
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        value: meal != null,
        title: Text(pet.mealsPerDay == 1 ? 'Já comeu'.tr : '$number.ª refeição'.tr),
        subtitle: meal == null
            ? null
            : Text(who == null ? 'Às ${formatTime(meal.at)}'.tr : '$who, às ${formatTime(meal.at)}'.tr),
        onChanged: _access.canParticipate
            ? (fed) => _run(() => _api.feedPet(_id, pet.id, number, fed: fed ?? false))
            : null,
      ),
    );
  }

  Widget _care(Pet pet, PetCare care, DateTime today) {
    final late = care.nextDate.isBefore(today);
    // A janela só acende quando está na altura: uma vacina de daqui a um ano não está por fazer.
    final soon = !care.nextDate.isAfter(DateTime(today.year, today.month, today.day + 7));
    final when = [
      capitalize(describePetDue(care.nextDate, today)),
      if (care.every case final every?) care.unit.describe(every).toLowerCase(),
    ].join(' · ');
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(care.kind.icon),
      title: Text(care.title),
      subtitle: Text(when, style: late ? TextStyle(color: context.kubico.warning) : null),
      onTap: _access.canManage ? () => _editCare(pet, care, today) : null,
      trailing: _access.canManage
          ? IconButton(
              tooltip: 'Marcar «${care.title}» como feito'.tr,
              icon: soon ? const WindowPane() : const Icon(Icons.check_rounded),
              onPressed: () => _complete(care, today),
            )
          : null,
    );
  }

  Widget _record(PetRecord record) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: Icon(record.kind.icon),
    title: Text(record.title),
    subtitle: Text(
      [
        formatShortDate(record.date),
        if (record.weightGrams case final grams?) formatWeight(grams),
        ?record.notes,
      ].join(' · '),
    ),
    trailing: _access.canManage
        ? IconButton(
            tooltip: 'Apagar «${record.title}»'.tr,
            icon: const Icon(Icons.delete_outline_rounded),
            onPressed: () => _deleteRecord(record),
          )
        : null,
  );
}

class _Fact extends StatelessWidget {
  const _Fact(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: KubicoSpace.s8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          // Para copiar o telefone ou o número do chip.
          SelectableText(value, style: theme.textTheme.bodyLarge),
        ],
      ),
    );
  }
}

String? _textOf(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();

sealed class _PetResult {
  const _PetResult();
}

class _DeletePet extends _PetResult {
  const _DeletePet();
}

class _SavePet extends _PetResult {
  const _SavePet(this.pet);

  final Pet pet;
}

/// Os dados de um animal.
class _PetSheet extends StatefulWidget {
  const _PetSheet({required this.pet, required this.today});

  final Pet? pet;
  final DateTime today;

  @override
  State<_PetSheet> createState() => _PetSheetState();
}

class _PetSheetState extends State<_PetSheet> {
  late PetSpecies _species = widget.pet?.species ?? PetSpecies.dog;
  late final _name = TextEditingController(text: widget.pet?.name ?? '');
  late final _breed = TextEditingController(text: widget.pet?.breed ?? '');
  late final _food = TextEditingController(text: widget.pet?.food ?? '');
  late final _vet = TextEditingController(text: widget.pet?.vetName ?? '');
  late final _phone = TextEditingController(text: widget.pet?.vetPhone ?? '');
  late final _chip = TextEditingController(text: widget.pet?.chip ?? '');
  late final _notes = TextEditingController(text: widget.pet?.notes ?? '');
  late DateTime? _birth = widget.pet?.birthDate;
  late int _meals = widget.pet?.mealsPerDay ?? 2;
  String? _error;

  @override
  void dispose() {
    for (final c in [_name, _breed, _food, _vet, _phone, _chip, _notes]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _pickBirth() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _birth ?? widget.today,
      firstDate: DateTime(widget.today.year - 100),
      lastDate: widget.today,
    );
    if (picked != null) setState(() => _birth = picked);
  }

  void _save() {
    final name = _textOf(_name);
    if (name == null) {
      setState(() => _error = 'Escreve o nome do animal.'.tr);
      return;
    }
    Navigator.pop(
      context,
      _SavePet(
        Pet(
          id: widget.pet?.id ?? newItemId(),
          name: name,
          species: _species,
          breed: _textOf(_breed),
          birthDate: _birth,
          chip: _textOf(_chip),
          vetName: _textOf(_vet),
          vetPhone: _textOf(_phone),
          food: _textOf(_food),
          notes: _textOf(_notes),
          mealsPerDay: _meals,
        ),
      ),
    );
  }

  Future<void> _delete() async {
    final sure = await confirmAction(
      context,
      'Tirar «${widget.pet!.name}»?'.tr,
      'Os cuidados e tudo o que já se registou também se apagam. Isto não se pode desfazer.'.tr,
      'Tirar'.tr,
    );
    if (sure && mounted) Navigator.pop(context, const _DeletePet());
  }

  Widget _field(TextEditingController controller, String label, int max, {String? hint, bool phone = false}) =>
      TextField(
        controller: controller,
        maxLength: max,
        keyboardType: phone ? TextInputType.phone : null,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(labelText: label, hintText: hint, counterText: ''),
      );

  @override
  Widget build(BuildContext context) => _SheetBody(
    title: widget.pet == null ? 'Juntar animal'.tr : 'Mudar «${widget.pet!.name}»'.tr,
    onSave: _save,
    onDelete: widget.pet == null ? null : _delete,
    deleteLabel: 'Tirar da casa'.tr,
    children: [
      Wrap(
        spacing: KubicoSpace.s8,
        runSpacing: KubicoSpace.s8,
        children: [
          for (final s in PetSpecies.values)
            ChoiceChip(
              avatar: Icon(s.icon),
              label: Text(s.label),
              selected: _species == s,
              showCheckmark: false,
              onSelected: (_) => setState(() => _species = s),
            ),
        ],
      ),
      const SizedBox(height: KubicoSpace.s12),
      TextField(
        controller: _name,
        maxLength: 60,
        textCapitalization: TextCapitalization.words,
        decoration: InputDecoration(labelText: 'Nome'.tr, errorText: _error, counterText: ''),
      ),
      const SizedBox(height: KubicoSpace.s12),
      Text('Refeições por dia'.tr, style: Theme.of(context).textTheme.titleSmall),
      const SizedBox(height: KubicoSpace.s8),
      Wrap(
        spacing: KubicoSpace.s8,
        runSpacing: KubicoSpace.s8,
        children: [
          for (var n = 0; n <= 6; n++)
            ChoiceChip(
              label: Text(n == 0 ? 'Não marcar'.tr : '$n'),
              selected: _meals == n,
              showCheckmark: false,
              onSelected: (_) => setState(() => _meals = n),
            ),
        ],
      ),
      const SizedBox(height: KubicoSpace.s12),
      _field(_food, 'Ração'.tr, 200, hint: '80 g de manhã e à noite…'.tr),
      const SizedBox(height: KubicoSpace.s12),
      _field(_breed, 'Raça (opcional)'.tr, 80),
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.cake_rounded),
        title: Text(_birth == null ? 'Data de nascimento'.tr : 'Nasceu a ${formatShortDate(_birth!)}'.tr),
        trailing: _birth == null
            ? null
            : IconButton(
                tooltip: 'Tirar a data'.tr,
                icon: const Icon(Icons.close_rounded),
                onPressed: () => setState(() => _birth = null),
              ),
        onTap: _pickBirth,
      ),
      _field(_vet, 'Veterinário'.tr, 100),
      const SizedBox(height: KubicoSpace.s12),
      _field(_phone, 'Telefone do veterinário'.tr, 40, phone: true),
      const SizedBox(height: KubicoSpace.s12),
      _field(_chip, 'Número do chip'.tr, 40),
      const SizedBox(height: KubicoSpace.s12),
      TextField(
        controller: _notes,
        maxLength: 1000,
        minLines: 1,
        maxLines: 4,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(labelText: 'Notas'.tr, counterText: ''),
      ),
    ],
  );
}

sealed class _CareResult {
  const _CareResult();
}

class _DeleteCare extends _CareResult {
  const _DeleteCare();
}

class _SaveCare extends _CareResult {
  const _SaveCare(this.care);

  final PetCare care;
}

/// Um cuidado: o quê, quando é a próxima vez e de quanto em quanto tempo.
class _CareSheet extends StatefulWidget {
  const _CareSheet({required this.petName, required this.care, required this.today});

  final String petName;
  final PetCare? care;
  final DateTime today;

  @override
  State<_CareSheet> createState() => _CareSheetState();
}

class _CareSheetState extends State<_CareSheet> {
  /// As repetições que se oferecem.
  static const _options = <(int, PetCareUnit)?>[
    null,
    (1, PetCareUnit.week),
    (2, PetCareUnit.week),
    (1, PetCareUnit.month),
    (2, PetCareUnit.month),
    (3, PetCareUnit.month),
    (6, PetCareUnit.month),
    (1, PetCareUnit.year),
    (3, PetCareUnit.year),
  ];

  late PetCareKind _kind = widget.care?.kind ?? PetCareKind.vaccine;
  late final _title = TextEditingController(text: widget.care?.title ?? _kind.label);
  late DateTime _next = widget.care?.nextDate ?? widget.today;
  late (int, PetCareUnit)? _repeat = widget.care == null
      ? _kind.usual
      : switch (widget.care!.every) {
          final every? => (every, widget.care!.unit),
          null => null,
        };
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  void _choose(PetCareKind kind) => setState(() {
    // O nome acompanha o tipo enquanto ninguém o escrever.
    if (_title.text.trim().isEmpty || _title.text == _kind.label) _title.text = kind.label;
    if (widget.care == null) _repeat = kind.usual;
    _kind = kind;
  });

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _next,
      firstDate: DateTime(widget.today.year - 5),
      lastDate: DateTime(widget.today.year + 10),
    );
    if (picked != null) setState(() => _next = picked);
  }

  void _save() {
    final title = _textOf(_title);
    if (title == null) {
      setState(() => _error = 'Diz o que é para fazer.'.tr);
      return;
    }
    Navigator.pop(
      context,
      _SaveCare(
        PetCare(
          id: widget.care?.id ?? newItemId(),
          kind: _kind,
          title: title,
          nextDate: _next,
          every: _repeat?.$1,
          unit: _repeat?.$2 ?? PetCareUnit.month,
        ),
      ),
    );
  }

  Future<void> _delete() async {
    final sure = await confirmAction(
      context,
      'Apagar «${widget.care!.title}»?'.tr,
      'Deixa de se lembrar. O que já se fez continua registado.'.tr,
      'Apagar'.tr,
    );
    if (sure && mounted) Navigator.pop(context, const _DeleteCare());
  }

  @override
  Widget build(BuildContext context) => _SheetBody(
    title: widget.care == null ? 'Cuidado de ${widget.petName}'.tr : 'Mudar'.tr,
    onSave: _save,
    onDelete: widget.care == null ? null : _delete,
    children: [
      Wrap(
        spacing: KubicoSpace.s8,
        runSpacing: KubicoSpace.s8,
        children: [
          for (final k in PetCareKind.values)
            ChoiceChip(
              avatar: Icon(k.icon),
              label: Text(k.label),
              selected: _kind == k,
              showCheckmark: false,
              onSelected: (_) => _choose(k),
            ),
        ],
      ),
      const SizedBox(height: KubicoSpace.s12),
      TextField(
        controller: _title,
        maxLength: 100,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(labelText: 'O quê?'.tr, errorText: _error, counterText: ''),
      ),
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.event_rounded),
        title: Text('Próxima vez'.tr),
        subtitle: Text(formatLongDate(_next)),
        trailing: const Icon(Icons.edit_rounded),
        onTap: _pickDate,
      ),
      Text('Repete-se'.tr, style: Theme.of(context).textTheme.titleSmall),
      const SizedBox(height: KubicoSpace.s8),
      Wrap(
        spacing: KubicoSpace.s8,
        runSpacing: KubicoSpace.s8,
        children: [
          for (final option in {..._options, _repeat})
            ChoiceChip(
              label: Text(switch (option) {
                null => 'Só uma vez'.tr,
                (final every, final unit) => unit.describe(every),
              }),
              selected: _repeat == option,
              showCheckmark: false,
              onSelected: (_) => setState(() => _repeat = option),
            ),
        ],
      ),
    ],
  );
}

/// Marcar um cuidado como feito ([care]) ou registar outra coisa (o peso, uma visita). Devolve o registo.
class _RecordSheet extends StatefulWidget {
  const _RecordSheet({required this.care, required this.today});

  final PetCare? care;
  final DateTime today;

  @override
  State<_RecordSheet> createState() => _RecordSheetState();
}

class _RecordSheetState extends State<_RecordSheet> {
  static const _kinds = [PetCareKind.weight, PetCareKind.vet, PetCareKind.medicine, PetCareKind.other];

  late PetCareKind _kind = widget.care?.kind ?? PetCareKind.weight;
  late final _title = TextEditingController(text: widget.care?.title ?? _kind.label);
  final _weight = TextEditingController();
  final _notes = TextEditingController();
  late DateTime _date = widget.today;
  String? _titleError;
  String? _weightError;

  @override
  void dispose() {
    _title.dispose();
    _weight.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(widget.today.year - 30),
      lastDate: widget.today,
    );
    if (picked != null) setState(() => _date = picked);
  }

  void _save() {
    final title = _textOf(_title);
    final written = _textOf(_weight);
    final grams = written == null ? null : parseWeight(written);
    setState(() {
      _titleError = title == null ? 'Diz o que se fez.'.tr : null;
      _weightError = (written != null || _kind == PetCareKind.weight) && grams == null
          ? 'Escreve o peso em quilos, por exemplo 4,3.'.tr
          : null;
    });
    if (_titleError != null || _weightError != null) return;
    Navigator.pop(
      context,
      PetRecord(id: newItemId(), kind: _kind, title: title!, date: _date, weightGrams: grams, notes: _textOf(_notes)),
    );
  }

  @override
  Widget build(BuildContext context) => _SheetBody(
    title: widget.care == null ? 'Registar peso ou visita'.tr : 'Marcar «${widget.care!.title}» como feito'.tr,
    saveLabel: widget.care == null ? null : 'Está feito'.tr,
    onSave: _save,
    children: [
      if (widget.care == null) ...[
        Wrap(
          spacing: KubicoSpace.s8,
          runSpacing: KubicoSpace.s8,
          children: [
            for (final k in _kinds)
              ChoiceChip(
                avatar: Icon(k.icon),
                label: Text(k.label),
                selected: _kind == k,
                showCheckmark: false,
                onSelected: (_) => setState(() {
                  if (_title.text.trim().isEmpty || _title.text == _kind.label) _title.text = k.label;
                  _kind = k;
                }),
              ),
          ],
        ),
        const SizedBox(height: KubicoSpace.s12),
        TextField(
          controller: _title,
          maxLength: 100,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(labelText: 'O quê?'.tr, errorText: _titleError, counterText: ''),
        ),
      ],
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.event_rounded),
        title: Text('Em que dia'.tr),
        subtitle: Text(formatLongDate(_date)),
        trailing: const Icon(Icons.edit_rounded),
        onTap: _pickDate,
      ),
      TextField(
        controller: _weight,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(
          labelText: _kind == PetCareKind.weight ? 'Peso em quilos'.tr : 'Peso em quilos (opcional)'.tr,
          errorText: _weightError,
        ),
      ),
      const SizedBox(height: KubicoSpace.s12),
      TextField(
        controller: _notes,
        maxLength: 1000,
        minLines: 1,
        maxLines: 4,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(labelText: 'Notas'.tr, counterText: ''),
      ),
    ],
  );
}

class _SheetBody extends StatelessWidget {
  const _SheetBody({
    required this.title,
    required this.children,
    required this.onSave,
    this.onDelete,
    this.saveLabel,
    this.deleteLabel,
  });

  final String title;
  final List<Widget> children;
  final VoidCallback onSave;
  final VoidCallback? onDelete;
  final String? saveLabel;
  final String? deleteLabel;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: KubicoSpace.s12),
          ...children,
          const SizedBox(height: KubicoSpace.s12),
          FilledButton(onPressed: onSave, child: Text(saveLabel ?? 'Guardar'.tr)),
          if (onDelete != null)
            TextButton(
              onPressed: onDelete,
              style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
              child: Text(deleteLabel ?? 'Apagar'.tr),
            ),
        ],
      ),
    ),
  );
}
