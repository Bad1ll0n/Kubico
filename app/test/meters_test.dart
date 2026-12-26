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
import 'package:kubico/src/session/session_controller.dart';
import 'package:kubico/src/session/token_store.dart';
import 'package:kubico/src/ui/meters_screen.dart';
import 'package:provider/provider.dart';

Map<String, Object?> _reading(String id, String date, List<int> values, {String? by = 'me'}) => {
  'id': id,
  'date': date,
  'values': values,
  'isNewMeter': false,
  'createdByUserId': by,
};

final _water = {
  'id': 'w',
  'name': 'Água',
  'kind': 'Water',
  'registers': 1,
  'unitPrice': 15000,
  'reference': 'CUI 123',
  'phone': '800 000 000',
  'notes': null,
  'nextDue': '2026-11-10',
  'everyMonths': 1,
  'readings': [
    _reading('r2', '2026-10-10', [112]),
    _reading('r1', '2026-09-10', [100], by: 'dad'),
  ],
  'months': [
    {'month': '2025-10-01', 'amount': 9.0, 'days': 31, 'costCents': 1350},
    {'month': '2026-09-01', 'amount': 8.0, 'days': 20, 'costCents': 1200},
    {'month': '2026-10-01', 'amount': 12.5, 'days': 31, 'costCents': 1875},
  ],
  'unusualPercent': 80,
};

typedef _Sent = List<(String, Map<String, dynamic>)>;

