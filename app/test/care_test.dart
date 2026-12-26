import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kubico/src/api/api_client.dart';
import 'package:kubico/src/api/models.dart';
import 'package:kubico/src/offline/response_cache.dart';
import 'package:kubico/src/realtime/household_realtime.dart';
import 'package:kubico/src/session/session_controller.dart';
import 'package:kubico/src/session/token_store.dart';
import 'package:kubico/src/ui/care_screen.dart';
import 'package:kubico/src/ui/outside_calendars_screen.dart';
import 'package:provider/provider.dart';

String _at(int day, int hour) => DateTime(2026, 11, day, hour).toUtc().toIso8601String();

Map<String, Object?> _stay({bool open = true, String? who = 'gran', String name = 'Avó'}) => {
  'id': 's1',
  'caregiverUserId': who,
  'caregiverName': name,
  'startsAt': _at(14, 18),
  'endsAt': _at(14, 23),
  'childIds': ['kid'],
  'notes': open ? 'Há sopa no frigorífico' : null,
  'isOpen': open,
};

final _info = {
  'address': 'Rua das Flores 1',
  'house': 'Alarme 4711',
  'contacts': [
    {'name': 'Vizinha Ana', 'phone': '912 000 000'},
  ],
  'children': [
    {'userId': 'kid', 'text': 'Deita-se às 21h'},
  ],
};

final _sheet = {
  'stay': _stay(),
  'info': {..._info, 'children': null},
  'children': [
    {
      'userId': 'kid',
      'name': 'Rita',
      'notes': 'Deita-se às 21h',
      'health': {'allergies': 'Amendoim', 'doctor': 'Dra. Sousa', 'doctorPhone': '210 000 000'},
      'medications': [
        {
          'id': 'm1',
          'userId': 'kid',
          'name': 'Xarope',
          'dose': '5 ml',
          'times': ['20:00'],
          'startDate': '2026-11-01',
          'endDate': null,
          'notes': null,
          'updatedAt': '2026-11-01T10:00:00Z',
        },
      ],
      'school': 'EB1',
      'schoolPhone': null,
      'routines': [
        {
          'title': 'Rotina da noite',
          'timeOfDay': 'Evening',
          'steps': ['Dentes', 'Pijama'],
          'notes': null,
          'dueDate': null,
        },
      ],
    },
    {'userId': 'tom', 'name': 'Tomás', 'health': null},
  ],
  'days': [
    {
      'date': '2026-11-14',
      'events': [
        {
          'title': 'Natação',
          'location': 'Piscina',
          'startsAt': _at(14, 18),
          'endsAt': _at(14, 19),
          'userIds': ['kid'],
          'pickUpUserId': 'gran',
        },
      ],
      'school': <Object>[],
      'doses': [
        {
          'medicationId': 'm1',
          'userId': 'kid',
          'name': 'Xarope',
          'dose': '5 ml',
          'date': '2026-11-14',
          'time': '20:00',
          'takenAt': null,
          'takenByUserId': null,
        },
      ],
      'meals': [
        {'slot': 'Dinner', 'text': 'Sopa e peixe'},
      ],
    },
  ],
};

final _calendars = [
  {
    'id': 'o1',
    'name': 'Escola',
    'memberUserId': 'kid',
    'visibility': 'Household',
    'canEdit': true,
    'canHide': false,
    'readAt': _at(14, 9),
    'failingSince': null,
    'unsupported': 0,
  },
  {
    'id': 'o2',
    'name': 'Clube',
    'memberUserId': null,
    'visibility': 'Household',
    'canEdit': true,
    'canHide': true,
    'readAt': _at(13, 9),
    'failingSince': _at(13, 12),
    'unsupported': 1,
  },
];

typedef _Sent = List<(String, Map<String, dynamic>)>;

