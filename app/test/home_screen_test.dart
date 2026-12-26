import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kubico/src/api/api_client.dart';
import 'package:kubico/src/api/models.dart';
import 'package:kubico/src/notifications/notification_center.dart';
import 'package:kubico/src/notifications/open_notification.dart';
import 'package:kubico/src/notifications/push_registration.dart';
import 'package:kubico/src/realtime/household_realtime.dart';
import 'package:kubico/src/session/session_controller.dart';
import 'package:kubico/src/session/token_store.dart';
import 'package:kubico/src/shopping/shopping_repository.dart';
import 'package:kubico/src/storage/key_value_store.dart';
import 'package:kubico/src/ui/calendar_view.dart';
import 'package:kubico/src/ui/chores_view.dart';
import 'package:kubico/src/ui/design/house.dart';
import 'package:kubico/src/ui/expenses_view.dart';
import 'package:kubico/src/ui/home_screen.dart';
import 'package:kubico/src/ui/payments_view.dart';
import 'package:kubico/src/ui/rewards_view.dart';
import 'package:provider/provider.dart';

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

/// Uma casa com uma pessoa (adulta ou criança); o resto das áreas responde 404 (os ecrãs mostram o erro).
Future<HouseholdRealtime> _pumpHome(
  WidgetTester tester, {
  required bool child,
  Size size = const Size(390, 800),
  double textScale = 1,
  List<Map<String, Object?>>? lists,
}) async {
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final server = MockClient((request) async {
    if (request.url.path == '/api/me') {
      return _json({
        'user': {
          'id': 'u1',
          'email': child ? null : 'mae@kubico.test',
          'displayName': child ? 'Rita' : 'Mãe',
          'isChildProfile': child,
        },
        'households': [
          {'id': 'h1', 'name': 'Casa da Avó Lurdes', 'role': child ? 'Child' : 'Admin'},
        ],
      });
    }
    if (lists != null && request.url.path == '/api/households/h1/lists') return _json(lists);
    if (request.url.path == '/api/households/h1/search') {
      return _json({
        'hits': [
          {'kind': 'Expense', 'id': 'x1', 'title': 'Pizza'},
          {'kind': 'Payment', 'id': 'p1', 'title': 'Renda'},
          {'kind': 'Event', 'id': 'e1', 'title': 'Dentista', 'date': '2027-03-10'},
          {'kind': 'Contact', 'id': 'c1', 'title': 'Canalizador'},
        ],
      });
    }
    return http.Response('', 404);
  });
  final api = ApiClient(baseUrl: 'http://api', httpClient: server)..accessToken = 't';
  final session = SessionController(api: api, store: MemoryTokenStore());
  await session.refresh();
  final realtime = HouseholdRealtime(baseUrl: 'http://api', accessToken: () => 't');
  final shopping = ShoppingRepository(api: api, store: MemoryKeyValueStore(), saveDelay: Duration.zero);
  addTearDown(shopping.dispose);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider.value(value: api),
        ChangeNotifierProvider.value(value: session),
        ChangeNotifierProvider.value(value: shopping),
        Provider.value(value: realtime),
        ChangeNotifierProvider(
          create: (_) => NotificationCenter(api: api, realtime: realtime),
        ),
        Provider.value(
          value: PushRegistration(api: api, source: const NoPushTokenSource()),
        ),
      ],
      child: const MaterialApp(home: HomeScreen()),
    ),
  );
  await tester.pumpAndSettle();
  return realtime;
}

/// Fecha o ecrã e o tempo real (que tenta voltar a ligar), para não ficarem temporizadores pendentes.
Future<void> _close(WidgetTester tester, HouseholdRealtime realtime) async {
  await tester.pumpWidget(const SizedBox());
  await realtime.disconnect();
  await tester.pump(const Duration(minutes: 2));
}

