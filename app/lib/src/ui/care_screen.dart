import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../households/invite_link.dart';
import '../l10n/strings.dart';
import '../realtime/household_realtime.dart';
import '../realtime/live_loader.dart';
import '../shopping/shopping_repository.dart' show newItemId;
import 'care_words.dart';
import 'dates_pt.dart';
import 'design/components.dart';
import 'design/house.dart';
import 'theme.dart';

/// "Fica com as crianças": quem fica e quando, e a folha com o que é preciso saber. Os adultos marcam; quem fica vê só a
/// sua.
class CareScreen extends StatefulWidget {
  const CareScreen({super.key, required this.household});

  final HouseholdSummary household;

  @override
  State<CareScreen> createState() => _CareScreenState();
}

class _CareScreenState extends State<CareScreen> {
  late final LiveLoader<(HouseholdDetails, Care)> _loader = LiveLoader(
    realtime: context.read<HouseholdRealtime>(),
    when: (event) => event is CareChanged || event is MembersChanged,
    fetch: () {
      final api = context.read<ApiClient>();
      return (api.getHousehold(widget.household.id), api.getCare(widget.household.id)).wait;
    },
  );

  String get _householdId => widget.household.id;
  bool get _manages => widget.household.role.canManageContent;

  @override
  void dispose() {
    _loader.dispose();
    super.dispose();
  }

