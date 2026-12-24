import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../households/invite_link.dart';
import '../l10n/strings.dart';
import '../session/session_controller.dart';
import 'design/house.dart';
import 'scanner_support.dart';
import 'theme.dart';

/// Criar uma casa nova ou entrar numa existente com um código de convite.
/// Aparece no primeiro uso e também quando se escolhe "Adicionar casa".
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key, this.canGoBack = false});

  final bool canGoBack;

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final _householdName = TextEditingController();
  final _inviteCode = TextEditingController();
  bool _busy = false;

  /// Criar uma casa ou entrar com um convite: um de cada vez, para quem foi convidado não criar outra por engano.
  bool _joining = false;
  String? _nameError;
  String? _codeError;
  InvitePreview? _invite;

  /// Os modelos para começar a casa (vêm do servidor; sem rede, cria-se vazia).
  List<HouseholdTemplate> _templates = const [];
  String _template = 'Blank';

  @override
  void initState() {
    super.initState();
    // Chegou-se aqui por um link de convite: o código já vem preenchido.
    final invite = context.read<SessionController>().pendingInvite;
    if (invite != null) {
      _joining = true;
      _inviteCode.text = invite;
      _loadInvite(invite);
    }
    _loadTemplates();
  }

  /// O nome da casa do convite, para a pessoa saber que está no sítio certo.
  Future<void> _loadInvite(String code) async {
    try {
      final invite = await context.read<ApiClient>().previewInvite(code);
      if (mounted) setState(() => _invite = invite);
    } catch (_) {
      // Sem rede ou convite que já não serve: ao entrar, o servidor diz porquê.
    }
  }

  void _create() {
    setState(() => _nameError = _householdName.text.trim().isEmpty ? 'Dá um nome à casa.'.tr : null);
    if (_nameError != null) return;
    _run((s) => s.createHousehold(_householdName.text, template: _template == 'Blank' ? null : _template));
  }

  void _join() {
    setState(() => _codeError = _inviteCode.text.trim().isEmpty ? 'Escreve o código do convite.'.tr : null);
    if (_codeError != null) return;
    _run((s) => s.joinHousehold(_inviteCode.text));
  }

  Future<void> _loadTemplates() async {
    try {
      final templates = await context.read<ApiClient>().getHouseholdTemplates();
      if (mounted) setState(() => _templates = templates);
    } catch (_) {
      // Sem modelos, a casa nasce vazia.
    }
  }

  Future<void> _scan() async {
    final code = await scanCode(
      context,
      title: 'Ler o convite'.tr,
      hint: 'Aponta para o QR do convite, no telemóvel de quem já está na casa.'.tr,
      accept: inviteCodeFrom,
    );
    if (code != null) _inviteCode.text = code;
  }

  @override
  void dispose() {
    _householdName.dispose();
    _inviteCode.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function(SessionController session) action) async {
    setState(() => _busy = true);
    try {
      await action(context.read<SessionController>());
      if (mounted && widget.canGoBack) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final session = context.watch<SessionController>();

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.canGoBack ? 'Adicionar casa'.tr : 'Olá, ${session.user?.displayName ?? ''}'.tr),
        actions: [
          if (!widget.canGoBack)
            IconButton(tooltip: 'Sair'.tr, icon: const Icon(Icons.logout_rounded), onPressed: session.signOut),
        ],
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Center(child: HousePicture(width: 130)),
                const SizedBox(height: 16),
                SegmentedButton<bool>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(value: false, label: Text('Criar uma casa'.tr)),
                    ButtonSegment(value: true, label: Text('Tenho um convite'.tr)),
                  ],
                  selected: {_joining},
                  onSelectionChanged: (choice) => setState(() => _joining = choice.single),
                ),
                const SizedBox(height: 16),
                if (!_joining)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            'Ficas a administrar a casa e podes convidar a família. Escolhe um modelo para começar já '
                                    'com listas e tarefas (mudas tudo depois).'
                                .tr,
                            style: theme.textTheme.bodySmall,
                          ),
                          const SizedBox(height: 16),
                          TextField(
                            controller: _householdName,
                            decoration: InputDecoration(
                              labelText: 'Nome da casa'.tr,
                              hintText: 'Ex.: Casa da Amora'.tr,
                              errorText: _nameError,
                            ),
                            textCapitalization: TextCapitalization.sentences,
                            onSubmitted: (_) => _busy ? null : _create(),
                          ),
                          if (_templates.isNotEmpty) ...[
                            const SizedBox(height: 16),
                            Text('Começar com'.tr, style: theme.textTheme.titleSmall),
                            const SizedBox(height: 8),
                            for (final template in _templates)
                              _TemplateTile(
                                template: template,
                                selected: template.key == _template,
                                onTap: () => setState(() => _template = template.key),
                              ),
                          ],
                          const SizedBox(height: 12),
                          FilledButton(onPressed: _busy ? null : _create, child: Text('Criar casa'.tr)),
                        ],
                      ),
                    ),
                  ),
                if (_joining)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_invite case final invite?)
                            Text(
                              'Convite para a casa «${invite.householdName}».'.tr,
                              style: theme.textTheme.titleMedium,
                            )
                          else
                            Text(
                              'Pede o código (ou o QR) a quem já está na casa.'.tr,
                              style: theme.textTheme.bodySmall,
                            ),
                          const SizedBox(height: 16),
                          TextField(
                            controller: _inviteCode,
                            decoration: InputDecoration(
                              labelText: 'Código'.tr,
                              hintText: 'Ex.: K7M2QX9P'.tr,
                              errorText: _codeError,
                              suffixIcon: scannerAvailable
                                  ? IconButton(
                                      tooltip: 'Ler o QR do convite'.tr,
                                      icon: const Icon(Icons.qr_code_scanner_rounded),
                                      onPressed: _busy ? null : _scan,
                                    )
                                  : null,
                            ),
                            textCapitalization: TextCapitalization.characters,
                            onSubmitted: (_) => _busy ? null : _join(),
                          ),
                          const SizedBox(height: 12),
                          FilledButton(onPressed: _busy ? null : _join, child: Text('Entrar na casa'.tr)),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Um modelo para escolher: o nome e, no escolhido, para quem é e o que traz (todos abertos, o botão de criar ficava
/// longe demais).
class _TemplateTile extends StatelessWidget {
  const _TemplateTile({required this.template, required this.selected, required this.onTap});

  final HouseholdTemplate template;
  final bool selected;
  final VoidCallback onTap;

  static IconData _icon(String key) => switch (key) {
    'FamilyWithKids' => Icons.family_restroom_rounded,
    'Couple' => Icons.favorite_border_rounded,
    'SharedHouse' => Icons.groups_rounded,
    'CaringForParents' => Icons.elderly_rounded,
    _ => Icons.add_home_rounded,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final contents = template.contents;
    return Card.outlined(
      margin: const EdgeInsets.only(bottom: 8),
      color: selected ? theme.colorScheme.secondaryContainer : null,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: selected ? theme.colorScheme.primary : theme.colorScheme.outlineVariant),
      ),
      child: ListTile(
        onTap: onTap,
        selected: selected,
        leading: Icon(_icon(template.key)),
        title: Text(template.name),
        subtitle: selected
            ? Text(contents.isEmpty ? template.description : '${template.description}\n$contents')
            : null,
        isThreeLine: selected && contents.isNotEmpty,
        trailing: selected ? const Icon(Icons.check_circle_rounded) : null,
      ),
    );
  }
}
