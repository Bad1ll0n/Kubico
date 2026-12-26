import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../l10n/strings.dart';
import '../realtime/household_realtime.dart';
import '../realtime/live_loader.dart';
import '../shopping/shopping_repository.dart' show newItemId;
import 'design/components.dart';
import 'theme.dart';

/// "Quem trata do quê": cada assunto da casa com uma pessoa que pensa nele por inteiro e recebe os avisos. Todos veem;
/// os adultos mudam.
class ResponsibilitiesScreen extends StatefulWidget {
  const ResponsibilitiesScreen({super.key, required this.household});

  final HouseholdSummary household;

  @override
  State<ResponsibilitiesScreen> createState() => _ResponsibilitiesScreenState();
}

class _ResponsibilitiesScreenState extends State<ResponsibilitiesScreen> {
  late final LiveLoader<(HouseholdDetails, Responsibilities)> _loader = LiveLoader(
    realtime: context.read<HouseholdRealtime>(),
    when: (event) => event is PlanningChanged || event is MembersChanged,
    fetch: () {
      final api = context.read<ApiClient>();
      return (api.getHousehold(widget.household.id), api.getResponsibilities(widget.household.id)).wait;
    },
  );

  @override
  void dispose() {
    _loader.dispose();
    super.dispose();
  }

  bool get _canChange => widget.household.role.canManageContent;

  Future<void> _add() async {
    final details = _loader.data?.$1;
    if (details == null) return;
    if (await addTopic(context, widget.household.id, details) && mounted) await _loader.load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('Quem trata do quê'.tr)),
    floatingActionButton: _canChange
        ? FloatingActionButton.extended(
            onPressed: _add,
            icon: const Icon(Icons.add_rounded),
            label: Text('Juntar assunto'.tr),
          )
        : null,
    body: LiveLoaderView(
      loader: _loader,
      builder: (context, data) {
        final (details, all) = data;
        return RefreshIndicator(
          onRefresh: _loader.load,
          child: ListView(
            padding: readablePadding(context, bottom: 96),
            children: [
              Text(
                'Cada assunto é de uma pessoa: é ela que pensa nele, faz ou pede ajuda, e é ela que recebe os avisos. '
                        'Se estiver fora, os avisos voltam a ir para todos.'
                    .tr,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              if (all.topics.any((t) => t.userId != null) && all.people.length > 1) _Balance(details, all.people),
              const SizedBox(height: KubicoSpace.s8),
              TopicList(
                householdId: widget.household.id,
                details: details,
                topics: all.topics,
                canChange: _canChange,
                onChanged: _loader.load,
              ),
            ],
          ),
        );
      },
    ),
  );
}

/// Quanto leva cada um: para conversarem, não para dar notas.
class _Balance extends StatelessWidget {
  const _Balance(this.details, this.people);

  final HouseholdDetails details;
  final List<FamilyLoad> people;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final total = people.fold(0, (sum, p) => sum + p.topics);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader('Como está dividido'.tr, icon: Icons.balance_rounded),
        for (final p in people)
          if (details.member(p.userId) case final m?)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: KubicoSpace.s8),
              child: Row(
                children: [
                  ExcludeSemantics(
                    child: MemberAvatar(name: m.displayName, color: m.color, emoji: m.avatar, photo: m.photo, size: 36),
                  ),
                  const SizedBox(width: KubicoSpace.s12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(m.displayName, style: theme.textTheme.titleMedium),
                        Text(
                          [
                            p.topics == 1 ? '1 assunto'.tr : '${p.topics} assuntos'.tr,
                            if (p.choresDone case final n?)
                              n == 1 ? '1 tarefa feita em 30 dias'.tr : '$n tarefas feitas em 30 dias'.tr,
                          ].join(' · '),
                          style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                        ),
                        const SizedBox(height: KubicoSpace.s4),
                        ExcludeSemantics(
                          child: LinearProgressIndicator(
                            value: total == 0 ? 0 : p.topics / total,
                            minHeight: 6,
                            borderRadius: BorderRadius.circular(3),
                            color: context.memberTones(m.color).fill,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        Text(
          'Os assuntos não pesam todos o mesmo: isto serve para conversarem.'.tr,
          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }
}

/// Os assuntos, com quem trata de cada um. Tocar escolhe a pessoa. Os que a casa ainda não tem (sem animais, sem
/// carro) e que não são de ninguém ficam recolhidos.
class TopicList extends StatelessWidget {
  const TopicList({
    required this.householdId,
    required this.details,
    required this.topics,
    required this.canChange,
    required this.onChanged,
    super.key,
  });

  final String householdId;
  final HouseholdDetails details;
  final List<Responsibility> topics;
  final bool canChange;
  final Future<void> Function() onChanged;

  @override
  Widget build(BuildContext context) {
    final hidden = [...topics.where((t) => !t.isRelevant && t.userId == null)];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final t in topics)
          if (!hidden.contains(t)) _tile(context, t),
        if (hidden.isNotEmpty)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text('Mais assuntos'.tr),
            children: [for (final t in hidden) _tile(context, t)],
          ),
      ],
    );
  }

  Widget _tile(BuildContext context, Responsibility topic) {
    final owner = details.member(topic.userId);
    return ListTile(
      key: ValueKey(topic.id ?? topic.topic),
      contentPadding: EdgeInsets.zero,
      leading: Icon(topicIcon(topic.topic)),
      title: Text(topic.name),
      subtitle: Text(
        [
          if (owner != null)
            'Trata ${owner.displayName}'.tr
          // Quem pode escolher já vê "Escolher" ao lado: aqui basta dizer o que o assunto inclui.
          else if (!canChange || topic.topic.about.isEmpty)
            'Ainda não é de ninguém'.tr
          else
            topic.topic.about,
          if (owner != null && topic.ownerGetsAlerts == false) 'os avisos vão também para outros adultos'.tr,
        ].join(' · '),
      ),
      trailing: owner == null
          ? (canChange ? Text('Escolher'.tr, style: TextStyle(color: Theme.of(context).colorScheme.primary)) : null)
          : ExcludeSemantics(
              child: MemberAvatar(name: owner.displayName, color: owner.color, emoji: owner.avatar, photo: owner.photo),
            ),
      onTap: canChange ? () => _choose(context, topic) : null,
    );
  }

  Future<void> _choose(BuildContext context, Responsibility topic) async {
    final api = context.read<ApiClient>();
    final people = [...details.members.where((m) => topic.topic.anyone || m.role.canManageContent)];
    final choice = await showModalBottomSheet<_Choice>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: KubicoSpace.s16),
              child: Text('Quem trata de «${topic.name}»?'.tr, style: Theme.of(context).textTheme.titleLarge),
            ),
            for (final m in people)
              ListTile(
                leading: ExcludeSemantics(
                  child: MemberAvatar(name: m.displayName, color: m.color, emoji: m.avatar, photo: m.photo),
                ),
                title: Text(m.displayName),
                selected: m.userId == topic.userId,
                trailing: m.userId == topic.userId ? const Icon(Icons.check_rounded) : null,
                onTap: () => Navigator.pop(context, (userId: m.userId, delete: false)),
              ),
            ListTile(
              leading: const Icon(Icons.groups_rounded),
              title: Text('Ninguém em especial'.tr),
              selected: topic.userId == null,
              trailing: topic.userId == null ? const Icon(Icons.check_rounded) : null,
              onTap: () => Navigator.pop(context, (userId: null, delete: false)),
            ),
            if (topic.id != null)
              ListTile(
                leading: Icon(Icons.delete_outline_rounded, color: Theme.of(context).colorScheme.error),
                title: Text('Apagar este assunto'.tr),
                onTap: () => Navigator.pop(context, (userId: null, delete: true)),
              ),
          ],
        ),
      ),
    );
    if (choice == null || !context.mounted) return;
    try {
      if (choice.delete) {
        final sure = await confirmAction(
          context,
          'Apagar «${topic.name}»?'.tr,
          'O assunto deixa de aparecer na lista da casa.'.tr,
          'Apagar'.tr,
        );
        if (!sure) return;
        await api.deleteTopic(householdId, topic.id!);
      } else if (choice.userId != topic.userId) {
        await api.assignTopic(householdId, topic, choice.userId);
      }
    } catch (e) {
      if (context.mounted) showError(context, e);
    }
    await onChanged();
  }
}