  Future<void> _edit(HouseholdDetails details, [CareStay? stay]) async {
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => _StayEditor(householdId: _householdId, details: details, stay: stay),
      ),
    );
    if (saved == true && mounted) await _loader.load();
  }

  Future<void> _editInfo(HouseholdDetails details, CareInfo info) async {
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => _InfoEditor(householdId: _householdId, details: details, info: info),
      ),
    );
    if (saved == true && mounted) await _loader.load();
  }

  Future<void> _delete(CareStay stay) async {
    final sure = await confirmAction(
      context,
      'Apagar esta marcação?'.tr,
      stay.caregiverUserId == null
          ? '${stay.caregiverName} deixa de poder ver a folha, e o convite deixa de servir.'.tr
          : '${stay.caregiverName} deixa de poder ver a folha e a saúde das crianças.'.tr,
      'Apagar'.tr,
    );
    if (!sure || !mounted) return;
    try {
      await context.read<ApiClient>().deleteStay(_householdId, stay.id);
      await _loader.load();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _invite(CareStay stay, String householdName) async {
    try {
      final invite = await context.read<ApiClient>().inviteCaregiver(_householdId, stay.id);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => _CaregiverInvite(invite: invite, stay: stay, householdName: householdName),
      );
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('Fica com as crianças'.tr)),
    floatingActionButton: _manages
        ? ListenableBuilder(
            listenable: _loader,
            builder: (context, _) => switch (_loader.data) {
              (final details, _) when details.members.any((m) => m.role == HouseholdRole.child) =>
                FloatingActionButton.extended(
                  onPressed: () => _edit(details),
                  icon: const Icon(Icons.add_rounded),
                  label: Text('Marcar quem fica'.tr),
                ),
              _ => const SizedBox.shrink(),
            },
          )
        : null,
    body: LiveLoaderView(
      loader: _loader,
      builder: (context, data) {
        final (details, care) = data;
        final info = care.info;
        final hasChildren = details.members.any((m) => m.role == HouseholdRole.child);
        return RefreshIndicator(
          onRefresh: _loader.load,
          child: ListView(
            padding: readablePadding(context, bottom: 96),
            children: [
              if (_manages && !hasChildren)
                StateView(
                  icon: Icons.child_care_rounded,
                  title: 'Ainda não há crianças na casa'.tr,
                  message:
                      'Junta o perfil de cada criança em «Membros e convites», e depois marca quem fica com elas.'.tr,
                  inList: true,
                )
              else if (care.stays.isEmpty)
                StateView(
                  icon: Icons.child_care_rounded,
                  title: 'Ninguém marcado'.tr,
                  message: _manages
                      ? 'Marca quando os avós ou a ama ficam com as crianças. Desde a véspera e até ao fim, veem a folha com os contactos, a saúde e as rotinas.'
                            .tr
                      : 'Quando ficares com as crianças, a folha com o que precisas de saber aparece aqui.'.tr,
                  inList: true,
                ),
              for (final stay in care.stays) _tile(details, stay),
              if (info != null && hasChildren) ...[
                SectionHeader(
                  'O que é bom saber'.tr,
                  icon: Icons.menu_book_rounded,
                  action: TextButton(
                    onPressed: () => _editInfo(details, info),
                    child: Text(info.isEmpty ? 'Escrever'.tr : 'Mudar'.tr),
                  ),
                ),
                if (info.isEmpty)
                  Text(
                    'A morada, a quem ligar primeiro, a senha do Wi-Fi, a que horas se deitam, o que os acalma. Escreve-se uma vez e serve para todas.'
                        .tr,
                  )
                else ...[
                  if (info.address case final address?) _Fact(Icons.place_rounded, address),
                  for (final c in info.contacts) _Fact(Icons.call_rounded, '${c.name} · ${c.phone}'),
                  if (info.house case final house?) _Fact(Icons.cottage_rounded, house),
                  for (final c in info.children.entries)
                    if (details.member(c.key) case final m?)
                      _Fact(Icons.child_care_rounded, '${m.displayName}: ${c.value}'),
                ],
                const SizedBox(height: KubicoSpace.s8),
                Text(
                  'As alergias, os medicamentos, as rotinas e a escola juntam-se sozinhos à folha.'.tr,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ],
            ],
          ),
        );
      },
    ),
  );

  Widget _tile(HouseholdDetails details, CareStay stay) {
    final theme = Theme.of(context);
    final who = details.member(stay.caregiverUserId);
    final now = clock.now();
    final children = joinNames([for (final id in stay.childIds) ?details.member(id)?.displayName]);
    final mine = !_manages;
    return Padding(
      key: ValueKey(stay.id),
      padding: const EdgeInsets.symmetric(vertical: KubicoSpace.s8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: who == null
                ? const Icon(Icons.person_rounded, size: 36)
                : ExcludeSemantics(
                    child: MemberAvatar(name: who.displayName, color: who.color, emoji: who.avatar, photo: who.photo),
                  ),
            title: Text(mine ? 'Ficas com: $children'.tr : '${stay.caregiverName} fica com: $children'.tr),
            subtitle: Text(
              [
                describeStay(stay),
                if (!stay.startsAt.isAfter(now)) 'agora'.tr,
                if (!mine && who == null) 'sem acesso à app'.tr,
              ].join(' · '),
            ),
            trailing: mine
                ? null
                : PopupMenuButton<VoidCallback>(
                    tooltip: 'Opções'.tr,
                    onSelected: (run) => run(),
                    itemBuilder: (_) => [
                      PopupMenuItem(value: () => _edit(details, stay), child: Text('Mudar'.tr)),
                      PopupMenuItem(value: () => _delete(stay), child: Text('Apagar'.tr)),
                    ],
                  ),
          ),
          Wrap(
            spacing: KubicoSpace.s8,
            runSpacing: KubicoSpace.s8,
            children: [
              if (stay.isOpen)
                FilledButton.tonalIcon(
                  onPressed: () => Navigator.push<void>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => CareSheetScreen(household: widget.household, stayId: stay.id),
                    ),
                  ),
                  icon: const Icon(Icons.description_rounded),
                  label: Text('Ver a folha'.tr),
                )
              else
                Text('A folha abre na véspera, a esta hora.'.tr, style: theme.textTheme.bodyMedium),
              if (who == null && widget.household.role.canManageMembers)
                OutlinedButton.icon(
                  onPressed: () => _invite(stay, details.name),
                  icon: const Icon(Icons.person_add_rounded),
                  label: Text('Convidar'.tr),
                ),
            ],
          ),
          const Divider(height: KubicoSpace.s24),
        ],
      ),
    );
  }
}

class _Fact extends StatelessWidget {
  const _Fact(this.icon, this.text);

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: KubicoSpace.s4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 20, color: Theme.of(context).colorScheme.onSurfaceVariant),
        const SizedBox(width: KubicoSpace.s12),
        Expanded(child: Text(text)),
      ],
    ),
  );
}

/// O convite para quem fica: entra como convidado e o acesso acaba sozinho.
class _CaregiverInvite extends StatelessWidget {
  const _CaregiverInvite({required this.invite, required this.stay, required this.householdName});

  final Invite invite;
  final CareStay stay;
  final String householdName;

