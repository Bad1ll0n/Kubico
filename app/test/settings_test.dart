import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kubico/src/api/api_client.dart';
import 'package:kubico/src/api/models.dart';
import 'package:kubico/src/l10n/strings.dart';
import 'package:kubico/src/realtime/household_realtime.dart';
import 'package:kubico/src/session/session_controller.dart';
import 'package:kubico/src/session/token_store.dart';
import 'package:kubico/src/storage/key_value_store.dart';
import 'package:kubico/src/ui/app.dart';
import 'package:kubico/src/ui/design/app_theme.dart';
import 'package:kubico/src/ui/settings_screen.dart';
import 'package:provider/provider.dart';

void main() {
  setUp(() async {
    await AppLanguage.restore(MemoryKeyValueStore());
  });

  testWidgets('o tema escolhe-se nas Definições, muda a app logo e fica guardado no aparelho', (tester) async {
    final store = MemoryKeyValueStore();
    await AppThemeChoice.restore(store);
    expect(AppThemeChoice.current.value, AppThemeChoice.system, reason: 'por omissão, segue o aparelho');

    final api = ApiClient(baseUrl: 'http://api', httpClient: MockClient((_) async => http.Response('', 404)));
    final session = SessionController(api: api, store: MemoryTokenStore())..status = SessionStatus.signedOut;
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider.value(value: api),
          ChangeNotifierProvider.value(value: session),
          Provider.value(
            value: HouseholdRealtime(baseUrl: 'http://api', accessToken: () => ''),
          ),
        ],
        child: const KubicoApp(),
      ),
    );
    await tester.pumpAndSettle();
    MaterialApp app() => tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app().themeMode, ThemeMode.system);

    // O cartão do tema, como aparece nas Definições.
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: ThemeCard())));
    await tester.tap(find.text('Escuro'));
    await tester.pumpAndSettle();
    expect(AppThemeChoice.current.value, AppThemeChoice.dark);
    expect(store.values['kubico.theme'], 'dark');

    // Noutro arranque, lê-se o que ficou guardado.
    AppThemeChoice.current.value = AppThemeChoice.system;
    await AppThemeChoice.restore(store);
    expect(AppThemeChoice.current.value, AppThemeChoice.dark);
    await AppThemeChoice.set(AppThemeChoice.system);
  });

  testWidgets('as Definições juntam a aparência, os avisos, a conta e a casa; a criança não vê os dispositivos', (
    tester,
  ) async {
    await AppThemeChoice.restore(MemoryKeyValueStore());
    final api = ApiClient(baseUrl: 'http://api', httpClient: MockClient((_) async => http.Response('', 404)));
    Future<void> show(User user) async {
      final session = SessionController(api: api, store: MemoryTokenStore())..user = user;
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            Provider.value(value: api),
            ChangeNotifierProvider.value(value: session),
          ],
          child: const MaterialApp(home: SettingsScreen(householdId: 'h1')),
        ),
      );
      await tester.pumpAndSettle();
    }

    await show(const User(id: 'u1', email: 'ana@kubico.test', displayName: 'Ana'));
    for (final text in ['Tema', 'Tamanho da letra', 'Idioma']) {
      expect(find.text(text), findsOneWidget, reason: text);
    }
    await tester.scrollUntilVisible(find.text('Ajuda e sugestões'), 200);
    for (final text in [
      'O que recebes, quando, e as horas de silêncio',
      'A minha conta',
      'Dispositivos com sessão iniciada',
      'Membros, convites e permissões',
    ]) {
      expect(find.text(text), findsOneWidget, reason: text);
    }

    await show(const User(id: 'c1', email: null, displayName: 'Tiago', isChildProfile: true));
    await tester.scrollUntilVisible(find.text('Ajuda e sugestões'), 200);
    expect(find.text('Dispositivos com sessão iniciada'), findsNothing);
    expect(find.text('O teu nome e o teu avatar'), findsOneWidget);
  });
}
