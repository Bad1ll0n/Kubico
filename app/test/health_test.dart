import 'dart:convert';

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
import 'package:kubico/src/ui/design/components.dart';
import 'package:kubico/src/ui/health_screen.dart';
import 'package:provider/provider.dart';

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Map<String, dynamic> _person(String id, {Map<String, String?>? card, bool canEdit = true, bool withMedicine = false}) =>
    {
      'userId': id,
      'card': card,
      'sharedWithAdults': false,
      'canEdit': canEdit,
      'medications': [
        if (withMedicine)
          {
            'id': 'm1',
            'userId': id,
            'name': 'Xarope',
            'dose': '5 ml',
            'times': ['08:00', '20:00'],
            'startDate': '2026-11-01',
            'endDate': null,
            'notes': null,
            'updatedAt': '2026-11-01T09:00:00Z',
          },
      ],
      'today': [
        if (withMedicine) ...[
          {
            'medicationId': 'm1',
            'userId': id,
            'name': 'Xarope',
            'dose': '5 ml',
            'date': '2026-11-04',
            'time': '08:00',
            'takenAt': '2026-11-04T08:05:00Z',
            'takenByUserId': id,
          },
          {
            'medicationId': 'm1',
            'userId': id,
            'name': 'Xarope',
            'dose': '5 ml',
            'date': '2026-11-04',
            'time': '20:00',
            'takenAt': null,
            'takenByUserId': null,
          },
        ],
      ],
    };

Future<List<String>> _pump(WidgetTester tester, {required HouseholdRole role, required List<Object> people}) async {
  tester.view.physicalSize = const Size(900, 2400);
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
        'myRole': role.apiValue,
        'members': [
          {'userId': 'me', 'displayName': 'Mãe', 'role': 'Admin', 'color': '#4F7CAC'},
          {'userId': 'kid', 'displayName': 'Rita', 'role': 'Child', 'color': '#E07A5F'},
        ],
      });
    }
    if (request.method == 'GET' && path == '/api/households/h1/health/') return _json(people);
    sent.add('${request.method} $path ${request.body}');
    return http.Response('', 204);
  });
  final api = ApiClient(baseUrl: 'http://api', httpClient: client);
  final session = SessionController(api: api, store: MemoryTokenStore())
    ..user = const User(id: 'me', email: 'mae@kubico.test', displayName: 'Mãe');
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
        home: HealthScreen(
          household: HouseholdSummary(id: 'h1', name: 'Casa', role: role),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return sent;
}

void main() {
  testWidgets('um adulto vê a sua ficha e a da criança, marca a toma e abre o cartão de emergência', (tester) async {
    final sent = await _pump(
      tester,
      role: HouseholdRole.admin,
      people: [
        _person('me'),
        _person('kid', card: {'allergies': 'Amendoins', 'emergencyPhone': '912345678'}, withMedicine: true),
      ],
    );

    expect(find.text('A minha saúde'), findsOneWidget);
    expect(find.text('Ainda sem ficha de saúde.'), findsOneWidget);
    expect(find.text('Alergias: Amendoins'), findsOneWidget, reason: 'as alergias veem-se logo, em destaque');
    expect(find.text('Xarope (5 ml)'), findsOneWidget);
    expect(find.textContaining('Tomado às'), findsOneWidget);

    await tester.tap(find.text('20:00 · Xarope (5 ml)'));
    await tester.pumpAndSettle();
    expect(sent, contains('PUT /api/households/h1/health/medications/m1/doses/2026-11-04/20:00 '));

    expect(find.text('Preencher a ficha'), findsOneWidget, reason: 'sem ficha, não há cartão para mostrar');
    await tester.tap(find.text('Cartão de emergência'));
    await tester.pumpAndSettle();
    expect(find.text('Numa emergência, liga 112.'), findsOneWidget);
    expect(find.text('Amendoins'), findsOneWidget);
    expect(find.text('Ligar para 912345678'), findsOneWidget);
    expect(find.text('Ligar para 112'), findsOneWidget);
  });

  testWidgets('uma criança vê a sua ficha mas não a muda', (tester) async {
    await _pump(
      tester,
      role: HouseholdRole.child,
      people: [
        _person('me', card: {'bloodType': 'O+'}, canEdit: false),
      ],
    );
    expect(find.text('Grupo sanguíneo: O+'), findsOneWidget);
    expect(find.text('Mudar a ficha'), findsNothing);
    expect(find.text('Juntar medicamento'), findsNothing);
    expect(find.text('Só tu e os adultos que tratam de ti veem a tua ficha. Fica guardada cifrada.'), findsOneWidget);
  });

  test('só se liga para o que é um número de telefone', () {
    expect(phoneUri('+351 912 345 678').toString(), 'tel:+351912345678');
    expect(phoneUri('112').toString(), 'tel:112');
    expect(phoneUri('prof2026@escola.test'), isNull);
    expect(phoneUri('à tarde'), isNull);
  });

  test('o lembrete de um medicamento abre a casa no Hoje', () {
    expect(NotificationTarget.of('MedicationReminder', 'h1'), const NotificationTarget(householdId: 'h1'));
  });
}
