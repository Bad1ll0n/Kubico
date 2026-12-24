import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kubico/src/api/api_client.dart';
import 'package:kubico/src/api/models.dart';
import 'package:kubico/src/notifications/open_notification.dart';
import 'package:kubico/src/offline/response_cache.dart';
import 'package:kubico/src/realtime/household_realtime.dart';
import 'package:kubico/src/session/session_controller.dart';
import 'package:kubico/src/session/token_store.dart';
import 'package:kubico/src/ui/expenses_view.dart';
import 'package:kubico/src/ui/money_view.dart';
import 'package:kubico/src/ui/payment_amounts.dart';
import 'package:kubico/src/ui/payments_view.dart';
import 'package:kubico/src/ui/quick_add.dart';
import 'package:provider/provider.dart';

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

/// Terça, 10/11/2026: a renda em atraso, o streaming por conferir, a luz (estimada) daqui a 3 dias e o ginásio só da
/// Mãe, para o mês que vem.
class _Server {
  _Server({this.empty = false});

  final bool empty;
  final requests = <({String method, String path, Map<String, dynamic> body})>[];

  /// Quantos pagamentos ficam sem resposta.
  int losePays = 0;

  Map<String, dynamic> _due(
    String id,
    String name,
    String category,
    String date,
    int cents,
    String state, {
    bool estimate = false,
    bool automatic = false,
    bool personal = false,
    bool reference = false,
    String? responsible,
  }) => {
    'paymentId': id,
    'name': name,
    'category': category,
    'dueDate': date,
    'amountCents': cents,
    'isEstimate': estimate,
    'state': state,
    'method': automatic ? 'Card' : 'Other',
    'isAutomatic': automatic,
    'isPersonal': personal,
    'responsibleUserId': responsible,
    'hasReference': reference,
    'canPay': true,
  };

  Map<String, dynamic> _payment(
    String id,
    String name,
    String category,
    String next,
    int cents, {
    bool personal = false,
  }) => {
    'id': id,
    'name': name,
    'category': category,
    'amountCents': cents,
    'isVariable': id == 'luz',
    'method': 'Other',
    'isAutomatic': false,
    'unit': 'Month',
    'interval': 1,
    'rule': 'FixedDay',
    'nextDue': next,
    'isPersonal': personal,
    'splitWith': <String>[],
    'remindDaysBefore': 3,
    'noticeDays': 0,
    'isTrial': false,
    'lastPaidCents': id == 'luz' ? 5800 : null,
    'yearlyCents': cents * 12,
    'isEnded': false,
    'canEdit': true,
  };

  late final client = MockClient((request) async {
    final path = request.url.path;
    if (request.method != 'GET') {
      requests.add((
        method: request.method,
        path: path.replaceFirst('/api/households/h1/payments', ''),
        body: request.body.isEmpty ? {} : jsonDecode(request.body) as Map<String, dynamic>,
      ));
    }
    if (path.endsWith('/pay') && request.method == 'POST') {
      if (losePays-- > 0) throw http.ClientException('sem rede');
      return _json({
        'paymentId': 'luz',
        'dueDate': '2026-11-13',
        'amountCents': 6250,
        'paidOn': '2026-11-10',
        'paidByUserId': 'mae',
        'previousCents': 5800,
        'shareCents': [3125, 3125],
      });
    }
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
          {'userId': 'rita', 'displayName': 'Rita', 'role': 'Child', 'color': '#A9500B', 'isChildProfile': true},
        ],
      }),
      ('GET', '/api/households/h1/expenses') => _json({
        'expenses': <Object>[],
        'settlements': <Object>[],
        'balances': <Object>[],
        'transfers': <Object>[],
      }),
      ('GET', '/api/households/h1/payments') => _json({
        'today': '2026-11-10',
        'due': empty
            ? <Object>[]
            : [
                _due('renda', 'Renda', 'Housing', '2026-11-08', 75000, 'Overdue', responsible: 'pai'),
                _due('tv', 'Streaming', 'Streaming', '2026-11-09', 1399, 'ToConfirm', automatic: true),
                _due('luz', 'Luz', 'Energy', '2026-11-13', 6100, 'Upcoming', estimate: true, reference: true),
                _due('gym', 'Ginásio', 'Health', '2026-12-01', 2990, 'Upcoming', personal: true),
              ],
        'payments': empty
            ? <Object>[]
            : [
                _payment('renda', 'Renda', 'Housing', '2026-12-08', 75000),
                _payment('luz', 'Luz', 'Energy', '2026-11-13', 6100),
                _payment('gym', 'Ginásio', 'Health', '2026-12-01', 2990, personal: true),
              ],
        'monthlyCents': empty ? 0 : 85489,
        'yearlyCents': empty ? 0 : 1025868,
        'hasEstimates': true,
        'byCategory': [
          if (!empty) ...[
            {'category': 'Housing', 'monthlyCents': 75000},
            {'category': 'Energy', 'monthlyCents': 6100},
          ],
        ],
      }),
      ('GET', '/api/households/h1/payments/luz/occurrences/2026-11-13/reference') => _json({
        'entity': '21312',
        'reference': '123456789',
      }),
      ('POST', _) => _json({}, 201),
      ('PUT', _) => _json({}),
      ('DELETE', _) => http.Response('', 204),
      _ => http.Response('', 404),
    };
  });
}