Future<_Sent> _pump(
  WidgetTester tester,
  Widget Function(HouseholdSummary household) screen, {
  HouseholdRole role = HouseholdRole.admin,
  Map<String, Object?>? stay,
  double width = 390,
  double textScale = 1,
  int failWith = 0,
}) async {
  tester.view.physicalSize = Size(width, 4000);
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
              {'userId': 'gran', 'displayName': 'Avó', 'role': 'Guest', 'color': '#81B29A', 'accessUntil': _at(14, 23)},
              {'userId': 'kid', 'displayName': 'Rita', 'role': 'Child', 'color': '#E07A5F'},
            ],
          },
          '/care' => {
            'info': role.canManageContent ? _info : null,
            'stays': [stay ?? _stay()],
          },
          '/care/stays/s1/sheet' => _sheet,
          '/outside-calendars' => _calendars,
          _ => throw StateError(path),
        });
      }
      sent.add((
        '${request.method} $path',
        request.body.isEmpty ? {} : jsonDecode(request.body) as Map<String, dynamic>,
      ));
      if (failWith > 0) return json({'title': 'Não consegui ler esse calendário.'}, failWith);
      if (path.endsWith('/invite')) {
        return json({'code': 'ABCD2345', 'role': 'Guest', 'expiresAt': _at(14, 23), 'maxUses': 1, 'usedCount': 0});
      }
      return http.Response('', 204);
    }),
  );
  final session = SessionController(api: api, store: MemoryTokenStore())
    ..status = SessionStatus.signedIn
    ..user = const User(id: 'me', email: 'a@b.pt', displayName: 'Mãe');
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
        home: screen(HouseholdSummary(id: 'h1', name: 'Casa', role: role)),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return sent;
}