  @override
  Widget build(BuildContext context) {
    final link = inviteLink(invite.code);
    final until = stay.endsAt;
    return AlertDialog(
      scrollable: true,
      title: Text('Convidar ${stay.caregiverName}'.tr),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Cria uma conta com este código e entra como convidado. Vê a folha desde a véspera, e sai da casa sozinho quando acabar (${formatDayMonthShort(until)} às ${formatTime(until)}).'
                .tr,
          ),
          const SizedBox(height: KubicoSpace.s16),
          Center(child: SelectableText(invite.code, style: Theme.of(context).textTheme.headlineMedium)),
          const SizedBox(height: KubicoSpace.s8),
          Text('Serve uma vez, para uma pessoa.'.tr),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text('Fechar'.tr)),
        FilledButton(
          onPressed: () {
            Clipboard.setData(
              ClipboardData(
                text: [
                  'Convidei-te para a casa «$householdName» no Kubico.'.tr,
                  'Código: ${invite.code}'.tr,
                  ?link,
                ].join('\n'),
              ),
            );
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Convite copiado.'.tr)));
          },
          child: Text('Copiar convite'.tr),
        ),
      ],
    );
  }
}

/// Marcar quem fica: quem, com quem, de quando a quando, e o que há de especial.
class _StayEditor extends StatefulWidget {
  const _StayEditor({required this.householdId, required this.details, this.stay});

  final String householdId;
  final HouseholdDetails details;
  final CareStay? stay;

  @override
  State<_StayEditor> createState() => _StayEditorState();
}

class _StayEditorState extends State<_StayEditor> {
  final _id = newItemId();
  late final _name = TextEditingController(
    text: widget.stay?.caregiverUserId == null ? widget.stay?.caregiverName ?? '' : '',
  );
  late final _notes = TextEditingController(text: widget.stay?.notes ?? '');
  late final _children = [...widget.details.members.where((m) => m.role == HouseholdRole.child)];
  late final _people = [...widget.details.members.where((m) => m.role != HouseholdRole.child)]
    // Os convidados primeiro: é a eles que mais se pede.
    ..sort((a, b) => (a.role == HouseholdRole.guest ? 0 : 1) - (b.role == HouseholdRole.guest ? 0 : 1));
  late final Set<String> _chosen = {
    for (final c in _children)
      if (widget.stay?.childIds.contains(c.userId) ?? true) c.userId,
  };
  late String? _userId = widget.stay?.caregiverUserId;
  late DateTime _start;
  late DateTime _end;
  var _busy = false;

  @override
  void initState() {
    super.initState();
    final now = clock.now();
    _start = widget.stay?.startsAt ?? DateTime(now.year, now.month, now.day, now.hour + 1);
    _end = widget.stay?.endsAt ?? _start.add(const Duration(hours: 4));
  }

  @override
  void dispose() {
    _name.dispose();
    _notes.dispose();
    super.dispose();
  }

  String? get _problem => !_end.isAfter(_start)
      ? 'O fim tem de ser depois do início.'.tr
      : !_end.isAfter(clock.now())
      ? 'Escolhe um fim daqui para a frente.'.tr
      : null;

  bool get _ready =>
      !_busy && _problem == null && _chosen.isNotEmpty && (_userId != null || _name.text.trim().isNotEmpty);

