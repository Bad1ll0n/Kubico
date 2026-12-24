import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/strings.dart';
import '../session/session_controller.dart';
import 'account_screen.dart';
import 'design/app_theme.dart';
import 'design/components.dart';
import 'devices_screen.dart';
import 'help_screen.dart';
import 'household_screen.dart';
import 'notifications_screen.dart';

/// As definições num só sítio: aparência (tema, letra, idioma), avisos, conta e segurança, a casa e a ajuda.
/// Abre-se no "O meu menu" (o avatar).
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, required this.householdId, this.onAccountDeleted});

  final String householdId;

  /// Arruma o que a app tem guardado quando a conta é apagada (passa para a `AccountScreen`).
  final Future<void> Function()? onAccountDeleted;

  void _push(BuildContext context, Widget screen) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen));

  @override
  Widget build(BuildContext context) {
    final child = context.watch<SessionController>().user?.isChildProfile ?? false;
    Widget link(IconData icon, String title, String subtitle, Widget screen) => ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () => _push(context, screen),
    );

    return Scaffold(
      appBar: AppBar(title: Text('Definições'.tr)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
        children: [
          SectionHeader('Aparência'.tr),
          const ThemeCard(),
          const SizedBox(height: 12),
          const ReadingModeCard(),
          const SizedBox(height: 12),
          const LanguageCard(),
          const SizedBox(height: 12),
          SectionHeader('Avisos'.tr),
          Card(
            child: link(
              Icons.notifications_rounded,
              'Avisos'.tr,
              'O que recebes, quando, e as horas de silêncio'.tr,
              const NotificationPreferencesScreen(),
            ),
          ),
          const SizedBox(height: 12),
          SectionHeader('Conta e segurança'.tr),
          Card(
            child: Column(
              children: [
                link(
                  Icons.person_rounded,
                  'A minha conta'.tr,
                  child
                      ? 'O teu nome e o teu avatar'.tr
                      : 'Nome, avatar, palavra-passe, verificação em dois passos e os teus dados'.tr,
                  AccountScreen(onDeleted: onAccountDeleted),
                ),
                if (!child)
                  link(
                    Icons.devices_rounded,
                    'Dispositivos com sessão iniciada'.tr,
                    'Onde tens a sessão aberta, e terminá-la'.tr,
                    const DevicesScreen(),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          SectionHeader('A casa'.tr),
          Card(
            child: Column(
              children: [
                link(
                  Icons.groups_rounded,
                  'Membros, convites e permissões'.tr,
                  'Quem está na casa e o que cada um pode fazer'.tr,
                  HouseholdScreen(householdId: householdId),
                ),
                link(
                  Icons.help_rounded,
                  'Ajuda e sugestões'.tr,
                  'Perguntas frequentes e ideias para o Kubico'.tr,
                  HelpScreen(householdId: householdId),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// O tema neste aparelho: automático (o do sistema), claro ou escuro.
class ThemeCard extends StatelessWidget {
  const ThemeCard({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Tema'.tr, style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text('Automático: claro de dia e escuro à noite, como o aparelho.'.tr, style: theme.textTheme.bodyMedium),
            const SizedBox(height: 12),
            ValueListenableBuilder<AppThemeChoice>(
              valueListenable: AppThemeChoice.current,
              builder: (context, choice, _) => SegmentedButton<AppThemeChoice>(
                // Sem o visto, "Automático" cabe numa linha no telemóvel (a escolha fica preenchida).
                showSelectedIcon: false,
                segments: [for (final c in AppThemeChoice.values) ButtonSegment(value: c, label: Text(c.label))],
                selected: {choice},
                onSelectionChanged: (selected) => AppThemeChoice.set(selected.single),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
