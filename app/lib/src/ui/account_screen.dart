import 'package:file_saver/file_saver.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../l10n/strings.dart';
import '../session/session_controller.dart';
import 'change_password.dart';
import 'design/components.dart';
import 'design/reading_mode.dart';
import 'rename_dialog.dart';
import 'theme.dart';
import 'two_factor_section.dart';

/// Guarda o ficheiro com os dados: na web descarrega-o; nos telemóveis e computadores pergunta onde guardar.
/// Devolve null se a pessoa desistir.
Future<String?> saveExportFile(String name, Uint8List bytes) {
  final base = name.endsWith('.json') ? name.substring(0, name.length - 5) : name;
  return kIsWeb
      ? FileSaver.instance.saveFile(name: base, bytes: bytes, fileExtension: 'json', mimeType: MimeType.json)
      : FileSaver.instance.saveAs(name: base, bytes: bytes, fileExtension: 'json', mimeType: MimeType.json);
}

/// A minha conta: descarregar tudo o que o Kubico guarda sobre mim, e apagar a conta.
class AccountScreen extends StatefulWidget {
  const AccountScreen({super.key, this.saveFile = saveExportFile, this.onDeleted});

  final Future<String?> Function(String name, Uint8List bytes) saveFile;

  /// Arruma o que a app tem guardado (listas sem rede, tempo real, avisos) quando a conta é apagada.
  final Future<void> Function()? onDeleted;

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  var _busy = false;