void main() {
  final evening = Clock.fixed(DateTime(2026, 11, 14, 19));

  testWidgets('a folha mostra a quem ligar, as alergias e o dia, e marca-se a toma', (tester) async {
    await withClock(evening, () async {
      final sent = await _pump(
        tester,
        (h) => CareSheetScreen(household: h, stayId: 's1'),
        role: HouseholdRole.guest,
      );

      expect(find.text('Avó fica com: Rita e Tomás'), findsOneWidget);
      expect(find.text('112'), findsOneWidget);
      expect(find.text('912 000 000'), findsOneWidget);
      expect(find.text('Alergias: Amendoim'), findsOneWidget);
      expect(find.textContaining('Não está nada escrito'), findsOneWidget, reason: 'o Tomás não tem ficha');
      expect(find.text('Dentes, Pijama'), findsOneWidget);
      expect(find.text('18:00–19:00 · Natação'), findsOneWidget);
      expect(find.text('Rita · vai buscar Avó · Piscina'), findsOneWidget);
      expect(find.text('Jantar: Sopa e peixe'), findsOneWidget);
      // Quem fica não a manda para fora.
      expect(find.byTooltip('Copiar como texto'), findsNothing);

      await tester.tap(find.byType(Checkbox));
      await tester.pumpAndSettle();
      expect(sent.single.$1, 'PUT /health/medications/m1/doses/2026-11-14/20:00');
    });
  });

  testWidgets('um adulto copia a folha em texto, depois de confirmar', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    await withClock(evening, () async {
      await _pump(tester, (h) => CareSheetScreen(household: h, stayId: 's1'));
      await tester.tap(find.byTooltip('Copiar como texto'));
      await tester.pumpAndSettle();
      expect(copied, isNull);
      await tester.tap(find.text('Copiar'));
      await tester.pumpAndSettle();
    });
    for (final expected in ['Vizinha Ana: 912 000 000', 'Alergias: Amendoim', '20:00 · Rita: Xarope (5 ml)', '4711']) {
      expect(copied, contains(expected));
    }
  });

  testWidgets('marcar quem fica: outra pessoa, com nome, e o fim segue o início', (tester) async {
    await withClock(evening, () async {
      final sent = await _pump(tester, (h) => CareScreen(household: h));
      await tester.tap(find.text('Marcar quem fica'));
      await tester.pumpAndSettle();
      final save = find.widgetWithText(TextButton, 'Guardar');
      expect(tester.widget<TextButton>(save).onPressed, isNull);
      await tester.enterText(find.widgetWithText(TextField, 'Nome'), 'Joana');
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pumpAndSettle();

      final (path, body) = sent.single;
      expect(path, 'POST /care/stays');
      expect((body['caregiverName'], body['caregiverUserId']), ('Joana', null));
      expect(body['childIds'], ['kid']);
      expect(DateTime.parse(body['startsAt'] as String).toLocal(), DateTime(2026, 11, 14, 20));
      expect(DateTime.parse(body['endsAt'] as String).toLocal(), DateTime(2026, 11, 15));
    });
  });

  testWidgets('quem não está na casa convida-se, e o convite diz quando acaba', (tester) async {
    await withClock(evening, () async {
      final sent = await _pump(
        tester,
        (h) => CareScreen(household: h),
        stay: _stay(who: null, name: 'Joana'),
      );
      expect(find.textContaining('sem acesso à app'), findsOneWidget);
      await tester.tap(find.text('Convidar'));
      await tester.pumpAndSettle();
      expect(sent.single.$1, 'POST /care/stays/s1/invite');
      expect(find.text('ABCD2345'), findsOneWidget);
      expect(find.textContaining('14/11 às 23:00'), findsWidgets);
    });
  });

  testWidgets('quem fica vê só a sua marcação, e antes da véspera ainda não abre a folha', (tester) async {
    await withClock(Clock.fixed(DateTime(2026, 11, 10)), () async {
      await _pump(
        tester,
        (h) => CareScreen(household: h),
        role: HouseholdRole.guest,
        stay: _stay(open: false),
      );
      expect(find.text('Ficas com: Rita'), findsOneWidget);
      expect(find.text('Ver a folha'), findsNothing);
      expect(find.text('Marcar quem fica'), findsNothing);
      expect(find.text('O que é bom saber'), findsNothing);
      expect(find.byTooltip('Opções'), findsNothing);
    });
  });

  testWidgets('calendários de fora: um que falha avisa, e junta-se outro pelo endereço', (tester) async {
    final sent = await _pump(tester, (h) => OutsideCalendarsScreen(household: h));
    expect(find.textContaining('Não se consegue ler desde 13/11 12:00'), findsOneWidget);
    expect(find.textContaining('Um evento repete-se'), findsOneWidget);

    await tester.tap(find.text('Juntar calendário'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Nome (por exemplo, Escola)'), 'Coro');
    await tester.enterText(find.widgetWithText(TextField, 'Endereço do calendário'), ' webcal://coro.pt/a.ics ');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Juntar'));
    await tester.pumpAndSettle();
    final (path, body) = sent.single;
    expect(path, 'POST /outside-calendars');
    expect((body['name'], body['url'], body['visibility']), ('Coro', 'webcal://coro.pt/a.ics', 'Household'));
  });

  testWidgets('calendários de fora: um endereço que não se lê diz-se ali, sem perder o que se escreveu', (
    tester,
  ) async {
    await _pump(tester, (h) => OutsideCalendarsScreen(household: h), failWith: 422);
    await tester.tap(find.text('Juntar calendário'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Nome (por exemplo, Escola)'), 'Coro');
    await tester.enterText(find.widgetWithText(TextField, 'Endereço do calendário'), 'https://coro.pt/');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Juntar'));
    await tester.pumpAndSettle();
    expect(find.text('Não consegui ler esse calendário.'), findsOneWidget);
    expect(find.text('Coro'), findsOneWidget);
  });

  testWidgets('tudo cabe com letra a 200 % num telemóvel', (tester) async {
    await withClock(evening, () async {
      await _pump(tester, (h) => CareSheetScreen(household: h, stayId: 's1'), textScale: 2);
      expect(tester.takeException(), isNull);
      await _pump(tester, (h) => CareScreen(household: h), textScale: 2);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Marcar quem fica'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.byType(CloseButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mudar').last);
      await tester.pumpAndSettle();
      expect(find.text('A quem ligar primeiro'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('juntar um calendário cabe com letra a 200 %', (tester) async {
    await withClock(evening, () async {
      await _pump(tester, (h) => OutsideCalendarsScreen(household: h), textScale: 2);
      await tester.tap(find.text('Juntar calendário'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  test('a folha nunca fica guardada no aparelho', () {
    expect(ResponseCache.isCacheable('/api/households/h1/care'), isFalse);
    expect(ResponseCache.isCacheable('/api/households/h1/care/stays/s1/sheet'), isFalse);
    expect(ResponseCache.isCacheable('/api/households/h1/today'), isTrue);
  });

  test('o que vem de fora aparece em cada dia que ocupa', () {
    final range = CalendarRange.fromJson({
      'events': <Object>[],
      'occurrences': <Object>[],
      'holidays': <Object>[],
      'outside': [
        {'title': 'Visita', 'startDate': '2026-11-14', 'endDate': '2026-11-15', 'calendar': 'Escola'},
        {'title': 'Treino', 'startsAt': _at(14, 18), 'endsAt': _at(14, 19), 'userId': 'kid'},
      ],
    });
    expect([for (final o in range.outsideOn(DateTime(2026, 11, 14))) o.title], ['Visita', 'Treino']);
    expect([for (final o in range.outsideOn(DateTime(2026, 11, 15))) o.title], ['Visita']);
    expect(range.outsideOn(DateTime(2026, 11, 16)), isEmpty);
  });
}
