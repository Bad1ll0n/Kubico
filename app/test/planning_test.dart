import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kubico/src/api/api_client.dart';
import 'package:kubico/src/api/models.dart';
import 'package:kubico/src/realtime/household_realtime.dart';
import 'package:kubico/src/session/session_controller.dart';
import 'package:kubico/src/session/token_store.dart';
import 'package:kubico/src/ui/meeting_screen.dart';
import 'package:kubico/src/ui/responsibilities_screen.dart';
import 'package:provider/provider.dart';

http.Response _json(Object body) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Map<String, Object?> _topic(
  String topic, {
  String? user,
  bool? alerts,
  bool relevant = true,
  String? id,
  String? title,
}) => {'topic': topic, 'id': id, 'title': title, 'userId': user, 'ownerGetsAlerts': alerts, 'isRelevant': relevant};

final _topics = {
  'topics': [
    _topic('School', user: 'dad', alerts: true),
    _topic('Health', user: 'me', alerts: false),
    _topic('Food'),
    _topic('Pets', alerts: false, relevant: false),
    _topic('Other', id: 'o1', title: 'Roupa', user: 'dad'),
  ],
  'people': [
    {'userId': 'me', 'topics': 1, 'choresDone': 12},
    {'userId': 'dad', 'topics': 2, 'choresDone': 1},
  ],
};

Map<String, Object?> _event(
  String id,
  String title, {
  List<String> people = const [],
  String? pickUp,
  String? dropOff,
}) => {
  'id': id,
  'householdId': 'h1',
  'title': title,
  'isAllDay': false,
  'startsAt': '2026-12-29T17:00:00Z',
  'endsAt': '2026-12-29T18:00:00Z',
  'conflictUserIds': <String>[],
  'participantUserIds': people,
  'dropOffUserId': dropOff,
  'pickUpUserId': pickUp,
  'updatedAt': '2026-12-01T10:00:00Z',
};

Map<String, Object?> _occurrence(String id) => {
  'eventId': id,
  'occurrenceDate': '2026-12-29',
  'startsAt': '2026-12-29T17:00:00Z',
  'endsAt': '2026-12-29T18:00:00Z',
  'conflictUserIds': <String>[],
};

final _meeting = {
  'weekOf': '2026-12-28',
  'from': '2026-12-27',
  'to': '2027-01-03',
  'remindOn': null,
  'remindAt': null,
  'done': null,
  'previous': {'weekOf': '2026-12-21', 'notes': 'Sem ecrãs ao jantar', 'finishedAt': '2026-12-20T18:00:00Z'},
  'choresDone': 14,
  'chores': [
    {
      'id': 'c1',
      'householdId': 'h1',
      'title': 'Arrumar a garagem',
      'points': 0,
      'dueDate': '2026-12-20',
      'recurrence': 'None',
      'assigneeUserId': 'dad',
      'rotationUserIds': <String>[],
      'isDone': false,
      'updatedAt': '2026-12-01T10:00:00Z',
    },
  ],
  'calendar': {
    'events': [
      _event('e1', 'Natação', people: ['kid'], dropOff: 'dad'),
      _event('e2', 'Jantar com amigos'),
    ],
    'occurrences': [_occurrence('e1'), _occurrence('e2')],
    'holidays': [
      {'date': '2027-01-01', 'name': 'Ano Novo'},
    ],
  },
  'meals': [
    for (final day in [
      '2026-12-27',
      '2026-12-28',
      '2026-12-29',
      '2026-12-31',
      '2027-01-01',
      '2027-01-02',
      '2027-01-03',
    ])
      {'date': day, 'slot': 'Dinner', 'recipeId': null, 'text': 'Sopa'},
  ],
  'payments': <Object>[],
  'responsibilities': _topics,
};