  Future<void> _export() async {
    setState(() => _busy = true);
    try {
      final (name, bytes) = await context.read<ApiClient>().exportAccount();
      final saved = await widget.saveFile(name, bytes);
      if (saved != null && mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(kIsWeb ? 'Os teus dados foram descarregados.'.tr : 'Os teus dados foram guardados.'.tr),
            ),
          );
      }
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete() async {
    final api = context.read<ApiClient>();
    List<AccountDeletionHousehold> plan;
    try {
      plan = await api.getAccountDeletion();
    } catch (e) {
      if (mounted) showError(context, e);
      return;
    }
    if (!mounted) return;
    final password = await showDialog<String>(
      context: context,
      builder: (_) => _DeleteAccountDialog(plan: plan),
    );
    if (password == null || !mounted) return;

    final session = context.read<SessionController>();
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      await api.deleteAccount(password);
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        showError(context, e);
      }
      return;
    }

    await widget.onDeleted?.call();
    navigator.popUntil((route) => route.isFirst);
    await session.forgetDeletedAccount();
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('A tua conta foi apagada.'.tr)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final user = context.watch<SessionController>().user;
    final child = user?.isChildProfile ?? false;
    return Scaffold(
      appBar: AppBar(title: Text('A minha conta'.tr)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
        children: [
          Card(
            child: ListTile(
              leading: const Icon(Icons.person_outline_rounded),
              title: Text(user?.displayName ?? ''),
              subtitle: Text(user?.email ?? 'Perfil de criança (entra com o código da família e o PIN)'.tr),
              // O nome de um perfil de criança muda-o um adulto, nos membros da casa.
              trailing: child
                  ? null
                  : IconButton(
                      tooltip: 'Mudar o nome'.tr,
                      icon: const Icon(Icons.edit_rounded),
                      onPressed: () async {
                        final session = context.read<SessionController>();
                        final name = await askName(context, title: 'Mudar o nome'.tr, current: user?.displayName ?? '');
                        if (name == null || !context.mounted) return;
                        try {
                          await session.changeName(name);
                        } catch (e) {
                          if (context.mounted) showError(context, e);
                        }
                      },
                    ),
            ),
          ),
          const SizedBox(height: 12),
          const AvatarCard(),
          const SizedBox(height: 12),
          const LanguageCard(),
          const SizedBox(height: 12),
          const ReadingModeCard(),
          if (!child) ...[
            const SizedBox(height: 12),
            const ChangePasswordCard(),
            const SizedBox(height: 12),
            const TwoFactorSection(),
          ],
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Os teus dados'.tr, style: theme.textTheme.titleMedium),
                  const SizedBox(height: 4),
                  Text(
                    'Um ficheiro com tudo o que o Kubico guarda sobre ti: a conta, as casas, as sessões, os avisos e o '
                            'que fizeste em cada casa (tarefas, compras, eventos, pedidos de recompensa, mesada).'
                        .tr,
                  ),
                  const SizedBox(height: 12),
                  FilledButton.tonalIcon(
                    onPressed: _busy ? null : _export,
                    icon: const Icon(Icons.download_rounded),
                    label: Text('Descarregar os meus dados'.tr),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Apagar a conta'.tr, style: theme.textTheme.titleMedium),
                  const SizedBox(height: 4),
                  if (child)
                    Text('O teu perfil é gerido pelos adultos da casa: pede-lhes para o apagar.'.tr)
                  else ...[
                    Text('Sais de todas as casas e a tua conta deixa de existir. Não se pode desfazer.'.tr),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _delete,
                      style: OutlinedButton.styleFrom(foregroundColor: theme.colorScheme.error),
                      icon: const Icon(Icons.delete_forever_rounded),
                      label: Text('Apagar a minha conta'.tr),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Explica o que acontece (a cada casa) e pede a palavra-passe outra vez.
class _DeleteAccountDialog extends StatefulWidget {
  const _DeleteAccountDialog({required this.plan});

  final List<AccountDeletionHousehold> plan;

  @override
  State<_DeleteAccountDialog> createState() => _DeleteAccountDialogState();
}

class _DeleteAccountDialogState extends State<_DeleteAccountDialog> {
  final _password = TextEditingController();

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final error = Theme.of(context).colorScheme.error;
    final blocked = widget.plan.where((h) => h.outcome == AccountDeletionOutcome.blocked).toList();
    return AlertDialog(
      title: Text('Apagar a tua conta?'.tr),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '• Sais de todas as casas. As casas onde mais ninguém tem conta são apagadas, com tudo o que têm '
                        '(incluindo os perfis de criança).\n'
                        '• Onde és a única pessoa a administrar, a administração passa para o adulto que lá está há mais tempo.\n'
                        '• O que fizeste nas casas (tarefas feitas, artigos, eventos) fica para os outros, sem o teu nome. '
                        'Os teus documentos na Casa e os eventos em que só tu participavas são apagados.\n'
                        '• Não se pode desfazer. Se quiseres, descarrega antes os teus dados.'
                    .tr,
              ),
              const SizedBox(height: 4),
              Text('• ${'Os teus pagamentos pessoais também são apagados.'.tr}'),
              if (widget.plan.isNotEmpty) ...[
                const SizedBox(height: 12),
                for (final h in widget.plan)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(switch (h.outcome) {
                      AccountDeletionOutcome.deleted => '«${h.householdName}» é apagada.'.tr,
                      AccountDeletionOutcome.adminPassesTo =>
                        '«${h.householdName}»: a administração passa para ${h.successorName}.'.tr,
                      AccountDeletionOutcome.blocked =>
                        '«${h.householdName}»: és o único administrador e não há outro adulto. Antes de apagares a conta, passa a administração a um adulto (ou muda o papel de alguém para Adulto).'
                            .tr,
                      AccountDeletionOutcome.leaves => '«${h.householdName}»: sais da casa.'.tr,
                    }, style: h.outcome == AccountDeletionOutcome.blocked ? TextStyle(color: error) : null),
                  ),
                for (final h in widget.plan)
                  // Numa casa que se apaga não fica ninguém com quem acertar.
                  if (h.balanceCents != 0 && h.outcome != AccountDeletionOutcome.deleted)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        h.balanceCents > 0
                            ? 'Nas despesas de «${h.householdName}» ainda tens ${formatEuros(h.balanceCents)} a receber.'
                                  .tr
                            : 'Nas despesas de «${h.householdName}» ainda deves ${formatEuros(-h.balanceCents)}.'.tr,
                        style: TextStyle(color: context.kubico.warning),
                      ),
                    ),
              ],
              const SizedBox(height: 16),
              TextField(
                controller: _password,
                autofocus: true,
                obscureText: true,
                decoration: InputDecoration(labelText: 'Palavra-passe'.tr, helperText: 'Para confirmar que és tu.'.tr),
                enabled: blocked.isEmpty,
                onChanged: (_) => setState(() {}),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text('Cancelar'.tr)),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: error),
          onPressed: _password.text.isEmpty || blocked.isNotEmpty ? null : () => Navigator.pop(context, _password.text),
          child: Text('Apagar a conta'.tr),
        ),
      ],
    );
  }
}

