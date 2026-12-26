import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kubico/src/api/api_client.dart';
import 'package:kubico/src/api/models.dart';
import 'package:kubico/src/realtime/household_realtime.dart';
import 'package:kubico/src/session/session_controller.dart';
import 'package:kubico/src/session/token_store.dart';
import 'package:kubico/src/ui/expenses_view.dart';
import 'package:provider/provider.dart';

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

/// A Mãe pagou 90 € de supermercado entre os três; o Pai e o Rui devem-lhe 30 € cada.
class _Server {
  _Server({this.formerMember = false});

  /// A Ana saiu da casa e deve 10 €.
  final bool formerMember;
  final requests = <String>[];

  /// Quantos pedidos de criar ficam sem resposta.
  int losePosts = 0;

  late final client = MockClient((request) async {
    final path = request.url.path;
    if (request.method != 'GET') requests.add('${request.method} $path ${request.body}');
    if (request.method == 'POST' && losePosts-- > 0) throw http.ClientException('sem rede');
    return switch ((request.method, path)) {
      ('GET', '/api/me') => _json({
        'user': {'id': 'mae', 'email': 'mae@kubico.test', 'displayName': 'Mãe', 'isChildProfile': false},
        'households': [
          {'id': 'h1', 'name': 'Casa', 'role': 'Admin'},
        ],
      }),
      ('GET', '/api/households/h1') => _json({
        'id': 'h1',
        'name': 'Casa',
        'timeZoneId': 'Europe/Lisbon',
        'myRole': 'Admin',
        'members': [
          {'userId': 'mae', 'displayName': 'Mãe', 'role': 'Admin', 'color': '#2F64A8', 'isChildProfile': false},
          {'userId': 'pai', 'displayName': 'Pai', 'role': 'Adult', 'color': '#2E7550', 'isChildProfile': false},
          {'userId': 'rui', 'displayName': 'Rui', 'role': 'Guest', 'color': '#A9500B', 'isChildProfile': false},
        ],
      }),
      ('GET', '/api/households/h1/expenses') => _json({
        'expenses': [
          {
            'id': 'e1',
            'description': 'Supermercado',
            'amountCents': 9000,
            'paidByUserId': 'mae',
            'date': '2026-11-10',
            'category': null,
            'shares': [
              {'userId': 'mae', 'amountCents': 3000},
              {'userId': 'pai', 'amountCents': 3000},
              {'userId': 'rui', 'amountCents': 3000},
              if (formerMember) {'userId': 'ana', 'amountCents': 0},
            ],
            'createdByUserId': 'mae',
            'updatedAt': '2026-11-10T10:00:00Z',
          },
        ],
        'settlements': [
          {
            'id': 's1',
            'fromUserId': 'pai',
            'toUserId': 'mae',
            'amountCents': 500,
            'date': '2026-11-09',
            'createdByUserId': 'pai',
          },
        ],
        'balances': [
          {'userId': 'mae', 'netCents': 6000},
          {'userId': 'pai', 'netCents': -3000},
          {'userId': 'rui', 'netCents': -3000},
          if (formerMember) {'userId': 'ana', 'netCents': -1000},
        ],
        'formerMembers': [
          if (formerMember) {'userId': 'ana', 'displayName': 'Ana'},
        ],
        'transfers': [
          {'fromUserId': 'pai', 'toUserId': 'mae', 'amountCents': 3000},
          {'fromUserId': 'rui', 'toUserId': 'mae', 'amountCents': 3000},
        ],
      }),
      ('POST', _) => _json({}, 201),
      ('PUT', _) => _json({}),
      ('DELETE', _) => http.Response('', 204),
      _ => http.Response('', 404),
    };
  });
}