Future<List<(String, Map<String, dynamic>)>> _pump(
  WidgetTester tester,
  Widget Function(HouseholdSummary household) screen, {
  HouseholdRole role = HouseholdRole.admin,
  double width = 900,
  double textScale = 1,
}) async {
  tester.view.physicalSize = Size(width, 3000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final sent = <(String, Map<String, dynamic>)>[];
  final api = ApiClient(
    baseUrl: 'http://api',
    httpClient: MockClient((request) async {
      final path = request.url.path.replaceFirst('/api/households/h1', '');
      if (request.method == 'GET') {
        return _json(switch (path) {
          '' => {
            'id': 'h1',
            'name': 'Casa',
            'timeZoneId': 'Europe/Lisbon',
            'myRole': role.apiValue,
            'members': [
              {'userId': 'me', 'displayName': 'Mãe', 'role': 'Admin', 'color': '#4F7CAC'},
              {'userId': 'dad', 'displayName': 'Pai', 'role': 'Adult', 'color': '#81B29A'},
              {'userId': 'kid', 'displayName': 'Rita', 'role': 'Child', 'color': '#E07A5F'},
            ],
          },
          '/responsibilities/' => _topics,
          '/meeting/' => _meeting,
          _ => throw StateError(path),
        });
      }
      sent.add((
        '${request.method} $path',
        request.body.isEmpty ? {} : jsonDecode(request.body) as Map<String, dynamic>,
      ));
      return http.Response('', 204);
    }),
  );
  final session = SessionController(api: api, store: MemoryTokenStore())
    ..status = SessionStatus.signedIn
    ..user = const User(id: 'me', email: 'a@b.pt', displayName: 'Mãe');
  final household = HouseholdSummary(id: 'h1', name: 'Casa', role: role);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider<ApiClient>.value(value: api),
        ChangeNotifierProvider<SessionController>.value(value: session),
        Provider<HouseholdRealtime>(
          create: (_) => HouseholdRealtime(baseUrl: 'http://api', accessToken: () async => 'token'),
        ),
      ],
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => screen(household))),
              child: const Text('abrir'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('abrir'));
  await tester.pumpAndSettle();
  return sent;
}

