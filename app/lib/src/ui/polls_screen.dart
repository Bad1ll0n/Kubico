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
import 'design/components.dart';
import 'poll_card.dart';
import 'theme.dart';

class _PollsData {
  _PollsData(this.details, this.polls);

  final HouseholdDetails details;
  final List<Poll> polls;
}

/// As votações da família: as abertas primeiro e os resultados das últimas. São de todos os membros; quem criou uma e
/// os adultos fecham-na ou apagam-na.
class PollsScreen extends StatefulWidget {
  const PollsScreen({super.key, required this.household});

  final HouseholdSummary household;

  @override
  State<PollsScreen> createState() => _PollsScreenState();
}

class _PollsScreenState extends State<PollsScreen> {
  late final LiveLoader<_PollsData> _loader = LiveLoader(
    realtime: context.read<HouseholdRealtime>(),
    when: (event) => event is PollsChanged || event is MembersChanged,
    fetch: () async {
      final api = context.read<ApiClient>();
      final (details, polls) = await (api.getHousehold(_id), api.getPolls(_id)).wait;
      return _PollsData(details, polls);
    },
  );

  String get _id => widget.household.id;

  @override
  void dispose() {
    _loader.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function(ApiClient api) action) async {
    try {
      await action(context.read<ApiClient>());
    } catch (e) {
      if (mounted) showError(context, e);
    }
    if (mounted) await _loader.load();
  }

  Future<void> _create() async {
    final created = await Navigator.push<bool>(
      context,
      MaterialPageRoute(fullscreenDialog: true, builder: (_) => NewPollScreen(household: widget.household)),
    );
    if (created == true && mounted) await _loader.load();
  }

  Future<void> _delete(Poll poll) async {
    final sure = await confirmAction(
      context,
      'Apagar esta votação?'.tr,
      'Sai para toda a casa, com os votos. Não se pode desfazer.'.tr,
      'Apagar'.tr,
    );
    if (sure) await _run((api) => api.deletePoll(_id, poll.id));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('Votações'.tr)),
    floatingActionButton: FloatingActionButton.extended(
      onPressed: _create,
      icon: const Icon(Icons.add_rounded),
      label: Text('Nova votação'.tr),
    ),
    body: LiveLoaderView(loader: _loader, builder: _content),
  );

  Widget _content(BuildContext context, _PollsData data) {
    final me = context.watch<SessionController>().user?.id;
    final open = [...data.polls.where((p) => p.isOpen)];
    final closed = [...data.polls.where((p) => !p.isOpen)];
    if (data.polls.isEmpty) {
      return StateView(
        icon: Icons.how_to_vote_rounded,
        title: 'Decidam em família'.tr,
        message: 'O que jantamos? Que filme vemos? Faz a pergunta e cada um vota com um toque.'.tr,
      );
    }
    return RefreshIndicator(
      onRefresh: _loader.load,
      child: ListView(
        padding: readablePadding(context, bottom: 96),
        children: [
          for (final p in open) _card(data, p, me),
          if (closed.isNotEmpty) SectionHeader('Fechadas'.tr, icon: Icons.inventory_2_rounded),
          for (final p in closed) _card(data, p, me),
        ],
      ),
    );
  }

  Widget _card(_PollsData data, Poll poll, String? me) {
    final canManage = poll.createdByUserId == me || widget.household.role.canManageContent;
    return Card(
      key: ValueKey(poll.id),
      margin: const EdgeInsets.only(bottom: KubicoSpace.s12),
      child: Padding(
        padding: const EdgeInsets.all(KubicoSpace.s16),
        child: PollView(
          poll: poll,
          householdId: _id,
          details: data.details,
          me: me,
          onChanged: _loader.load,
          menu: !canManage
              ? null
              : PopupMenuButton<bool>(
                  tooltip: 'Mais opções'.tr,
                  icon: const Icon(Icons.more_horiz_rounded),
                  onSelected: (close) => close ? _run((api) => api.closePoll(_id, poll.id)) : _delete(poll),
                  itemBuilder: (_) => [
                    if (poll.isOpen) PopupMenuItem(value: true, child: Text('Fechar e dizer o resultado'.tr)),
                    PopupMenuItem(value: false, child: Text('Apagar'.tr)),
                  ],
                ),
        ),
      ),
    );
  }
}

/// Os prazos que se oferecem.
enum _Deadline { none, hour, tonight, tomorrow, threeDays }

/// Uma votação nova: a pergunta, as respostas e até quando. Devolve true se ficou criada.
class NewPollScreen extends StatefulWidget {
  const NewPollScreen({super.key, required this.household});

  final HouseholdSummary household;

  @override
  State<NewPollScreen> createState() => _NewPollScreenState();
}

class _NewPollScreenState extends State<NewPollScreen> {
  static const _maxOptions = 10;

  /// Repetir depois de uma falha de rede não cria outra votação.
  final _id = newItemId();
  final _question = TextEditingController();
  final _options = [TextEditingController(), TextEditingController()];
  var _multiple = false;
  var _deadline = _Deadline.none;
  var _saving = false;
  String? _questionError;
  String? _optionsError;

  @override
  void dispose() {
    _question.dispose();
    for (final o in _options) {
      o.dispose();
    }
    super.dispose();
  }