Future<void> _pump(WidgetTester tester, _Server server, {double textScale = 1}) async {
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  tester.view.physicalSize = Size(textScale > 1 ? 360 : 600, textScale > 1 ? 3200 : 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final api = ApiClient(baseUrl: 'http://api', httpClient: server.client)..accessToken = 't';
  final session = SessionController(api: api, store: MemoryTokenStore());
  await session.refresh();

  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider.value(value: api),
        ChangeNotifierProvider.value(value: session),
        Provider.value(
          value: HouseholdRealtime(baseUrl: 'http://api', accessToken: () => 't'),
        ),
      ],
      child: const MaterialApp(
        home: Scaffold(
          body: ExpensesView(
            household: HouseholdSummary(id: 'h1', name: 'Casa', role: HouseholdRole.admin),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  test('os euros leem-se com vírgula ou ponto', () {
    expect(formatEuros(123450), '1234,50 €');
    expect(formatEuros(1049868), '10\u00A0498,68 €');
    expect(formatEuros(1049868, symbol: false), '10498,68');
    expect(parseEuros('12,5'), 1250);
    expect(parseEuros('12.50 €'), 1250);
    expect(parseEuros('abc'), isNull);
  });

  testWidgets('quem já saiu da casa aparece pelo nome e continua na despesa que se corrige', (tester) async {
    final server = _Server(formerMember: true);
    await _pump(tester, server);
    expect(find.text('Ana'), findsOneWidget);
    expect(find.text('deve 10,00 €'), findsOneWidget);

    await tester.tap(find.text('Supermercado'));
    await tester.pumpAndSettle();
    expect(tester.widget<FilterChip>(find.widgetWithText(FilterChip, 'Ana')).selected, isTrue);
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();
    final body = jsonDecode(server.requests.last.split(' ').skip(2).join(' ')) as Map<String, dynamic>;
    expect(body['splitWith'], ['mae', 'pai', 'rui', 'ana']);

    // Numa despesa nova já não entra.
    await tester.tap(find.text('Nova despesa'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(FilterChip, 'Ana'), findsNothing);
  });

  testWidgets('os saldos dizem quem deve a quem, acerta-se com um toque e regista-se uma despesa (F4-10)', (
    tester,
  ) async {
    final server = _Server();
    await _pump(tester, server);

    expect(find.text('recebe 60,00 €'), findsOneWidget);
    expect(find.text('deve 30,00 €'), findsNWidgets(2));
    expect(find.text('Pai para Mãe'), findsNWidgets(2), reason: 'por acertar e já registado');

    await tester.tap(find.text('Acertar').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Registar'));
    await tester.pumpAndSettle();
    expect(
      server.requests.last,
      startsWith('POST /api/households/h1/settlements {"fromUserId":"pai","toUserId":"mae","amountCents":3000'),
    );

    await tester.tap(find.text('Nova despesa'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'O quê?'), 'Gás');
    await tester.enterText(find.widgetWithText(TextField, 'Valor (€)'), '24,90');
    // Um convidado não entra de origem, mas pode escolher-se.
    final rui = find.widgetWithText(FilterChip, 'Rui');
    expect(tester.widget<FilterChip>(rui).selected, isFalse);
    await tester.tap(rui);
    await tester.tap(find.widgetWithText(FilterChip, 'Pai'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();

    final body = jsonDecode(server.requests.last.split(' ').skip(2).join(' ')) as Map<String, dynamic>;
    expect(body['description'], 'Gás');
    expect(body['amountCents'], 2490);
    expect(body['paidByUserId'], 'mae');
    expect(body['splitWith'], ['mae', 'rui'], reason: 'entrou o Rui e saiu o Pai');
  });

  Map<String, dynamic> bodyOf(String request) =>
      jsonDecode(request.split(' ').skip(2).join(' ')) as Map<String, dynamic>;

  testWidgets('se a resposta se perde, o que se escreveu fica e repetir leva o mesmo id', (tester) async {
    final server = _Server()..losePosts = 2;
    await _pump(tester, server);

    await tester.tap(find.text('Acertar').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Registar'));
    await tester.pumpAndSettle();
    final lost = bodyOf(server.requests.last)['id'];
    // O aviso sai antes de se tocar no botão que ele tapa.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Nova despesa'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'O quê?'), 'Gás');
    await tester.enterText(find.widgetWithText(TextField, 'Valor (€)'), '24,90');
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'Gás'), findsOneWidget, reason: 'o editor volta com o que se escreveu');
    expect(find.widgetWithText(TextField, '24,90'), findsOneWidget);
    expect(find.textContaining('Sem ligação ao servidor'), findsOneWidget);
    final first = bodyOf(server.requests.last);
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();
    expect(first['id'], isNotNull);
    expect(bodyOf(server.requests.last)['id'], first['id']);

    await tester.tap(find.text('Acertar').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Registar'));
    await tester.pumpAndSettle();
    expect(lost, isNotNull);
    expect(bodyOf(server.requests.last)['id'], lost);
  });

  testWidgets('apagar uma despesa ou um acerto pede confirmação', (tester) async {
    final server = _Server();
    await _pump(tester, server);

    await tester.tap(find.text('Supermercado'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apagar a despesa'));
    await tester.pumpAndSettle();
    expect(server.requests, isEmpty);
    await tester.tap(find.text('Apagar'));
    await tester.pumpAndSettle();
    expect(server.requests.single, 'DELETE /api/households/h1/expenses/e1 ');

    await tester.tap(find.byTooltip('Apagar o acerto'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apagar'));
    await tester.pumpAndSettle();
    expect(server.requests.last, 'DELETE /api/households/h1/settlements/s1 ');
  });

  testWidgets('com a letra a 200 %, o saldo fica por baixo do nome', (tester) async {
    await _pump(tester, _Server(), textScale: 2);
    expect(tester.takeException(), isNull);
    expect(
      tester.getTopLeft(find.text('recebe 60,00 €')).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(find.text('Mãe')).dy),
    );
  });
}