void main() {
  final sunday = Clock.fixed(DateTime(2026, 12, 27, 18));

  testWidgets('quem trata do quê: vê-se a divisão, escolhe-se a pessoa e junta-se um assunto', (tester) async {
    final sent = await _pump(tester, (h) => ResponsibilitiesScreen(household: h));

    expect(find.text('1 assunto · 12 tarefas feitas em 30 dias'), findsOneWidget);
    expect(find.text('2 assuntos · 1 tarefa feita em 30 dias'), findsOneWidget);
    expect(find.text('Trata Mãe · os avisos vão também para outros adultos'), findsOneWidget);
    // Sem animais em casa, o assunto fica recolhido.
    expect(find.text('Animais'), findsNothing);
    await tester.tap(find.text('Mais assuntos'));
    await tester.pumpAndSettle();
    expect(find.text('Animais'), findsOneWidget);

    // A escola é de um adulto: a Rita não aparece.
    await tester.tap(find.text('Escola'));
    await tester.pumpAndSettle();
    expect(find.text('Rita'), findsNothing);
    await tester.tap(find.text('Mãe').last);
    await tester.pumpAndSettle();
    expect(sent.single.$1, 'PUT /responsibilities/topics/School');
    expect(sent.single.$2, {'userId': 'me'});

    // Um assunto da família muda de pessoa sem perder o nome, e pode apagar-se.
    await tester.tap(find.text('Roupa'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rita'));
    await tester.pumpAndSettle();
    expect(sent.last.$1, 'PUT /responsibilities/o1');
    expect(sent.last.$2, {'title': 'Roupa', 'userId': 'kid'});

    await tester.tap(find.text('Juntar assunto'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Férias'));
    await tester.pump();
    await tester.tap(find.text('Juntar'));
    await tester.pumpAndSettle();
    expect(sent.last.$1, 'POST /responsibilities/');
    expect(sent.last.$2, containsPair('title', 'Férias'));
  });

  testWidgets('uma criança vê quem trata do quê, mas não muda', (tester) async {
    await _pump(tester, (h) => ResponsibilitiesScreen(household: h), role: HouseholdRole.child);
    expect(find.text('Juntar assunto'), findsNothing);
    expect(find.text('Escolher'), findsNothing);
    await tester.tap(find.text('Escola'));
    await tester.pumpAndSettle();
    expect(find.text('Ninguém em especial'), findsNothing);
  });

  testWidgets('a reunião percorre os passos e guarda o que ficou combinado', (tester) async {
    await withClock(sunday, () async {
      final sent = await _pump(tester, (h) => MeetingScreen(household: h));
      expect(find.text('O que ficou'), findsOneWidget);
      expect(find.text('Sem ecrãs ao jantar'), findsOneWidget);
      expect(find.text('Arrumar a garagem'), findsOneWidget);

      Future<void> next(String title) async {
        await tester.tap(find.text('Seguinte'));
        await tester.pumpAndSettle();
        expect(find.text(title), findsOneWidget);
      }

      await next('A semana que vem');
      expect(find.textContaining('Jantar com amigos'), findsOneWidget);
      expect(find.textContaining('Ano Novo'), findsOneWidget);
      await next('Quem leva e quem vai buscar');
      expect(find.text('Natação'), findsOneWidget);
      expect(find.textContaining('falta quem vá buscar'), findsOneWidget);
      expect(find.text('Jantar com amigos'), findsNothing);
      await next('O que se come');
      expect(find.text('Quarta-feira, 30 de dezembro'), findsOneWidget);
      expect(find.text('Terça-feira, 29 de dezembro'), findsNothing);
      await next('Contas a pagar');
      expect(find.text('Não há contas para esta semana.'), findsOneWidget);
      await next('Quem trata do quê');
      await next('O que fica combinado');

      await tester.tap(find.text('Lembrar todas as semanas'));
      await tester.pumpAndSettle();
      expect(sent.last.$1, 'PUT /meeting/reminder');
      expect(sent.last.$2, {'day': 'Sunday', 'at': '18:00:00'});

      await tester.enterText(find.byType(TextField), 'Jantar às 20h');
      await tester.tap(find.text('Acabar a reunião'));
      await tester.pumpAndSettle();
      expect(sent.last.$1, 'PUT /meeting/');
      expect(sent.last.$2, {'weekOf': '2026-12-28', 'notes': 'Jantar às 20h'});
      expect(find.byType(MeetingScreen), findsNothing);
      expect(find.text('Reunião feita. Boa semana!'), findsOneWidget);
    });
  });

  testWidgets('com letra a 200 % num telemóvel estreito, os dois ecrãs não rebentam', (tester) async {
    await withClock(sunday, () async {
      await _pump(tester, (h) => MeetingScreen(household: h), width: 360, textScale: 2);
      for (var i = 0; i < 6; i++) {
        await tester.tap(find.text('Seguinte'));
        await tester.pumpAndSettle();
      }
      expect(find.text('Acabar a reunião'), findsOneWidget);
    });
    await tester.pumpWidget(const SizedBox());
    await _pump(tester, (h) => ResponsibilitiesScreen(household: h), width: 360, textScale: 2);
    expect(tester.takeException(), isNull);
  });

  test('o dia do lembrete vai e volta (domingo é 7 na app)', () {
    for (var day = 1; day <= 7; day++) {
      final meeting = WeeklyMeeting.fromJson({
        'weekOf': '2026-12-28',
        'from': '2026-12-27',
        'to': '2027-01-03',
        'remindOn': WeeklyMeeting.weekdayToApi(day),
        'remindAt': '18:30:00',
      });
      expect(meeting.reminder, (weekday: day, hour: 18, minute: 30));
    }
  });
}