Future<_Sent> _pump(
  WidgetTester tester, {
  List<Object?>? meters,
  HouseholdRole role = HouseholdRole.admin,
  Map<HouseholdModule, ModuleAccess> access = const {},
  double textScale = 1,
  bool refuseLower = false,
}) async {
  tester.view.physicalSize = const Size(390, 4000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  http.Response json(Object body, [int status = 200]) => http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
  final sent = <(String, Map<String, dynamic>)>[];
  final api = ApiClient(
    baseUrl: 'http://api',
    httpClient: MockClient((request) async {
      final path = request.url.path.replaceFirst('/api/households/h1', '');
      if (request.method == 'GET') {
        return json(switch (path) {
          '' => {
            'id': 'h1',
            'name': 'Casa',
            'timeZoneId': 'Europe/Lisbon',
            'myRole': role.apiValue,
            'members': [
              {'userId': 'me', 'displayName': 'Mãe', 'role': 'Admin', 'color': '#4F7CAC'},
              {'userId': 'dad', 'displayName': 'Pai', 'role': 'Adult', 'color': '#81B29A'},
            ],
          },
          '/meters/' => meters ?? [_water],
          _ => throw StateError(path),
        });
      }
      final body = request.body.isEmpty ? <String, dynamic>{} : jsonDecode(request.body) as Map<String, dynamic>;
      sent.add(('${request.method} $path', body));
      if (refuseLower && body['isNewMeter'] == false) {
        return json({'title': 'É menos do que a leitura de 10/10/2026.', 'code': 'reading-lower'}, 409);
      }
      return http.Response('', 204);
    }),
  );
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<ApiClient>.value(value: api),
        ChangeNotifierProvider<SessionController>.value(
          value: SessionController(api: api, store: MemoryTokenStore())
            ..status = SessionStatus.signedIn
            ..user = const User(id: 'me', email: 'a@b.pt', displayName: 'Mãe'),
        ),
        Provider<HouseholdRealtime>(
          create: (_) => HouseholdRealtime(baseUrl: 'http://api', accessToken: () async => 'token'),
        ),
      ],
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: MetersScreen(
          household: HouseholdSummary(id: 'h1', name: 'Casa', role: role, access: access),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return sent;
}

/// Tudo se passa a 12 de novembro de 2026: a leitura do dia 10 está por fazer.
void _test(String name, Future<void> Function(WidgetTester tester) body) =>
    testWidgets(name, (tester) => withClock(Clock.fixed(DateTime(2026, 11, 12, 12)), () => body(tester)));

void main() {
  _test('mostra o que falta ler, o gasto por mês e o aumento fora do normal', (tester) async {
    await _pump(tester);
    expect(find.text('Falta a leitura de 10/11'), findsOneWidget);
    expect(find.text('12,5 m³ · ≈ 18,75 €'), findsOneWidget);
    expect(find.text('Setembro 2026 · 20 dias'), findsOneWidget);
    expect(find.text('Há um ano, em outubro: 9 m³'), findsOneWidget);
    expect(find.textContaining('80\u00A0%'), findsOneWidget);
    expect(find.textContaining('fuga'), findsOneWidget);
  });

  _test('escreve uma leitura; se desce, pergunta pelo contador novo sem perder os números', (tester) async {
    final sent = await _pump(tester, refuseLower: true);
    await tester.tap(find.text('Escrever a leitura'));
    await tester.pumpAndSettle();
    expect(find.text('O contador foi trocado por um novo'), findsNothing);
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();
    expect(find.text('Escreve os números do contador, só a parte inteira.'), findsOneWidget);
    expect(sent, isEmpty);

    await tester.enterText(find.byKey(const ValueKey('reading-0')), '5');
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();
    expect(find.text('É menos do que a leitura de 10/10/2026.'), findsOneWidget);
    expect(find.text('5'), findsOneWidget);

    await tester.tap(find.text('O contador foi trocado por um novo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();
    expect(find.text('Guardar'), findsNothing);
    final (path, body) = sent.last;
    expect(path, 'POST /meters/w/readings');
    expect(body['values'], [5]);
    expect((body['date'], body['isNewMeter']), ('2026-11-12', true));
    expect(body['id'], sent.first.$2['id']);
  });

  _test('junta a luz bi-horária com o preço', (tester) async {
    final sent = await _pump(tester, meters: []);
    expect(find.text('Ainda não há contadores'), findsOneWidget);
    await tester.tap(find.text('Juntar contador'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bi-horária'));
    await tester.pumpAndSettle();
    final price = find.widgetWithText(TextField, 'Preço por kWh (opcional)');
    await tester.enterText(price, 'barato');
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
    await tester.enterText(price, '0,1585');
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();
    final (path, body) = sent.single;
    expect(path, 'POST /meters/');
    expect((body['name'], body['kind'], body['registers'], body['unitPrice']), ('Luz', 'Electricity', 2, 1585));
  });

  _test('quem só usa as despesas escreve leituras e apaga as suas', (tester) async {
    await _pump(tester, role: HouseholdRole.guest, access: {HouseholdModule.expenses: ModuleAccess.participate});
    expect(find.text('Escrever a leitura'), findsOneWidget);
    expect(find.text('Juntar contador'), findsNothing);
    expect(find.byIcon(Icons.edit_rounded), findsNothing);
    await tester.tap(find.text('Leituras'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.delete_outline_rounded), findsOneWidget);
  });

  _test('cabe com a letra a 200 %, também nas folhas', (tester) async {
    await _pump(tester, textScale: 2);
    await tester.tap(find.text('Escrever a leitura'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    Navigator.of(tester.element(find.text('Guardar'))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Mudar «Água»'));
    await tester.pumpAndSettle();
    expect(find.text('Tirar o contador'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('os preços escrevem-se com vírgula ou ponto e voltam iguais', () {
    expect(parseUnitPrice('0,1585'), 1585);
    expect(parseUnitPrice('1.5 €'), 15000);
    expect(parseUnitPrice('0'), isNull);
    expect(parseUnitPrice('0,15855'), isNull);
    expect((formatUnitPrice(1585), formatUnitPrice(15000)), ('0,1585', '1,50'));
  });

  test('o aviso abre os contadores', () {
    final target = NotificationTarget.of('MeterReading', 'h1')!;
    expect((target.module, target.meters), (HouseholdModule.expenses, true));
  });
}
