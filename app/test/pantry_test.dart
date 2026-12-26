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
import 'package:kubico/src/ui/pantry_screen.dart';
import 'package:kubico/src/ui/pantry_words.dart';
import 'package:provider/provider.dart';

Map<String, Object?> _item(String id, String name, String place, {String? expires, bool low = false}) => {
  'id': id,
  'name': name,
  'place': place,
  'quantity': null,
  'category': null,
  'expiresOn': expires,
  'isLow': low,
};

ShoppingItem _bought(String id, String name, {String? category}) => ShoppingItem(
  id: id,
  listId: 'l1',
  name: name,
  quantity: null,
  category: category,
  isChecked: true,
  addedByUserId: 'me',
  createdAt: DateTime.utc(2026, 11),
  updatedAt: DateTime.utc(2026, 11),
);

final _pantry = {
  'items': [
    _item('y', 'Iogurtes', 'Fridge', expires: '2026-11-09'),
    _item('c', 'Cenouras', 'Fridge', expires: '2026-11-11'),
    _item('r', 'Arroz', 'Cupboard', low: true),
  ],
  'ideas': [
    {
      'recipeId': 'r1',
      'title': 'Sopa de legumes',
      'uses': ['Cenouras'],
      'missing': ['Nabo'],
    },
  ],
};

typedef _Sent = List<(String, Map<String, dynamic>)>;