Future<void> _pump(
  WidgetTester tester,
  _Server server, {
  double textScale = 1,
  HouseholdRole role = HouseholdRole.admin,
}) async {
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  tester.view.physicalSize = Size(textScale > 1 ? 360 : 600, textScale > 1 ? 4000 : 2000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  addTearDown(() => PaymentAmounts.hidden.value = false);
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
      child: MaterialApp(
        home: Scaffold(
          body: MoneyView(
            household: HouseholdSummary(
              id: 'h1',
              name: 'Casa',
              role: role,
              access: const {HouseholdModule.expenses: ModuleAccess.manage},
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('mostra o que está em atraso, por conferir, o desta semana e o que vem depois', (tester) async {
    await _pump(tester, _Server());

    expect(find.text('≈ 854,89 €'), findsOneWidget);
    expect(find.text('1 pagamento em atraso'), findsOneWidget);
    expect(find.text('Próximos 7 dias: 1 · ≈ 61,00 €'), findsOneWidget);
    expect(find.text('Venceu a 08/11 · trata Pai'), findsOneWidget);
    expect(find.text('Deve ter saído a 09/11'), findsOneWidget);
    expect(find.text('Vence a 13/11'), findsOneWidget);
    expect(find.text('Vence a 01/12 · só tu vês'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'Confirmar'), findsOneWidget);

    await tester.tap(find.byTooltip('Esconder os valores'));
    await tester.pumpAndSettle();
    expect(find.textContaining('854,89'), findsNothing);
    expect(find.textContaining('750,00'), findsNothing);
  });

  testWidgets('o que varia pergunta quanto foi; repetir depois de uma falha usa o mesmo pedido, e dá para desfazer', (
    tester,
  ) async {
    final server = _Server()..losePays = 1;
    await _pump(tester, server);
    Future<void> pay() async {
      await tester.tap(find.widgetWithText(OutlinedButton, 'Pago').at(1));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '62,50');
      await tester.tap(find.text('Registar'));
      await tester.pumpAndSettle();
    }

    await pay();
    await pay();

    final [lost, done] = server.requests;
    expect(done.path, '/luz/occurrences/2026-11-13/pay');
    expect(done.body['amountCents'], 6250);
    expect(done.body['requestId'], lost.body['requestId']);
    expect(
      find.text('«Luz» pago. Criada a despesa: 31,25 € a cada um. Subiu 4,50 € desde a última vez.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Desfazer'));
    await tester.pumpAndSettle();
    expect((server.requests.last.method, server.requests.last.path), ('DELETE', '/luz/occurrences/2026-11-13/pay'));
  });

  testWidgets('o valor certo paga-se com um toque, sem perguntas', (tester) async {
    final server = _Server();
    await _pump(tester, server);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Pago').first);
    await tester.pumpAndSettle();
    expect(server.requests.single.path, '/renda/occurrences/2026-11-08/pay');
    expect(server.requests.single.body['amountCents'], isNull);
  });

  testWidgets('a referência copia-se e nunca fica na cópia do aparelho', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await _pump(tester, _Server());

    await tester.tap(find.text('Vence a 13/11'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copiar a referência'));
    await tester.pumpAndSettle();

    expect(copied, '123456789');
    expect(find.text('Referência copiada. Entidade: 21312.'), findsOneWidget);
    expect(ResponseCache.isCacheable('/api/households/h1/payments'), isTrue);
    expect(ResponseCache.isCacheable('/api/households/h1/payments/luz/occurrences/2026-11-13/reference'), isFalse);
  });

  testWidgets('sem pagamentos, começa-se por um modelo; "Só eu" não leva quem trata nem quem divide', (tester) async {
    final server = _Server(empty: true);
    await _pump(tester, server);
    expect(find.text('O que se paga todos os meses?'), findsOneWidget);
    await tester.tap(find.text('Ginásio'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();
    expect(find.text('Escreve o valor, ou diz que varia.'), findsOneWidget);
    expect(server.requests, isEmpty);

    await tester.tap(find.widgetWithText(FilterChip, 'Pai'));
    expect(find.widgetWithText(FilterChip, 'Rita'), findsNothing);
    await tester.enterText(find.widgetWithText(TextField, 'Valor (€)'), '29,90');
    await tester.tap(find.text('Só eu'));
    await tester.pumpAndSettle();
    expect(find.text('Dividir por'), findsNothing);
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();

    final body = server.requests.single.body;
    expect(body, containsPair('name', 'Ginásio'));
    expect(body, containsPair('category', 'Health'));
    expect(body, containsPair('method', 'DirectDebit'));
    expect(body, containsPair('amountCents', 2990));
    expect(body, containsPair('isPersonal', true));
    expect(body['splitWith'], isEmpty);
    expect(body['id'], isNotNull);
    expect(find.byType(PaymentsView), findsOneWidget);
  });

  testWidgets('aguenta letra a 200 % num telemóvel estreito', (tester) async {
    await _pump(tester, _Server(), textScale: 2);
    expect(tester.takeException(), isNull);
    expect(find.text('750,00 €'), findsOneWidget);
    await tester.tap(find.byTooltip('Mudar o pagamento').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mais opções'));
    await tester.pumpAndSettle();
    expect(find.text('Como se paga'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('uma criança a quem abriram as Despesas não vê os pagamentos', (tester) async {
    await _pump(tester, _Server(), role: HouseholdRole.child);
    expect(find.byType(ExpensesView), findsOneWidget);
    expect(find.byType(PaymentsView), findsNothing);
    expect(
      quickAddsFor(
        const HouseholdSummary(
          id: 'h1',
          name: 'Casa',
          role: HouseholdRole.child,
          access: {HouseholdModule.expenses: ModuleAccess.manage},
        ),
      ),
      isNot(contains(QuickAdd.payment)),
    );
  });

  test('o aviso de um pagamento abre o Dinheiro', () {
    expect(NotificationTarget.of('PaymentReminder', 'h1')?.module, HouseholdModule.expenses);
  });
}