  Future<void> _pick({required bool start, required bool time}) async {
    final value = start ? _start : _end;
    final now = clock.now();
    final date = time
        ? value
        : await showDatePicker(
            context: context,
            initialDate: value,
            firstDate: value.isBefore(now) ? value : now,
            lastDate: DateTime(now.year + 1, now.month, now.day),
          );
    final at = !time
        ? TimeOfDay.fromDateTime(value)
        : mounted
        ? await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(value))
        : null;
    if (date == null || at == null || !mounted) return;
    final picked = DateTime(date.year, date.month, date.day, at.hour, at.minute);
    setState(() {
      if (start) {
        // Mudar o início arrasta o fim, para ficar o mesmo tempo.
        _end = picked.add(_end.difference(_start));
        _start = picked;
      } else {
        _end = picked;
      }
    });
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    final notes = _notes.text.trim();
    final stay = CareStay(
      id: widget.stay?.id ?? _id,
      caregiverUserId: _userId,
      caregiverName: _name.text.trim(),
      startsAt: _start,
      endsAt: _end,
      childIds: [..._chosen],
      notes: notes.isEmpty ? null : notes,
    );
    try {
      await context.read<ApiClient>().saveStay(widget.householdId, stay, isNew: widget.stay == null);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      showError(context, e);
    }
  }

  Widget _when(String label, {required bool start}) {
    final value = start ? _start : _end;
    return Wrap(
      spacing: KubicoSpace.s8,
      runSpacing: KubicoSpace.s8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        ConstrainedBox(constraints: const BoxConstraints(minWidth: 64), child: Text(label)),
        OutlinedButton(
          onPressed: () => _pick(start: start, time: false),
          child: Text('${weekdayShortNames[value.weekday - 1]} ${formatDayMonthShort(value)}'),
        ),
        OutlinedButton(
          onPressed: () => _pick(start: start, time: true),
          child: Text(formatTime(value)),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.stay == null ? 'Marcar quem fica'.tr : 'Mudar a marcação'.tr),
        actions: [
          TextButton(onPressed: _ready ? _save : null, child: Text('Guardar'.tr)),
          const SizedBox(width: KubicoSpace.s8),
        ],
      ),
      body: ListView(
        padding: readablePadding(context, top: 16, bottom: 32),
        children: [
          Text('Quem fica?'.tr, style: theme.textTheme.titleMedium),
          const SizedBox(height: KubicoSpace.s8),
          Wrap(
            spacing: KubicoSpace.s8,
            children: [
              for (final m in _people)
                ChoiceChip(
                  avatar: MemberAvatar(name: m.displayName, color: m.color, emoji: m.avatar, photo: m.photo, size: 24),
                  label: Text(m.displayName),
                  selected: _userId == m.userId,
                  onSelected: (_) => setState(() => _userId = m.userId),
                ),
              ChoiceChip(
                label: Text('Outra pessoa'.tr),
                selected: _userId == null,
                onSelected: (_) => setState(() => _userId = null),
              ),
            ],
          ),
          if (_userId == null) ...[
            const SizedBox(height: KubicoSpace.s12),
            TextField(
              controller: _name,
              maxLength: 60,
              buildCounter: quietCounter,
              textCapitalization: TextCapitalization.words,
              decoration: InputDecoration(
                labelText: 'Nome'.tr,
                helperText: 'Depois podes convidar, ou mandar a folha por mensagem.'.tr,
                helperMaxLines: 3,
              ),
              onChanged: (_) => setState(() {}),
            ),
          ],
          const SizedBox(height: KubicoSpace.s16),
          Text('Com quem?'.tr, style: theme.textTheme.titleMedium),
          const SizedBox(height: KubicoSpace.s8),
          Wrap(
            spacing: KubicoSpace.s8,
            children: [
              for (final c in _children)
                FilterChip(
                  label: Text(c.displayName),
                  selected: _chosen.contains(c.userId),
                  onSelected: (on) => setState(() => on ? _chosen.add(c.userId) : _chosen.remove(c.userId)),
                ),
            ],
          ),
          const SizedBox(height: KubicoSpace.s16),
          Text('Quando?'.tr, style: theme.textTheme.titleMedium),
          const SizedBox(height: KubicoSpace.s8),
          _when('Começa'.tr, start: true),
          const SizedBox(height: KubicoSpace.s8),
          _when('Acaba'.tr, start: false),
          if (_problem case final problem?)
            Padding(
              padding: const EdgeInsets.only(top: KubicoSpace.s8),
              child: Text(problem, style: TextStyle(color: theme.colorScheme.error)),
            ),
          const SizedBox(height: KubicoSpace.s16),
          TextField(
            controller: _notes,
            maxLength: 1000,
            maxLines: null,
            minLines: 3,
            buildCounter: quietCounter,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(labelText: 'Desta vez, é preciso saber…'.tr, alignLabelWithHint: true),
          ),
          const SizedBox(height: KubicoSpace.s16),
          Text(
            'Quem fica vê a folha e a saúde destas crianças desde a véspera até ao fim. Pode marcar os medicamentos como tomados, e recebe os lembretes deles.'
                .tr,
            style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

/// O que é bom saber da casa e de cada criança.
class _InfoEditor extends StatefulWidget {
  const _InfoEditor({required this.householdId, required this.details, required this.info});

  final String householdId;
  final HouseholdDetails details;
  final CareInfo info;

  @override
  State<_InfoEditor> createState() => _InfoEditorState();
}

class _InfoEditorState extends State<_InfoEditor> {
  static const _maxContacts = 6;

  late final _address = TextEditingController(text: widget.info.address ?? '');
  late final _house = TextEditingController(text: widget.info.house ?? '');
  late final _contacts = [
    for (final c in widget.info.contacts)
      (name: TextEditingController(text: c.name), phone: TextEditingController(text: c.phone)),
    if (widget.info.contacts.isEmpty) (name: TextEditingController(), phone: TextEditingController()),
  ];
  late final _children = {
    for (final m in widget.details.members)
      if (m.role == HouseholdRole.child) m: TextEditingController(text: widget.info.children[m.userId] ?? ''),
  };
  var _busy = false;

  @override
  void dispose() {
    _address.dispose();
    _house.dispose();
    for (final c in _contacts) {
      c.name.dispose();
      c.phone.dispose();
    }
    for (final c in _children.values) {
      c.dispose();
    }
    super.dispose();
  }

  static String? _text(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();

  Future<void> _save() async {
    setState(() => _busy = true);
    try {
      await context.read<ApiClient>().saveCareInfo(
        widget.householdId,
        CareInfo(
          address: _text(_address),
          house: _text(_house),
          contacts: [
            for (final c in _contacts)
              if (_text(c.name) != null || _text(c.phone) != null) CareContact(c.name.text.trim(), c.phone.text.trim()),
          ],
          children: {for (final c in _children.entries) c.key.userId: ?_text(c.value)},
        ),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      showError(context, e);
    }
  }

  Widget _box(TextEditingController controller, String label, {int max = 1000, int lines = 1, String? hint}) => Padding(
    padding: const EdgeInsets.only(bottom: KubicoSpace.s12),
    child: TextField(
      controller: controller,
      maxLength: max,
      maxLines: null,
      minLines: lines,
      buildCounter: quietCounter,
      textCapitalization: TextCapitalization.sentences,
      decoration: InputDecoration(labelText: label, helperText: hint, helperMaxLines: 4, alignLabelWithHint: lines > 1),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text('O que é bom saber'.tr),
        actions: [
          TextButton(onPressed: _busy ? null : _save, child: Text('Guardar'.tr)),
          const SizedBox(width: KubicoSpace.s8),
        ],
      ),
      body: ListView(
        padding: readablePadding(context, top: 16, bottom: 32),
        children: [
          Text('A quem ligar primeiro'.tr, style: theme.textTheme.titleMedium),
          const SizedBox(height: KubicoSpace.s8),
          for (final c in _contacts)
            Padding(
              padding: const EdgeInsets.only(bottom: KubicoSpace.s12),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: c.name,
                      maxLength: 80,
                      buildCounter: quietCounter,
                      textCapitalization: TextCapitalization.words,
                      decoration: InputDecoration(labelText: 'Nome'.tr),
                    ),
                  ),
                  const SizedBox(width: KubicoSpace.s8),
                  Expanded(
                    child: TextField(
                      controller: c.phone,
                      maxLength: 40,
                      buildCounter: quietCounter,
                      keyboardType: TextInputType.phone,
                      decoration: InputDecoration(labelText: 'Telefone'.tr),
                    ),
                  ),
                ],
              ),
            ),
          if (_contacts.length < _maxContacts)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () =>
                    setState(() => _contacts.add((name: TextEditingController(), phone: TextEditingController()))),
                icon: const Icon(Icons.add_rounded),
                label: Text('Juntar contacto'.tr),
              ),
            ),
          const SizedBox(height: KubicoSpace.s8),
          Text('As crianças'.tr, style: theme.textTheme.titleMedium),
          const SizedBox(height: KubicoSpace.s8),
          for (final c in _children.entries)
            _box(c.value, c.key.displayName, lines: 2, hint: 'A que horas se deita, o que come, o que o acalma.'.tr),
          Text('A casa'.tr, style: theme.textTheme.titleMedium),
          const SizedBox(height: KubicoSpace.s8),
          _box(_address, 'Morada'.tr, max: 200, hint: 'Para dizer ao 112, se for preciso.'.tr),
          _box(
            _house,
            'Regras e segredos da casa'.tr,
            max: 2000,
            lines: 3,
            hint: 'Wi-Fi, alarme, ecrãs, onde está o quê.'.tr,
          ),
          Text(
            'Fica guardado cifrado. Só o veem os adultos e quem fica com as crianças, enquanto fica.'.tr,
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

/// A folha: primeiro a quem ligar e as alergias, depois o dia.
class CareSheetScreen extends StatefulWidget {
  const CareSheetScreen({super.key, required this.household, required this.stayId});

  final HouseholdSummary household;
  final String stayId;

  @override
  State<CareSheetScreen> createState() => _CareSheetScreenState();
}

class _CareSheetScreenState extends State<CareSheetScreen> {
  late final LiveLoader<(HouseholdDetails, CareSheet)> _loader = LiveLoader(
    realtime: context.read<HouseholdRealtime>(),
    when: (event) =>
        event is CareChanged ||
        event is HealthChanged ||
        event is SchoolChanged ||
        event is CalendarEventUpserted ||
        event is CalendarEventDeleted,
    fetch: () {
      final api = context.read<ApiClient>();
      return (api.getHousehold(widget.household.id), api.getCareSheet(widget.household.id, widget.stayId)).wait;
    },
  );

  @override
  void dispose() {
    _loader.dispose();
    super.dispose();
  }

  Future<void> _copy(CareSheet sheet, String? Function(String?) nameOf) async {
    final sure = await confirmAction(
      context,
      'Copiar a folha?'.tr,
      'Tem a saúde das crianças e o que escreveste da casa. Manda-a só a quem fica com elas, numa conversa privada: depois de enviada, já não se apaga sozinha.'
          .tr,
      'Copiar'.tr,
    );
    if (!sure || !mounted) return;
    await Clipboard.setData(ClipboardData(text: careSheetText(sheet, nameOf)));
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Folha copiada.'.tr)));
  }

  Future<void> _dose(DoseInfo dose, bool taken) async {
    try {
      await context.read<ApiClient>().markDose(widget.household.id, dose, taken: taken);
      await _loader.load();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _loader,
    builder: (context, _) {
      String? nameOf(String? userId) => _loader.data?.$1.member(userId)?.displayName;
      return Scaffold(
        appBar: AppBar(
          title: Text('A folha'.tr),
          actions: [
            // Só quem é da casa a manda para fora.
            if (_loader.data case (_, final sheet) when widget.household.role.canManageContent)
              IconButton(
                tooltip: 'Copiar como texto'.tr,
                onPressed: () => _copy(sheet, nameOf),
                icon: const Icon(Icons.copy_rounded),
              ),
            const SizedBox(width: KubicoSpace.s4),
          ],
        ),
        body: LiveLoaderView(loader: _loader, builder: (context, data) => _sheet(data.$1, data.$2, nameOf)),
      );
    },
  );

  Widget _sheet(HouseholdDetails details, CareSheet sheet, String? Function(String?) nameOf) {
    final theme = Theme.of(context);
    final now = clock.now();
    final notes = theme.textTheme.bodyLarge;
    return RefreshIndicator(
      onRefresh: _loader.load,
      child: ListView(
        padding: readablePadding(context, top: 16, bottom: 48),
        children: [
          Text(
            '${sheet.stay.caregiverName} fica com: ${joinNames([for (final c in sheet.children) c.name])}'.tr,
            style: theme.textTheme.headlineSmall,
          ),
          Text(describeStay(sheet.stay), style: theme.textTheme.bodyLarge),
          if (sheet.stay.notes case final text?) ...[const SizedBox(height: KubicoSpace.s12), Text(text, style: notes)],
          SectionHeader('A quem ligar'.tr, icon: Icons.call_rounded),
          for (final c in [...sheet.info.contacts, ...emergencyNumbers])
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(c.name),
              subtitle: Text(c.phone),
              trailing: CallButton(c.phone, compact: true),
            ),
          if (sheet.info.address case final address?) _Fact(Icons.place_rounded, address),
          for (final child in sheet.children) ..._child(details, child),
          for (final day in sheet.days.where((d) => !d.isEmpty)) ..._day(details, day, now, nameOf),
          if (sheet.info.house case final house?) ...[
            SectionHeader('A casa'.tr, icon: Icons.cottage_rounded),
            Text(house, style: notes),
          ],
        ],
      ),
    );
  }

  List<Widget> _child(HouseholdDetails details, CareChild child) {
    final theme = Theme.of(context);
    final kubico = context.kubico;
    final health = child.health;
    final member = details.member(child.userId);
    Widget line(String label, String? value, [String? phone]) => value == null && phone == null
        ? const SizedBox.shrink()
        : ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(label, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            subtitle: value == '' ? null : Text([?value, ?phone].join(' · '), style: theme.textTheme.bodyLarge),
            trailing: phone == null ? null : CallButton(phone, compact: true),
          );
    return [
      const Divider(height: KubicoSpace.s32),
      Row(
        children: [
          if (member != null) ...[
            ExcludeSemantics(
              child: MemberAvatar(name: child.name, color: member.color, emoji: member.avatar, photo: member.photo),
            ),
            const SizedBox(width: KubicoSpace.s12),
          ],
          Expanded(
            child: Semantics(header: true, child: Text(child.name, style: theme.textTheme.headlineSmall)),
          ),
        ],
      ),
      const SizedBox(height: KubicoSpace.s8),
      if (health?.allergies case final allergies?)
        Container(
          padding: const EdgeInsets.all(KubicoSpace.s16),
          margin: const EdgeInsets.only(bottom: KubicoSpace.s8),
          decoration: BoxDecoration(
            color: kubico.warningContainer,
            borderRadius: BorderRadius.circular(KubicoRadius.field),
          ),
          child: Text(
            'Alergias: $allergies'.tr,
            style: theme.textTheme.titleLarge?.copyWith(color: kubico.onWarningContainer),
          ),
        ),
      // O silêncio lia-se como "não tem": diz-se que ninguém escreveu nada.
      if (health?.allergies == null) line('Alergias'.tr, noAllergiesNoted),
      line('Doenças e cuidados'.tr, health?.conditions),
      line(
        'Medicamentos'.tr,
        child.medications.isEmpty
            ? null
            : child.medications
                  .map(
                    (m) =>
                        [m.dose == null ? m.name : '${m.name} (${m.dose})', m.times.join(', '), ?m.notes].join(' · '),
                  )
                  .join('\n'),
      ),
      line('É bom saber'.tr, child.notes),
      for (final r in child.routines)
        line(
          r.timeOfDay == ChoreTimeOfDay.any ? r.title : '${r.title} (${r.timeOfDay.label.toLowerCase()})',
          [...r.steps, ?r.notes].join(', '),
        ),
      line('Médico'.tr, health?.doctor, health?.doctorPhone),
      line('Contacto de emergência'.tr, health?.emergencyContact, health?.emergencyPhone),
      line('Número de utente'.tr, health?.healthNumber),
      line('Notas de saúde'.tr, health?.notes),
      line('Escola'.tr, child.school, child.schoolPhone),
    ];
  }

  List<Widget> _day(HouseholdDetails details, CareDay day, DateTime now, String? Function(String?) nameOf) {
    final many = details.members.where((m) => m.role == HouseholdRole.child).length > 1;
    return [
      const Divider(height: KubicoSpace.s32),
      SectionHeader(
        DateUtils.isSameDay(day.date, now) ? 'Hoje'.tr : formatLongDate(day.date),
        icon: Icons.event_rounded,
      ),
      for (final s in day.school)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.school_rounded),
          title: Text('${nameOf(s.userId) ?? ''}: escola das ${s.start} às ${s.end}'.tr),
        ),
      for (final e in day.events)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(
            e.pickUpUserId == null && e.dropOffUserId == null ? Icons.event_rounded : Icons.directions_car_rounded,
          ),
          title: Text(
            '${e.startsAt == null ? 'Dia todo'.tr : '${formatTime(e.startsAt!)}–${formatTime(e.endsAt!)}'} · ${e.title}',
          ),
          subtitle: switch (describeCareEvent(e, nameOf)) {
            '' => null,
            final text => Text(text),
          },
        ),
      for (final d in day.doses)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.medication_rounded),
          title: Text(many ? '${d.time} · ${nameOf(d.userId) ?? ''}: ${d.label}' : '${d.time} · ${d.label}'),
          subtitle: d.taken ? Text('Tomado às ${formatTime(d.takenAt!.toLocal())}'.tr) : null,
          // Só no próprio dia: as de amanhã ainda não se podem marcar.
          trailing: !DateUtils.isSameDay(d.date, now)
              ? null
              : WindowCheckTheme(
                  child: Transform.scale(
                    scale: WindowCheckTheme.scale,
                    child: Checkbox(
                      value: d.taken,
                      semanticLabel: 'Já tomou ${d.label} das ${d.time}'.tr,
                      onChanged: (taken) => _dose(d, taken ?? false),
                    ),
                  ),
                ),
        ),
      for (final m in day.meals)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.restaurant_rounded),
          title: Text('${m.slot.label}: ${m.text}'),
        ),
    ];
  }
}