Future<_Sent> _pump(
  WidgetTester tester, {
  Widget? home,
  Map<HouseholdModule, ModuleAccess> access = const {},
  double textScale = 1,
}) async {
  tester.view.physicalSize = const Size(390, 3000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  http.Response json(Object body) => http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
  final sent = <(String, Map<String, dynamic>)>[];
  final api = ApiClient(
    baseUrl: 'http://api',
    httpClient: MockClient((request) async {
      final path = request.url.path.replaceFirst('/api/households/h1', '');
      if (request.method == 'GET') {
        return json(switch (path) {
          '' => {'id': 'h1', 'name': 'Casa', 'timeZoneId': 'Europe/Lisbon', 'myRole': 'Admin', 'members': <Object>[]},
          '/pantry/' => _pantry,
          '/lists' => [
            {'id': 'l1', 'householdId': 'h1', 'name': 'Supermercado', 'itemCount': 0, 'checkedCount': 0},
          ],
          '/recipes' => <Object>[],
          '/meals' => [
            {
              'date': '2026-11-10',
              'slot': 'Dinner',
              'recipeId': null,
              'text': 'Restos',
              'updatedAt': '2026-11-01T10:00:00Z',
            },
          ],
          _ => throw StateError(path),
        });
      }
      sent.add((
        '${request.method} $path',
        request.body.isEmpty ? const {} : jsonDecode(request.body) as Map<String, dynamic>,
      ));
      if (path == '/pantry/to-list') {
        return json({
          'added': 1,
          'names': ['Arroz'],
        });
      }
      if (path.startsWith('/meals/')) {
        return json({
          'date': '2026-11-11',
          'slot': 'Dinner',
          'recipeId': 'r1',
          'text': null,
          'updatedAt': '2026-11-01T10:00:00Z',
        });
      }
      return http.Response('', 204);
    }),
  );
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<ApiClient>.value(value: api),
        Provider<HouseholdRealtime>(
          create: (_) => HouseholdRealtime(baseUrl: 'http://api', accessToken: () async => 'token'),
        ),
      ],
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home:
            home ??
            PantryScreen(
              household: HouseholdSummary(id: 'h1', name: 'Casa', role: HouseholdRole.admin, access: access),
            ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return sent;
}

void _test(String name, Future<void> Function(WidgetTester tester) body) =>
    testWidgets(name, (tester) => withClock(Clock.fixed(DateTime(2026, 11, 10, 12)), () => body(tester)));

void main() {
  _test('mostra o que gastar primeiro e o que está a acabar vai para a lista', (tester) async {
    final sent = await _pump(tester);
    expect(find.text('Gastar primeiro'), findsOneWidget);
    expect(find.text('Passou do prazo ontem'), findsOneWidget);
    expect(find.text('Acaba o prazo amanhã'), findsOneWidget);
    // O que se gasta primeiro não se repete no sítio dele.
    expect(find.text('Cenouras'), findsOneWidget);
    expect(find.text('Frigorífico'), findsNothing);

    await tester.tap(find.text('Pôr na lista o que está a acabar (1)'));
    await tester.pumpAndSettle();
    expect(sent.single.$1, 'POST /pantry/to-list');
    expect(sent.single.$2['ids'], ['r']);
    expect(find.text('Foram para a lista «Supermercado»: Arroz.'), findsOneWidget);
  });

  _test('uma ideia vai para um jantar, e vê-se o que lá estava', (tester) async {
    final sent = await _pump(tester);
    expect(find.text('Gasta: Cenouras\nFalta: Nabo'), findsOneWidget);
    await tester.tap(find.text('Sopa de legumes'));
    await tester.pumpAndSettle();
    expect(find.text('Fica em vez de «Restos»'), findsOneWidget);
    await tester.tap(find.text('Livre').first);
    await tester.pumpAndSettle();
    expect(sent.single.$1, 'PUT /meals/2026-11-11/Dinner');
    expect(sent.single.$2, {'recipeId': 'r1'});
  });

  _test('escrevem-se várias coisas de uma vez, e o que acabou pode voltar', (tester) async {
    final sent = await _pump(tester);
    await tester.enterText(find.byType(TextField), 'massa, 6 iogurtes');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    final items = (sent.single.$2['items'] as List).cast<Map<String, dynamic>>();
    expect(items.map((i) => (i['name'], i['quantity'], i['place'])), [
      ('massa', null, 'Cupboard'),
      ('iogurtes', '6', 'Fridge'),
    ]);

    await tester.tap(find.byTooltip('Opções de «Arroz»'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Acabou'));
    await tester.pumpAndSettle();
    expect(sent.last.$1, 'DELETE /pantry/r');
    await tester.tap(find.text('Desfazer'));
    await tester.pumpAndSettle();
    expect(((sent.last.$2['items'] as List).single as Map)['id'], 'r');
  });

  _test('arrumar as compras: os detergentes ficam de fora', (tester) async {
    final sent = await _pump(
      tester,
      home: PutAwayScreen(
        householdId: 'h1',
        items: [
          _bought('a', 'Leite', category: 'Laticínios'),
          _bought('b', 'Lixívia', category: 'Limpeza'),
          _bought('c', 'Ervilhas congeladas'),
        ],
      ),
    );
    await tester.tap(find.text('Arrumar e limpar o carrinho'));
    await tester.pumpAndSettle();
    final items = (sent.single.$2['items'] as List).cast<Map<String, dynamic>>();
    expect(items.map((i) => (i['id'], i['place'])), [('a', 'Fridge'), ('c', 'Freezer')]);
  });

  _test('quem só vê não muda nada', (tester) async {
    await _pump(
      tester,
      access: {HouseholdModule.meals: ModuleAccess.view, HouseholdModule.shopping: ModuleAccess.view},
    );
    expect(find.byType(TextField), findsNothing);
    expect(find.byTooltip('Opções de «Arroz»'), findsNothing);
    expect(find.textContaining('Pôr na lista'), findsNothing);
    expect(find.text('Sopa de legumes'), findsOneWidget);
  });

  _test('aguenta a letra a 200 %', (tester) async {
    await _pump(tester, textScale: 2);
    await tester.tap(find.text('Arroz'));
    await tester.pumpAndSettle();
    expect(find.text('Juntar validade'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('a validade diz-se como se fala, e o aviso abre a despensa', () {
    final today = DateTime(2026, 11, 10);
    expect(describeExpiry(DateTime(2026, 11, 10), today), 'Acaba o prazo hoje');
    expect(describeExpiry(DateTime(2026, 11, 7), today), 'Passou do prazo há 3 dias');
    expect(describeExpiry(DateTime(2026, 11, 13), today), 'Até sexta-feira, 13 de novembro');
    expect(describeExpiry(DateTime(2027, 1, 5), today), 'Até 05/01/2027');
    final target = NotificationTarget.of('PantryExpiring', 'h1')!;
    expect((target.module, target.pantry), (HouseholdModule.meals, true));
  });
}