void main() {
  List<String> destinations(WidgetTester tester) => [
    for (final d in tester.widgetList<NavigationDestination>(find.byType(NavigationDestination))) d.label,
  ];

  testWidgets('o que se procura abre no sítio certo', (tester) async {
    final realtime = await _pumpHome(tester, child: false);
    Future<void> open(String title) async {
      await tester.tap(find.byTooltip('Procurar'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'qualquer');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
    }

    await open('Pizza');
    expect(find.byType(ExpensesView), findsOneWidget);
    await open('Renda');
    expect(find.byType(PaymentsView), findsOneWidget);
    await open('Dentista');
    final calendar = tester.widget<CalendarView>(find.byType(CalendarView));
    expect((calendar.initialDate, calendar.showEveryone), (DateTime(2027, 3, 10), true));
    // Voltar ao calendário pela barra abre-o em hoje.
    await tester.tap(find.text('Tarefas'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Calendário'));
    await tester.pumpAndSettle();
    expect(tester.widget<CalendarView>(find.byType(CalendarView)).initialDate, isNull);
    await open('Canalizador');
    expect(find.text('A casa'), findsOneWidget);
    await _close(tester, realtime);
  });

  testWidgets(
    'um adulto: cinco destinos, com as Recompensas nas Tarefas e os Pagamentos, as Despesas e o Orçamento no Dinheiro',
    (tester) async {
      final realtime = await _pumpHome(tester, child: false);
      expect(destinations(tester), ['Hoje', 'Calendário', 'Tarefas', 'Compras', 'Dinheiro']);

      await tester.tap(find.text('Tarefas'));
      await tester.pumpAndSettle();
      expect(tester.widgetList<Tab>(find.byType(Tab)).map((t) => t.text), ['Tarefas', 'Recompensas']);
      await tester.tap(find.text('Recompensas'));
      await tester.pumpAndSettle();
      expect(find.byType(RewardsView), findsOneWidget);

      await tester.tap(find.text('Compras'));
      await tester.pumpAndSettle();
      expect(tester.widgetList<Tab>(find.byType(Tab)).map((t) => t.text), ['Listas', 'Refeições']);
      await tester.tap(find.text('Dinheiro'));
      await tester.pumpAndSettle();
      expect(tester.widgetList<Tab>(find.byType(Tab)).map((t) => t.text), ['Pagamentos', 'Despesas', 'Orçamento']);
      expect(find.byType(PaymentsView), findsOneWidget);
      await tester.tap(find.text('Despesas'));
      await tester.pumpAndSettle();
      expect(find.byType(ExpensesView), findsOneWidget);
      // O aviso de um pagamento volta ao separador dos Pagamentos, mesmo com as Despesas abertas.
      OpenNotification.open(NotificationTarget.of('PaymentReminder', 'h1'));
      await tester.pumpAndSettle();
      expect(find.byType(PaymentsView), findsOneWidget);

      // Um aviso de um pedido de recompensa abre logo o separador certo.
      OpenNotification.open(NotificationTarget.of('RewardRequested', 'h1'));
      await tester.pumpAndSettle();
      expect(find.byType(RewardsView), findsOneWidget);
      OpenNotification.open(NotificationTarget.of('ChoreReminder', 'h1'));
      await tester.pumpAndSettle();
      expect(find.byType(RewardsView), findsNothing);
      expect(find.byType(ChoresView), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _close(tester, realtime);
    },
  );

  testWidgets('uma criança tem as Recompensas na barra e não tem o Dinheiro', (tester) async {
    final realtime = await _pumpHome(tester, child: true);
    expect(destinations(tester), ['Hoje', 'Calendário', 'Tarefas', 'Compras', 'Prémios']);
    await tester.tap(find.text('Prémios'));
    await tester.pumpAndSettle();
    expect(find.byType(RewardsView), findsOneWidget);
    expect(find.byType(Tab), findsNothing);
    await _close(tester, realtime);
  });

  testWidgets('o que é da casa está no ícone da casa; o que é meu, no avatar', (tester) async {
    final realtime = await _pumpHome(tester, child: false, size: const Size(360, 800));

    expect(find.text('Casa da Avó Lurdes'), findsOneWidget);
    await tester.tap(find.byTooltip('A casa'));
    await tester.pumpAndSettle();
    for (final item in [
      'Recados, equipamentos e documentos',
      'Membros e convites',
      'Histórico de alterações',
      'Modo painel de cozinha',
    ]) {
      expect(find.text(item), findsOneWidget);
    }
    await tester.tapAt(const Offset(5, 700));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('O meu menu'));
    await tester.pumpAndSettle();
    expect(find.text('A minha conta'), findsOneWidget);
    expect(find.text('Terminar sessão em todos os dispositivos'), findsOneWidget);
    expect(find.text('Membros e convites'), findsNothing);
    expect(tester.takeException(), isNull);
    await _close(tester, realtime);
  });

  testWidgets('o menu de uma criança só tem o que é dela e "Mudar de criança"', (tester) async {
    final realtime = await _pumpHome(tester, child: true, size: const Size(1000, 800));

    await tester.tap(find.byTooltip('A casa'));
    await tester.pumpAndSettle();
    expect(find.text('Membros e convites'), findsOneWidget);
    expect(find.text('Histórico de alterações'), findsNothing);
    expect(find.text('Modo painel de cozinha'), findsNothing);
    await tester.tapAt(const Offset(5, 700));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('O meu menu'));
    await tester.pumpAndSettle();
    expect(find.text('Mudar de criança'), findsOneWidget);
    expect(find.text('Terminar sessão'), findsNothing);
    expect(find.text('Dispositivos com sessão iniciada'), findsNothing);
    expect(find.text('Terminar sessão em todos os dispositivos'), findsNothing);
    await _close(tester, realtime);
  });

  testWidgets('o topo da área diz o que lá há, e acompanha as mudanças', (tester) async {
    Map<String, Object?> list(int pending) => {
      'id': 'l1',
      'householdId': 'h1',
      'name': 'Semana',
      'itemCount': 3,
      'checkedCount': 3 - pending,
    };
    final realtime = await _pumpHome(tester, child: false, size: const Size(390, 860), lists: [list(2)]);
    final header = find.byType(RoomHeader);
    await tester.tap(find.byType(NavigationDestination).at(3));
    await tester.pumpAndSettle();
    expect(find.descendant(of: header, matching: find.text('Compras')), findsOneWidget);
    expect(find.descendant(of: header, matching: find.text('2 por comprar')), findsOneWidget);

    realtime.emitForTest(ShoppingListUpserted(ShoppingList.fromJson(list(0))));
    await tester.pumpAndSettle();
    expect(find.descendant(of: header, matching: find.text('nada em falta')), findsOneWidget);

    // Uma área que ainda não respondeu fica só com o nome.
    await tester.tap(find.byType(NavigationDestination).at(2));
    await tester.pumpAndSettle();
    expect(find.descendant(of: header, matching: find.byType(Text)), findsOneWidget);
    await _close(tester, realtime);
  });

  testWidgets('a 360 px com letra a 200 %, todas as secções e os dois menus cabem', (tester) async {
    final realtime = await _pumpHome(tester, child: false, size: const Size(360, 800), textScale: 2);
    for (var i = 0; i < 5; i++) {
      await tester.tap(find.byType(NavigationDestination).at(i));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'secção $i');
    }
    for (final menu in ['A casa', 'O meu menu']) {
      await tester.tap(find.byTooltip(menu));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: menu);
      await tester.tapAt(const Offset(2, 798));
      await tester.pumpAndSettle();
    }
    await _close(tester, realtime);
  });
}