/// A língua da app e dos avisos. Ao mudar, a app desenha-se outra vez já na língua nova.
/// O tamanho da letra neste aparelho (normal ou conforto).
class ReadingModeCard extends StatelessWidget {
  const ReadingModeCard({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Tamanho da letra'.tr, style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              'Conforto: letra maior e botões maiores, neste aparelho (bom para avós e crianças).'.tr,
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 12),
            ValueListenableBuilder<ReadingMode>(
              valueListenable: ReadingMode.current,
              builder: (context, mode, _) => SegmentedButton<ReadingMode>(
                segments: [for (final m in ReadingMode.values) ButtonSegment(value: m, label: Text(m.label))],
                selected: {mode},
                onSelectionChanged: (selected) => ReadingMode.set(selected.single),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class LanguageCard extends StatelessWidget {
  const LanguageCard({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Idioma'.tr, style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text('O idioma da app e dos avisos que recebes.'.tr, style: theme.textTheme.bodyMedium),
            const SizedBox(height: 12),
            SegmentedButton<String>(
              segments: [
                for (final code in AppLanguage.all) ButtonSegment(value: code, label: Text(AppLanguage.names[code]!)),
              ],
              selected: {AppLanguage.code},
              onSelectionChanged: (selected) => context.read<SessionController>().setLanguage(selected.single),
            ),
          ],
        ),
      ),
    );
  }
}

/// O avatar com um emoji (F4-03): as crianças adoram escolher o seu; o círculo continua com a cor da pessoa.
class AvatarCard extends StatelessWidget {
  const AvatarCard({super.key});

  static const choices = [
    '🦊',
    '🐶',
    '🐱',
    '🐼',
    '🐨',
    '🦁',
    '🐯',
    '🐸',
    '🐵',
    '🦄',
    '🐙',
    '🐢',
    '🌻',
    '🌈',
    '⭐',
    '🚀',
    '⚽',
    '🎸',
    '🎨',
    '📚',
    '🍕',
    '🍓',
    '👑',
    '🦖',
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final user = context.watch<SessionController>().user;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('O meu avatar'.tr, style: theme.textTheme.titleMedium),
            // A fotografia é só para quem tem conta: os perfis das crianças ficam com o emoji.
            if (user != null && !user.isChildProfile) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  MemberAvatar(name: user.displayName, color: '', photo: user.photo, size: 56),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton.icon(
                          onPressed: () => _pickPhoto(context),
                          icon: const Icon(Icons.add_a_photo_rounded),
                          label: Text(user.photo == null ? 'Pôr uma fotografia'.tr : 'Mudar a fotografia'.tr),
                        ),
                        if (user.photo != null)
                          TextButton(onPressed: () => _removePhoto(context), child: Text('Tirar a fotografia'.tr)),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
            ],
            const SizedBox(height: 4),
            Text('Escolhe um emoji para aparecer no lugar da inicial.'.tr, style: theme.textTheme.bodySmall),
            const SizedBox(height: 12),
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: [
                for (final emoji in choices)
                  IconButton(
                    tooltip: 'Usar $emoji'.tr,
                    onPressed: () => _set(context, emoji),
                    icon: Text(emoji, style: const TextStyle(fontSize: 28)),
                  ),
                TextButton(onPressed: () => _set(context, null), child: Text('Usar a inicial'.tr)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickPhoto(BuildContext context) async {
    final api = context.read<ApiClient>();
    final session = context.read<SessionController>();
    final picker = ImagePicker();
    final source = picker.supportsImageSource(ImageSource.camera)
        ? await showModalBottomSheet<ImageSource>(
            context: context,
            showDragHandle: true,
            builder: (context) => SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ListTile(
                    leading: const Icon(Icons.photo_camera_rounded),
                    title: Text('Tirar foto'.tr),
                    onTap: () => Navigator.pop(context, ImageSource.camera),
                  ),
                  ListTile(
                    leading: const Icon(Icons.photo_library_rounded),
                    title: Text('Escolher uma foto'.tr),
                    onTap: () => Navigator.pop(context, ImageSource.gallery),
                  ),
                ],
              ),
            ),
          )
        : ImageSource.gallery;
    if (source == null) return;
    // Pequena: um avatar não precisa de mais e chega depressa a toda a casa.
    final photo = await picker.pickImage(source: source, maxWidth: 512, maxHeight: 512, imageQuality: 85);
    if (photo == null) return;
    try {
      await api.uploadProfilePhoto(await photo.readAsBytes(), photo.name);
      await session.refresh();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Fotografia guardada.'.tr)));
      }
    } catch (e) {
      if (context.mounted) showError(context, e);
    }
  }

  Future<void> _removePhoto(BuildContext context) async {
    final api = context.read<ApiClient>();
    final session = context.read<SessionController>();
    try {
      await api.deleteProfilePhoto();
      await session.refresh();
    } catch (e) {
      if (context.mounted) showError(context, e);
    }
  }

  Future<void> _set(BuildContext context, String? emoji) async {
    final api = context.read<ApiClient>();
    final session = context.read<SessionController>();
    try {
      await api.setAvatar(emoji);
      await session.refresh();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Avatar guardado.'.tr)));
      }
    } catch (e) {
      if (context.mounted) showError(context, e);
    }
  }
}
