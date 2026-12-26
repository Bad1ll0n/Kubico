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
import 'package:kubico/src/ui/pet_words.dart';
import 'package:kubico/src/ui/pets_screen.dart';
import 'package:provider/provider.dart';

http.Response _json(Object body) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

const _rex = {
  'id': 'rex',
  'name': 'Rex',
  'species': 'Dog',
  'breed': 'Labrador',
  'birthDate': '2023-05-10',
  'vetName': 'Clínica do Bairro',
  'vetPhone': '210000000',
  'food': '80 g',
  'mealsPerDay': 2,
  'care': [
    {'id': 'c1', 'kind': 'Vaccine', 'title': 'Raiva', 'nextDate': '2026-11-02', 'every': 1, 'unit': 'Year'},
    {'id': 'c2', 'kind': 'Food', 'title': 'Comprar ração', 'nextDate': '2026-11-09', 'every': 1, 'unit': 'Month'},
  ],
  'records': [
    {'id': 'r1', 'kind': 'Weight', 'title': 'Peso', 'date': '2026-10-01', 'weightGrams': 28500, 'notes': null},
  ],
  'meals': [
    {'number': 1, 'userId': 'kid', 'at': '2026-11-04T08:10:00Z'},
  ],
};

Future<List<(String, Map<String, dynamic>)>> _pump(
  WidgetTester tester, {
  HouseholdRole role = HouseholdRole.admin,
  List<Object> pets = const [_rex],
  double width = 900,
  double textScale = 1,
}) async {
  tester.view.physicalSize = Size(width, 3000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final sent = <(String, Map<String, dynamic>)>[];
  final client = MockClient((request) async {
    final path = request.url.path;
    if (path == '/api/households/h1') {
      return _json({
        'id': 'h1',
        'name': 'Casa',
        'timeZoneId': 'Europe/Lisbon',
        'myRole': role.apiValue,
        'members': [
          {'userId': 'me', 'displayName': 'Mãe', 'role': 'Admin', 'color': '#4F7CAC'},
          {'userId': 'kid', 'displayName': 'Rita', 'role': 'Child', 'color': '#E07A5F'},
        ],
      });
    }
    if (request.method == 'GET' && path == '/api/households/h1/pets/') return _json(pets);
    sent.add((
      '${request.method} ${path.replaceFirst('/api/households/h1/pets/', '')}',
      request.body.isEmpty ? {} : jsonDecode(request.body) as Map<String, dynamic>,
    ));
    return http.Response('', 204);
  });
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider.value(
          value: ApiClient(baseUrl: 'http://api', httpClient: client),
        ),
        Provider.value(
          value: HouseholdRealtime(baseUrl: 'http://api', accessToken: () => 't'),
        ),
      ],
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: PetsScreen(
          household: HouseholdSummary(id: 'h1', name: 'Casa', role: role),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return sent;
}

final _clock = Clock.fixed(DateTime(2026, 11, 4, 10));

void main() {
  testWidgets('vê-se quem deu de comer, dá-se a segunda refeição e marca-se uma vacina, com desfazer', (tester) async {
    await withClock(_clock, () async {
      final sent = await _pump(tester);
      expect(find.text('Cão · Labrador · 3 anos'), findsOneWidget);
      expect(find.textContaining('Rita, às '), findsOneWidget);
      expect(find.text('Por fazer há 2 dias · todos os anos'), findsOneWidget);
      expect(find.text('Daqui a 5 dias · todos os meses'), findsOneWidget);

      await tester.tap(find.text('2.ª refeição'));
      await tester.pumpAndSettle();
      expect(sent.removeLast().$1, 'PUT rex/meals/2');

      await tester.tap(find.byTooltip('Marcar «Raiva» como feito'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Peso em quilos (opcional)'), 'muito');
      await tester.tap(find.text('Está feito'));
      await tester.pumpAndSettle();
      expect(sent, isEmpty, reason: 'o peso não se percebe');
      await tester.enterText(find.widgetWithText(TextField, 'Peso em quilos (opcional)'), '28,7');
      await tester.tap(find.text('Está feito'));
      await tester.pumpAndSettle();
      final (path, body) = sent.removeLast();
      expect(path, 'POST care/c1/done');
      expect((body['due'], body['date'], body['weightGrams']), ('2026-11-02', '2026-11-04', 28700));

      await tester.tap(find.text('Desfazer'));
      await tester.pumpAndSettle();
      expect(sent.removeLast().$1, 'DELETE records/${body['id']}');

      await tester.tap(find.text('O que já se fez'));
      await tester.pumpAndSettle();
      expect(find.text('01/10/2026 · 28,5 kg'), findsOneWidget);
      await tester.tap(find.text('Dados e veterinário'));
      await tester.pumpAndSettle();
      expect(find.text('Clínica do Bairro'), findsOneWidget);
    });
  });

  testWidgets('juntar um animal e um cuidado, com a repetição habitual sugerida', (tester) async {
    await withClock(_clock, () async {
      final sent = await _pump(tester);
      await tester.tap(find.text('Juntar animal'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Guardar'));
      await tester.pumpAndSettle();
      expect(find.text('Escreve o nome do animal.'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextField, 'Nome'), 'Mia');
      await tester.tap(find.widgetWithText(ChoiceChip, 'Gato'));
      await tester.tap(find.widgetWithText(ChoiceChip, 'Não marcar'));
      await tester.pump();
      await tester.tap(find.text('Guardar'));
      await tester.pumpAndSettle();
      var (path, body) = sent.removeLast();
      expect(path, 'POST ');
      expect((body['name'], body['species'], body['mealsPerDay']), ('Mia', 'Cat', 0));

      await tester.tap(find.text('Juntar cuidado'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, 'Desparasitação'));
      await tester.pump();
      await tester.tap(find.text('Guardar'));
      await tester.pumpAndSettle();
      (path, body) = sent.removeLast();
      expect(path, 'POST rex/care');
      expect(
        (body['kind'], body['title'], body['nextDate'], body['every'], body['unit']),
        ('Deworming', 'Desparasitação', '2026-11-04', 3, 'Month'),
      );
    });
  });

  testWidgets('uma criança marca as refeições e não muda mais nada', (tester) async {
    await withClock(_clock, () async {
      final sent = await _pump(tester, role: HouseholdRole.child);
      for (final hidden in ['Juntar animal', 'Juntar cuidado']) {
        expect(find.text(hidden), findsNothing);
      }
      expect(find.byTooltip('Mudar «Rex»'), findsNothing);
      expect(find.byTooltip('Marcar «Raiva» como feito'), findsNothing);
      await tester.tap(find.text('1.ª refeição'));
      await tester.pumpAndSettle();
      expect(sent.single.$1, 'DELETE rex/meals/1');
    });
  });

  testWidgets('cabe num telemóvel pequeno com letra a 200 %, e sem animais explica o que é', (tester) async {
    await withClock(_clock, () async {
      await _pump(tester, width: 360, textScale: 2);
      expect(tester.takeException(), isNull);
      for (final open in ['Juntar animal', 'Juntar cuidado']) {
        await tester.ensureVisible(find.text(open));
        await tester.tap(find.text(open));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
      }
      await tester.pumpWidget(const SizedBox());
      await _pump(tester, pets: const []);
      expect(find.text('Ainda não há animais'), findsOneWidget);
    });
  });

  test('datas, pesos e idades em palavras', () {
    final today = DateTime(2026, 11, 4);
    expect(describePetDue(DateTime(2026, 11, 4), today), 'hoje');
    expect(describePetDue(DateTime(2026, 11, 3), today), 'por fazer desde ontem');
    expect(describePetDue(DateTime(2026, 12, 24), today), 'a 24 de dezembro');
    expect(describePetDue(DateTime(2027, 11, 4), today), 'a 04/11/2027');
    // Passa pela mudança da hora.
    expect(describePetDue(DateTime(2026, 10, 30), DateTime(2026, 10, 20)), 'daqui a 10 dias');
    expect([850, 1000, 4300, 4250, 20000].map(formatWeight), ['850 g', '1 kg', '4,3 kg', '4,25 kg', '20 kg']);
    expect(['4,3', '4.3', '0', '-1', 'x', ''].map(parseWeight), [4300, 4300, null, null, null, null]);
    Pet born(DateTime date) => Pet(id: 'p', name: 'P', species: PetSpecies.cat, birthDate: date);
    expect(born(DateTime(2026, 10, 20)).age(today), 'menos de 1 mês');
    expect(born(DateTime(2026, 6, 4)).age(today), '5 meses');
    expect(born(DateTime(2025, 11, 5)).age(today), '11 meses');
    expect(born(DateTime(2025, 11, 4)).age(today), '1 ano');
    expect(NotificationTarget.of('PetReminder', 'h1'), const NotificationTarget(householdId: 'h1'));
  });
}