  DateTime? _closesAt(DateTime now) => switch (_deadline) {
    _Deadline.none => null,
    _Deadline.hour => now.add(const Duration(hours: 1)),
    _Deadline.tonight => DateTime(now.year, now.month, now.day, 20),
    _Deadline.tomorrow => DateTime(now.year, now.month, now.day + 1, 20),
    _Deadline.threeDays => DateTime(now.year, now.month, now.day + 3, now.hour, now.minute),
  };

  void _yesOrNo() => setState(() {
    _options[0].text = 'Sim'.tr;
    _options[1].text = 'Não'.tr;
  });

  void _removeOption(int i) {
    final removed = _options[i];
    setState(() => _options.removeAt(i));
    // O campo ainda está no ecrã até ao próximo desenho.
    WidgetsBinding.instance.addPostFrameCallback((_) => removed.dispose());
  }

  Future<void> _save() async {
    final question = _question.text.trim();
    final options = [
      for (final o in _options)
        if (o.text.trim().isNotEmpty) o.text.trim(),
    ];
    final different = {for (final o in options) o.toLowerCase()}.length == options.length;
    setState(() {
      _questionError = question.isEmpty ? 'Escreve a pergunta.'.tr : null;
      _optionsError = options.length < 2
          ? 'Escreve pelo menos duas respostas.'.tr
          : different
          ? null
          : 'Há duas respostas iguais.'.tr;
    });
    if (_questionError != null || _optionsError != null) return;
    setState(() => _saving = true);
    try {
      await context.read<ApiClient>().createPoll(
        widget.household.id,
        id: _id,
        question: question,
        options: options,
        multipleChoice: _multiple,
        closesAt: _closesAt(clock.now()),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final now = clock.now();
    return Scaffold(
      appBar: AppBar(title: Text('Nova votação'.tr)),
      body: ListView(
        padding: readablePadding(context, bottom: 24),
        children: [
          TextField(
            controller: _question,
            autofocus: true,
            maxLength: 200,
            minLines: 1,
            maxLines: 3,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(labelText: 'Pergunta'.tr, errorText: _questionError, counterText: ''),
          ),
          const SizedBox(height: KubicoSpace.s8),
          Wrap(
            spacing: KubicoSpace.s8,
            runSpacing: KubicoSpace.s8,
            children: [
              for (final idea in ['O que jantamos?'.tr, 'Que filme vemos?'.tr, 'Onde vamos no fim de semana?'.tr])
                ActionChip(label: Text(idea), onPressed: () => setState(() => _question.text = idea)),
            ],
          ),
          const SizedBox(height: KubicoSpace.s16),
          Text('Respostas'.tr, style: theme.textTheme.titleMedium),
          const SizedBox(height: KubicoSpace.s8),
          for (final (i, option) in _options.indexed)
            Padding(
              key: ObjectKey(option),
              padding: const EdgeInsets.only(bottom: KubicoSpace.s8),
              child: TextField(
                controller: option,
                maxLength: 80,
                textCapitalization: TextCapitalization.sentences,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: 'Resposta ${i + 1}'.tr,
                  counterText: '',
                  suffixIcon: _options.length <= 2
                      ? null
                      : IconButton(
                          tooltip: 'Tirar a resposta ${i + 1}'.tr,
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () => _removeOption(i),
                        ),
                ),
              ),
            ),
          if (_optionsError case final error?)
            Padding(
              padding: const EdgeInsets.only(bottom: KubicoSpace.s8),
              child: Text(error, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.error)),
            ),
          Wrap(
            spacing: KubicoSpace.s8,
            children: [
              if (_options.length < _maxOptions)
                TextButton.icon(
                  onPressed: () => setState(() => _options.add(TextEditingController())),
                  icon: const Icon(Icons.add_rounded),
                  label: Text('Juntar resposta'.tr),
                ),
              if (_options.length == 2)
                TextButton.icon(
                  onPressed: _yesOrNo,
                  icon: const Icon(Icons.thumbs_up_down_rounded),
                  label: Text('Sim ou não'.tr),
                ),
            ],
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _multiple,
            onChanged: (v) => setState(() => _multiple = v),
            title: Text('Cada um pode escolher várias'.tr),
          ),
          const SizedBox(height: KubicoSpace.s8),
          Text('Até quando?'.tr, style: theme.textTheme.titleMedium),
          const SizedBox(height: KubicoSpace.s8),
          Wrap(
            spacing: KubicoSpace.s8,
            runSpacing: KubicoSpace.s8,
            children: [
              for (final d in _Deadline.values)
                if (d != _Deadline.tonight || now.hour < 19)
                  ChoiceChip(
                    label: Text(switch (d) {
                      _Deadline.none => 'Sem prazo'.tr,
                      _Deadline.hour => 'Daqui a 1 hora'.tr,
                      _Deadline.tonight => 'Hoje às 20h'.tr,
                      _Deadline.tomorrow => 'Amanhã às 20h'.tr,
                      _Deadline.threeDays => 'Daqui a 3 dias'.tr,
                    }),
                    selected: _deadline == d,
                    showCheckmark: false,
                    onSelected: (_) => setState(() => _deadline = d),
                  ),
            ],
          ),
          const SizedBox(height: KubicoSpace.s8),
          Text(
            _deadline == _Deadline.none
                ? 'Fica aberta até tu ou um adulto a fecharem.'.tr
                : 'Fecha sozinha e a casa toda recebe o resultado.'.tr,
            style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: KubicoSpace.s16),
          FilledButton(onPressed: _saving ? null : _save, child: Text('Perguntar à família'.tr)),
        ],
      ),
    );
  }
}
