import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kubico/src/api/api_client.dart';
import 'package:kubico/src/api/models.dart';
import 'package:kubico/src/notifications/open_notification.dart';
import 'package:kubico/src/realtime/household_realtime.dart';
import 'package:kubico/src/ui/budget_view.dart';
import 'package:provider/provider.dart';

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Future<List<String>> _pump(
  WidgetTester tester, {
  required ModuleAccess expenses,
  double width = 900,
  double textScale = 1,
}) async {
  tester.view.physicalSize = Size(width, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final sent = <String>[];
  final client = MockClient((request) async {
    final path = request.url.path;
    if (path == '/api/households/h1') {
      return _json({
        'id': 'h1',
        'name': 'Casa',
        'timeZoneId': 'Europe/Lisbon',
        'myRole': 'Adult',
        'members': [
          {'userId': 'me', 'displayName': 'Mãe', 'role': 'Admin', 'color': '#4F7CAC'},
          {'userId': 'kid', 'displayName': 'Rita', 'role': 'Child', 'color': '#E07A5F'},
        ],
      });
    }
    if (path == '/api/households/h1/budget') {
      return _json({
        'month': '2026-11-01',
        'spentCents': 45700,
        'limitCents': 50000,
        'categories': [
          {'category': 'Groceries', 'spentCents': 33000, 'limitCents': 30000},
          {'category': 'Leisure', 'spentCents': 8200, 'limitCents': 20000},
          {'category': 'Restaurants', 'spentCents': 4500, 'limitCents': null},
        ],
      });
    }
    if (request.method == 'GET' && path == '/api/households/h1/savings') {
      return _json([
        {
          'id': 'g1',
          'name': 'Férias no Algarve',
          'targetCents': 150000,
          'savedCents': 20000,
          'ownerUserId': null,
          'deadline': null,
          'recent': [],
        },
        {
          'id': 'g2',
          'name': 'Bicicleta',
          'targetCents': 12000,
          'savedCents': 500,
          'ownerUserId': 'kid',
          'deadline': null,
          'recent': [],
        },
      ]);
    }
    sent.add('${request.method} $path ${request.body}');
    return _json({});
  });
  final api = ApiClient(baseUrl: 'http://api', httpClient: client);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider.value(value: api),
        Provider.value(
          value: HouseholdRealtime(baseUrl: 'http://api', accessToken: () => 't'),
        ),
      ],
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: BudgetView(
            household: HouseholdSummary(
              id: 'h1',
              name: 'Casa',
              role: HouseholdRole.adult,
              access: {HouseholdModule.expenses: expenses},
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return sent;
}

void main() {
  testWidgets('o orçamento mostra o gasto por categoria, avisa o que passou e põe dinheiro num objetivo', (
    tester,
  ) async {
    await withClock(Clock.fixed(DateTime(2026, 11, 10)), () async {
      final sent = await _pump(tester, expenses: ModuleAccess.manage);

      expect(find.text('Supermercado'), findsOneWidget);
      expect(find.text('Passou o limite em 30,00 €'), findsOneWidget);
      expect(find.text('Lazer'), findsOneWidget);
      expect(find.text('457,00 €'), findsOneWidget);
      expect(
        find.text('Nas categorias com limite: 412,00 € / 500,00 €'),
        findsOneWidget,
        reason: 'os Restaurantes não têm limite e não contam para ele',
      );
      expect(find.text('Férias no Algarve'), findsOneWidget);
      expect(find.text('Mealheiro de Rita'), findsOneWidget);
      expect(find.text('Limites'), findsOneWidget, reason: 'quem gere define os limites');

      await tester.tap(find.text('Pôr').first);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '25');
      await tester.tap(find.widgetWithText(FilledButton, 'Pôr'));
      await tester.pumpAndSettle();
      final movement = sent.singleWhere((r) => r.startsWith('POST /api/households/h1/savings/g1/movements'));
      expect(movement, contains('"amountCents":2500'));
    });
  });

  testWidgets('quem só vê as Despesas não muda limites nem objetivos', (tester) async {
    await withClock(Clock.fixed(DateTime(2026, 11, 10)), () async {
      await _pump(tester, expenses: ModuleAccess.view);
      expect(find.text('Limites'), findsNothing);
      expect(find.text('Novo objetivo'), findsNothing);
      expect(find.text('Pôr'), findsNothing);
    });
  });

  testWidgets('um limite mal escrito não se guarda como "sem limite"', (tester) async {
    await withClock(Clock.fixed(DateTime(2026, 11, 10)), () async {
      final sent = await _pump(tester, expenses: ModuleAccess.manage);
      await tester.tap(find.text('Limites'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Supermercado'), 'abc');
      await tester.tap(find.text('Guardar'));
      await tester.pumpAndSettle();
      expect(find.text('Escreve o valor.'), findsOneWidget);
      expect(sent, isEmpty);

      await tester.enterText(find.widgetWithText(TextField, 'Supermercado'), '350');
      await tester.tap(find.text('Guardar'));
      await tester.pumpAndSettle();
      expect(sent.single, startsWith('PUT /api/households/h1/budget/limits'));
      expect(sent.single, contains('35000'));
    });
  });

  testWidgets('com a letra a 200 % num telemóvel, nada fica cortado', (tester) async {
    await withClock(Clock.fixed(DateTime(2026, 11, 10)), () async {
      await _pump(tester, expenses: ModuleAccess.manage, width: 360, textScale: 2);
      expect(tester.takeException(), isNull);
      expect(find.text('Supermercado'), findsOneWidget);
    });
  });

  test('um alerta do orçamento abre o Dinheiro', () {
    expect(
      NotificationTarget.of('BudgetAlert', 'h1'),
      const NotificationTarget(householdId: 'h1', module: HouseholdModule.expenses),
    );
  });

  test('as despesas sem categoria ou com texto livre contam em "Outros"', () {
    expect(SpendingCategory.of(null), SpendingCategory.other);
    expect(SpendingCategory.of('Gelados'), SpendingCategory.other);
    expect(SpendingCategory.of('Groceries'), SpendingCategory.groceries);
  });
}