typedef _Choice = ({String? userId, bool delete});

IconData topicIcon(ResponsibilityTopic topic) => switch (topic) {
  ResponsibilityTopic.school => Icons.school_rounded,
  ResponsibilityTopic.health => Icons.medical_information_rounded,
  ResponsibilityTopic.bills => Icons.receipt_long_rounded,
  ResponsibilityTopic.food => Icons.restaurant_rounded,
  ResponsibilityTopic.home => Icons.home_repair_service_rounded,
  ResponsibilityTopic.car => Icons.directions_car_rounded,
  ResponsibilityTopic.pets => Icons.pets_rounded,
  ResponsibilityTopic.other => Icons.label_rounded,
};

/// Junta um assunto da família ("Roupa", "Prendas"). Devolve true se ficou criado.
Future<bool> addTopic(BuildContext context, String householdId, HouseholdDetails details) async {
  final api = context.read<ApiClient>();
  final chosen = await showDialog<({String title, String? userId})>(
    context: context,
    builder: (_) => _NewTopicDialog(details: details),
  );
  if (chosen == null) return false;
  try {
    await api.createTopic(householdId, id: newItemId(), title: chosen.title, userId: chosen.userId);
    return true;
  } catch (e) {
    if (context.mounted) showError(context, e);
    return false;
  }
}

class _NewTopicDialog extends StatefulWidget {
  const _NewTopicDialog({required this.details});

  final HouseholdDetails details;

  @override
  State<_NewTopicDialog> createState() => _NewTopicDialogState();
}

class _NewTopicDialogState extends State<_NewTopicDialog> {
  final _title = TextEditingController();
  String? _userId;

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  void _save() {
    final title = _title.text.trim();
    if (title.isNotEmpty) Navigator.pop(context, (title: title, userId: _userId));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text('Juntar assunto'.tr),
    content: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: _title,
          autofocus: true,
          maxLength: 60,
          buildCounter: quietCounter,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(labelText: 'Que assunto é?'.tr),
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _save(),
        ),
        const SizedBox(height: KubicoSpace.s8),
        Wrap(
          spacing: KubicoSpace.s8,
          children: [
            for (final idea in ['Roupa'.tr, 'Prendas e aniversários'.tr, 'Atividades das crianças'.tr, 'Férias'.tr])
              ActionChip(label: Text(idea), onPressed: () => setState(() => _title.text = idea)),
          ],
        ),
        const SizedBox(height: KubicoSpace.s16),
        DropdownButtonFormField<String?>(
          isExpanded: true,
          initialValue: _userId,
          decoration: InputDecoration(labelText: 'Quem trata?'.tr),
          items: [
            DropdownMenuItem(child: Text('Ninguém em especial'.tr)),
            for (final m in widget.details.members)
              DropdownMenuItem(
                value: m.userId,
                child: Text(m.displayName, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: (id) => setState(() => _userId = id),
        ),
      ],
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: Text('Cancelar'.tr)),
      FilledButton(onPressed: _title.text.trim().isEmpty ? null : _save, child: Text('Juntar'.tr)),
    ],
  );
}
