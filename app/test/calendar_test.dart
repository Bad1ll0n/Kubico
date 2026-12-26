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
import 'package:kubico/src/storage/key_value_store.dart';
import 'package:kubico/src/ui/calendar_people.dart';
import 'package:kubico/src/ui/calendar_view.dart';
import 'package:kubico/src/ui/calendar_week_grid.dart';
import 'package:provider/provider.dart';

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

/// Instante UTC de uma hora local, para os testes não dependerem do fuso da máquina.
String _at(int month, int day, int hour, [int minute = 0]) =>
    DateTime(2026, month, day, hour, minute).toUtc().toIso8601String();

const _household = {
  'id': 'h1',
  'name': 'Casa',
  'timeZoneId': 'Europe/Lisbon',
  'myRole': 'Adult',
  'members': [
    {'userId': 'mom', 'displayName': 'Mãe', 'role': 'Admin', 'color': '#4F7CAC'},
    {'userId': 'dad', 'displayName': 'Pai', 'role': 'Adult', 'color': '#81B29A'},
    {'userId': 'kid', 'displayName': 'Rita', 'role': 'Child', 'color': '#E07A5F'},
  ],
};

final _football = {
  'id': 'e1',
  'householdId': 'h1',
  'title': 'Futebol',
  'notes': null,
  'location': null,
  'isAllDay': false,
  'startsAt': _at(11, 10, 10),
  'endsAt': _at(11, 10, 11, 30),
  'startDate': null,
  'endDate': null,
  'recurrence': 'FREQ=WEEKLY;BYDAY=TU',
  'participantUserIds': ['kid'],
  'dropOffUserId': 'mom',
  'pickUpUserId': 'dad',
  'updatedAt': '2026-10-15T10:00:00Z',
};

final _holidays = {
  'id': 'e2',
  'householdId': 'h1',
  'title': 'Férias',
  'notes': null,
  'location': 'Algarve',
  'isAllDay': true,
  'startsAt': null,
  'endsAt': null,
  'startDate': '2026-11-12',
  'endDate': '2026-11-13',
  'recurrence': null,
  'participantUserIds': <String>[],
  'dropOffUserId': null,
  'pickUpUserId': null,
  'updatedAt': '2026-10-15T10:00:00Z',
};

final _dentist = {
  'id': 'e3',
  'householdId': 'h1',
  'title': 'Dentista',
  'notes': null,
  'location': null,
  'isAllDay': false,
  'startsAt': _at(11, 10, 9),
  'endsAt': _at(11, 10, 10),
  'startDate': null,
  'endDate': null,
  'recurrence': null,
  'participantUserIds': ['kid'],
  'dropOffUserId': null,
  'pickUpUserId': null,
  'updatedAt': '2026-10-15T11:00:00Z',
};

final _dentistOccurrence = {
  'eventId': 'e3',
  'occurrenceDate': '2026-11-10',
  'startsAt': _at(11, 10, 9),
  'endsAt': _at(11, 10, 10),
  'startDate': null,
  'endDate': null,
  'conflictUserIds': ['kid'],
};

Map<String, dynamic> _calendar({required bool withDentist}) => {
  'events': [_football, _holidays, if (withDentist) _dentist],
  'occurrences': [
    {
      'eventId': 'e1',
      'occurrenceDate': '2026-11-10',
      'startsAt': _at(11, 10, 10),
      'endsAt': _at(11, 10, 11, 30),
      'startDate': null,
      'endDate': null,
      'conflictUserIds': ['mom'],
    },
    {
      'eventId': 'e2',
      'occurrenceDate': '2026-11-12',
      'startsAt': null,
      'endsAt': null,
      'startDate': '2026-11-12',
      'endDate': '2026-11-13',
      'conflictUserIds': <String>[],
    },
    if (withDentist) _dentistOccurrence,
  ],
  'holidays': [
    {'date': '2026-11-01', 'name': 'Todos os Santos'},
    {'date': '2026-12-01', 'name': 'Restauração da Independência'},
  ],
};

/// API falsa com três membros, um treino de futebol com boleias e um conflito, e uns dias de férias.
class _FakeApi {
  /// Os pagamentos que vencem no intervalo (fase 5E).
  List<Map<String, dynamic>> payments = [];
  List<Map<String, dynamic>> outside = [];

  /// As tarefas com prazo, quem está fora e os lembretes escolhidos por quem pergunta (fase 5G).
  List<Map<String, dynamic>> chores = [];
  List<Map<String, dynamic>> absences = [];
  Map<String, List<int>> myReminders = {};
  final reminderChanges = <(String, Object?)>[];

  /// Os eventos mudados por inteiro (PUT) e as procuras de horas livres.
  final puts = <Map<String, dynamic>>[];
  final searches = <Map<String, dynamic>>[];

  final ranges = <String>[];
  final posts = <Map<String, dynamic>>[];

  /// Alterações a ocorrências: "PUT /caminho?scope=..." ou "DELETE /caminho?scope=...".
  final occurrenceChanges = <String>[];

  /// Eventos (com a sua ocorrência) além dos de sempre.
  final extra = <(Map<String, dynamic>, Map<String, dynamic>)>[];
  var feedIncludesPrivate = false;

  /// Quantos endereços de subscrição já foram gerados.
  var feeds = 1;

  late final client = MockClient((request) async {
    final path = request.url.path;
    if (path == '/api/households/h1') return _json(_household);
    if (path == '/api/households/h1/calendar-feed') {
      if (request.method == 'PUT') {
        feedIncludesPrivate = (jsonDecode(request.body) as Map<String, dynamic>)['includesPrivate'] as bool;
        return http.Response('', 204);
      }
      if (request.method == 'DELETE') {
        feeds++;
        return http.Response('', 204);
      }
      final url = 'https://api.kubico.test/api/calendar-feeds/segredo-$feeds.ics';
      return _json({
        'url': url,
        'webcalUrl': url.replaceFirst('https', 'webcal'),
        'includesPrivate': feedIncludesPrivate,
      });
    }
    if (path == '/api/households/h1/calendar-sync') {
      return _json({
        'canConnect': false,
        'providers': [
          {'provider': 'Google', 'available': true},
          {'provider': 'Microsoft', 'available': false},
        ],
        'connections': <Object>[],
      });
    }
    if (path.contains('/occurrences/')) {
      occurrenceChanges.add('${request.method} $path?${request.url.query}');
      if (request.method == 'DELETE') return http.Response('', 204);
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      return _json({..._football, 'id': 'e9', 'title': body['title'], 'seriesId': 'e1', 'recurrence': null}, 201);
    }
    if (path.endsWith('/my-reminder')) {
      reminderChanges.add((path.split('/')[5], (jsonDecode(request.body) as Map<String, dynamic>)['minutes']));
      return http.Response('', 204);
    }
    if (path.endsWith('/free-slots')) {
      searches.add(jsonDecode(request.body) as Map<String, dynamic>);
      return _json([
        {'startsAt': _at(11, 12, 18, 15), 'freeUntil': _at(11, 12, 20)},
      ]);
    }
    if (path.startsWith('/api/households/h1/events/') && request.method == 'PUT') {
      puts.add(jsonDecode(request.body) as Map<String, dynamic>);
      return _json({..._dentist, 'id': path.split('/').last});
    }
    if (path == '/api/households/h1/events' && request.method == 'POST') {
      posts.add(jsonDecode(request.body) as Map<String, dynamic>);
      return _json(_dentist, 201);
    }
    if (path == '/api/households/h1/events') {
      ranges.add(request.url.query);
      final calendar = _calendar(withDentist: posts.isNotEmpty);
      return _json({
        ...calendar,
        'events': [...calendar['events'] as List, for (final (event, _) in extra) event],
        'occurrences': [...calendar['occurrences'] as List, for (final (_, occurrence) in extra) occurrence],
        'payments': payments,
        'outside': outside,
        'chores': chores,
        'absences': absences,
        'myReminders': myReminders,
      });
    }
    return http.Response('', 404);
  });
}

Future<HouseholdRealtime> _pump(
  WidgetTester tester,
  _FakeApi api,
  HouseholdRole role, {
  double textScale = 1,
  Size size = const Size(1000, 2000),
  String? me,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final client = ApiClient(baseUrl: 'http://api', httpClient: api.client)..accessToken = 't';
  final session = SessionController(api: client, store: MemoryTokenStore());
  final realtime = HouseholdRealtime(baseUrl: 'http://api', accessToken: () => 't');
  if (me != null) session.user = User(id: me, email: null, displayName: me);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider.value(value: client),
        ChangeNotifierProvider.value(value: session),
        Provider.value(value: realtime),
      ],
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: CalendarView(
          household: HouseholdSummary(id: 'h1', name: 'Casa', role: role),
          initialDate: DateTime(2026, 11, 10),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return realtime;
}

void main() {
  group('vistas', () {
    test('o mês mostra seis semanas, a começar à segunda-feira', () {
      final (first, last) = visibleRange(CalendarMode.month, DateTime(2026, 10, 15));
      expect(first, DateTime(2026, 9, 28));
      expect(last, DateTime(2026, 11, 8));

      final (february, _) = visibleRange(CalendarMode.month, DateTime(2027, 2, 20));
      expect(february, DateTime(2027, 2, 1));
    });

    test('a semana vai de segunda a domingo', () {
      final (monday, sunday) = visibleRange(CalendarMode.week, DateTime(2026, 10, 18));
      expect(monday, DateTime(2026, 10, 12));
      expect(sunday, DateTime(2026, 10, 18));
    });

    test('avançar um mês a partir de dia 31 não salta meses', () {
      expect(shiftFocus(CalendarMode.month, DateTime(2026, 1, 31), 1), DateTime(2026, 2));
      expect(shiftFocus(CalendarMode.week, DateTime(2026, 10, 30), -1), DateTime(2026, 10, 23));
    });

    test('títulos em português', () {
      expect(rangeTitle(CalendarMode.month, DateTime(2026, 11, 10)), 'Novembro de 2026');
      expect(rangeTitle(CalendarMode.week, DateTime(2026, 11, 12)), '9 – 15 de novembro');
      expect(rangeTitle(CalendarMode.week, DateTime(2026, 10, 30)), '26 de outubro – 1 de novembro');
      expect(rangeTitle(CalendarMode.day, DateTime(2026, 11, 10)), 'Terça-feira, 10 de novembro');
    });
  });

  group('Recurrence', () {
    test('lê e escreve a RRULE da API', () {
      final rule = Recurrence.parse('FREQ=WEEKLY;BYDAY=TU,TH;UNTIL=20261231')!;

      expect(rule.frequency, RecurrenceFrequency.weekly);
      expect(rule.weekdays, [DateTime.tuesday, DateTime.thursday]);
      expect(rule.until, DateTime(2026, 12, 31));
      expect(rule.toRule(), 'FREQ=WEEKLY;BYDAY=TU,TH;UNTIL=20261231');
      expect(describeRecurrence(rule), 'Todas as semanas (ter, qui) até 31/12/2026');
    });

    test('mantém o intervalo e o número de vezes', () {
      final rule = Recurrence.parse('FREQ=MONTHLY;INTERVAL=2;COUNT=5')!;

      expect(rule.toRule(), 'FREQ=MONTHLY;INTERVAL=2;COUNT=5');
      expect(describeRecurrence(rule), 'De 2 em 2 meses, 5 vezes');
    });

    test('sem regra, ou com uma frequência desconhecida, não há repetição', () {
      expect(Recurrence.parse(null), isNull);
      expect(Recurrence.parse('FREQ=HOURLY'), isNull);
    });
  });

  test('eventos de dia inteiro enviam dias; os outros, instantes UTC', () {
    final allDay = CalendarEventDraft(
      title: 'Férias',
      start: DateTime(2026, 8, 1),
      end: DateTime(2026, 8, 15),
      isAllDay: true,
    );
    final timed = CalendarEventDraft(
      title: 'Natação',
      location: 'Piscina municipal',
      start: DateTime(2026, 11, 10, 18),
      end: DateTime(2026, 11, 10, 19),
    );

    final allDayJson = allDay.toJson();
    final timedJson = timed.toJson();
    expect((allDayJson['startDate'], allDayJson['endDate']), ('2026-08-01', '2026-08-15'));
    expect(allDayJson.containsKey('startsAt'), isFalse);
    expect(timedJson['startsAt'], DateTime(2026, 11, 10, 18).toUtc().toIso8601String());
    expect(timedJson.containsKey('startDate'), isFalse);
  });

  test('uma ocorrência aparece em todos os dias que ocupa', () {
    final trip = CalendarOccurrence(
      eventId: 'e1',
      occurrenceDate: DateTime(2026, 11, 12),
      startsAt: null,
      endsAt: null,
      startDate: DateTime(2026, 11, 12),
      endDate: DateTime(2026, 11, 13),
      conflictUserIds: const [],
    );
    final party = CalendarOccurrence(
      eventId: 'e2',
      occurrenceDate: DateTime(2026, 11, 10),
      startsAt: DateTime(2026, 11, 10, 23),
      endsAt: DateTime(2026, 11, 11, 1),
      startDate: null,
      endDate: null,
      conflictUserIds: const [],
    );

    expect([11, 12, 13, 14].map((d) => trip.occursOn(DateTime(2026, 11, d))), [false, true, true, false]);
    expect([10, 11, 12].map((d) => party.occursOn(DateTime(2026, 11, d))), [true, true, false]);
  });

  testWidgets('um pagamento aparece no dia em que vence; o que é só meu não se vê no calendário da casa', (
    tester,
  ) async {
    Map<String, dynamic> due(String name, {bool personal = false, String? responsible}) => {
      'paymentId': name,
      'name': name,
      'dueDate': '2026-11-11',
      'amountCents': 6100,
      'state': 'Paid',
      'isPersonal': personal,
      'responsibleUserId': responsible,
    };
    final api = _FakeApi()..payments = [due('Luz'), due('Ginásio', personal: true), due('Seguro', responsible: 'mom')];
    await _pump(tester, api, HouseholdRole.adult, me: 'dad');
    await tester.tap(find.text('11').first);
    await tester.pumpAndSettle();
    expect(find.text('Luz'), findsOneWidget);
    expect(find.text('Pago · 61,00 €'), findsNWidgets(2));
    expect(find.text('Ginásio'), findsOneWidget);
    expect(find.text('Seguro'), findsNothing);

    await tester.tap(find.text('Casa'));
    await tester.pumpAndSettle();
    expect(find.text('Luz'), findsOneWidget);
    expect(find.text('Seguro'), findsOneWidget);
    expect(find.text('Ginásio'), findsNothing);
  });

  testWidgets('os calendários de fora aparecem no mês, no dia e na semana, conforme quem se escolhe', (tester) async {
    final api = _FakeApi()
      ..outside = [
        {
          'title': 'Visita de estudo',
          'startsAt': _at(11, 11, 9),
          'endsAt': _at(11, 11, 12),
          'location': 'Museu',
          'userId': 'kid',
          'calendar': 'Escola',
        },
        {'title': 'Feira', 'startDate': '2026-11-11', 'endDate': '2026-11-11', 'calendar': 'Junta'},
        {
          'title': 'Turno',
          'startsAt': _at(11, 11, 14),
          'endsAt': _at(11, 11, 22),
          'userId': 'dad',
          'calendar': 'Trabalho',
        },
      ];
    await CalendarPeople.choose('dad', (personId: 'dad', wholeHouse: true));
    await _pump(tester, api, HouseholdRole.adult, me: 'dad');
    await tester.tap(find.text('11').first);
    await tester.pumpAndSettle();
    expect(find.text('Turno'), findsOneWidget);
    expect(find.text('Visita de estudo'), findsNothing, reason: 'em "Eu" só o que me diz respeito');

    await tester.tap(find.text('Casa'));
    await tester.pumpAndSettle();
    expect(find.text('Visita de estudo'), findsOneWidget);
    expect(find.text('09:00–12:00 · Rita · Museu · Escola'), findsOneWidget);
    expect(find.text('Dia todo · Junta'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('11 de novembro.*Feira')), findsWidgets);

    await tester.tap(find.text('Semana'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Feira'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('mostra boleias, conflitos e feriados; os convidados só veem', (tester) async {
    final api = _FakeApi();
    await _pump(tester, api, HouseholdRole.guest);

    expect(api.ranges, ['from=2026-10-26&to=2026-12-06']);
    expect(find.text('Novembro de 2026'), findsOneWidget);
    expect(find.text('Terça-feira, 10 de novembro'), findsOneWidget);
    expect(find.text('Futebol'), findsOneWidget);
    expect(find.textContaining('Leva: Mãe · Vai buscar: Pai'), findsOneWidget);
    expect(find.text('Mãe tem outro compromisso a essa hora'), findsOneWidget, reason: 'o conflito vê-se sem tooltip');
    expect(find.text('Novo evento'), findsNothing, reason: 'os convidados não criam eventos');

    await tester.tap(find.byKey(ValueKey(DateTime(2026, 11, 1))));
    await tester.pumpAndSettle();
    expect(find.text('Domingo, 1 de novembro · Todos os Santos'), findsOneWidget);

    await tester.tap(find.byKey(ValueKey(DateTime(2026, 11, 12))));
    await tester.pumpAndSettle();
    expect(find.text('Férias'), findsOneWidget);
    expect(find.text('Futebol'), findsNothing);

    await tester.tap(find.text('Semana'));
    await tester.pumpAndSettle();
    expect(api.ranges.last, 'from=2026-11-09&to=2026-11-15');
    expect(find.text('9 – 15 de novembro'), findsOneWidget);
    expect(find.text('Futebol'), findsOneWidget);
    expect(find.text('Férias'), findsNWidgets(2));
  });

  test('"todos os eventos" muda a série com o mesmo desvio que a ocorrência editada', () {
    final series = CalendarEvent.fromJson(_football);
    final occurrence = CalendarOccurrence(
      eventId: 'e1',
      occurrenceDate: DateTime(2026, 11, 24),
      startsAt: DateTime(2026, 11, 24, 10),
      endsAt: DateTime(2026, 11, 24, 11, 30),
      startDate: null,
      endDate: null,
      conflictUserIds: const [],
    );
    final edited = CalendarEventDraft(
      title: 'Futebol',
      start: DateTime(2026, 11, 24, 11),
      end: DateTime(2026, 11, 24, 13),
      recurrence: 'FREQ=WEEKLY;BYDAY=TU',
    );

    final moved = draftForSeries(edited, series, occurrence);

    expect(moved.start, DateTime(2026, 11, 10, 11), reason: 'uma hora mais tarde, a partir do primeiro dia da série');
    expect(moved.end, DateTime(2026, 11, 10, 13));
    expect(moved.recurrence, 'FREQ=WEEKLY;BYDAY=TU');
  });

  testWidgets('num evento que se repete, alterar pergunta se é só este, os seguintes ou todos', (tester) async {
    final api = _FakeApi();
    await _pump(tester, api, HouseholdRole.adult);

    await tester.tap(find.text('Futebol'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'O que é?'), 'Futebol (jogo fora)');
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();
    expect(find.text('Alterar evento que se repete'), findsOneWidget);

    await tester.tap(find.text('Só este evento'));
    await tester.pumpAndSettle();
    expect(api.occurrenceChanges, ['PUT /api/households/h1/events/e1/occurrences/2026-11-10?scope=this']);

    await tester.tap(find.text('Futebol'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apagar'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Este e os seguintes'));
    await tester.pumpAndSettle();
    expect(api.occurrenceChanges.last, 'DELETE /api/households/h1/events/e1/occurrences/2026-11-10?scope=following');
  });

  testWidgets('as crianças não têm endereço para subscrever o calendário fora da app', (tester) async {
    await _pump(tester, _FakeApi(), HouseholdRole.child);

    expect(find.byTooltip('Outros calendários'), findsNothing);
  });

  testWidgets('os outros membros veem o endereço para subscrever noutros calendários e podem trocá-lo', (tester) async {
    final api = _FakeApi();
    await _pump(tester, api, HouseholdRole.guest);

    await tester.tap(find.byTooltip('Outros calendários'));
    await tester.pumpAndSettle();
    expect(find.text('Juntar o da escola, do clube…'), findsOneWidget);
    await tester.tap(find.text('Ver este noutra app'));
    await tester.pumpAndSettle();
    expect(find.text('https://api.kubico.test/api/calendar-feeds/segredo-1.ics'), findsOneWidget);

    await tester.tap(find.text('Gerar novo endereço'));
    await tester.pumpAndSettle();
    expect(find.text('https://api.kubico.test/api/calendar-feeds/segredo-2.ics'), findsOneWidget);
    expect(find.text('https://api.kubico.test/api/calendar-feeds/segredo-1.ics'), findsNothing);

    // Os eventos só da pessoa não vão no endereço, a não ser que ela queira.
    await tester.tap(find.text('Levar também os eventos que são só meus'));
    await tester.pumpAndSettle();
    expect(api.feedIncludesPrivate, isTrue);
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isTrue);

    // Daqui também se chega às contas ligadas (nos dois sentidos).
    await tester.tap(find.text('Ligar ao Google Calendar, ao Outlook ou ao iCloud'));
    await tester.pumpAndSettle();
    expect(find.text('Google Calendar, Outlook e iCloud'), findsOneWidget);
    expect(find.text('Só os adultos da casa podem ligar contas.'), findsOneWidget);
  });

  group('eventos privados (fase 5F)', () {
    Map<String, dynamic> event(String id, {required String owner, required String visibility, bool redacted = false}) =>
        {
          ..._dentist,
          'id': id,
          'title': redacted ? 'Ocupado' : 'Consulta',
          'participantUserIds': [owner],
          'visibility': visibility,
          'ownerUserId': owner,
          if (redacted) 'isRedacted': true,
        };
    Map<String, dynamic> occurrence(String id) => {
      ..._dentistOccurrence,
      'eventId': id,
      'conflictUserIds': <String>[],
      'startsAt': _at(11, 10, 14),
      'endsAt': _at(11, 10, 15),
    };

    Future<void> choose(WidgetTester tester, String option) async {
      await tester.tap(find.byType(DropdownButtonFormField<EventVisibility>));
      await tester.pumpAndSettle();
      await tester.tap(find.text(option).last);
      await tester.pumpAndSettle();
    }

    testWidgets('"Só eu" pergunta antes de tirar quem lá está, e guarda sem participantes nem boleias', (tester) async {
      final api = _FakeApi();
      await _pump(tester, api, HouseholdRole.adult, me: 'dad');
      await tester.tap(find.text('Novo evento'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'O que é?'), 'Consulta');
      await tester.ensureVisible(find.widgetWithText(FilterChip, 'Rita').last);
      await tester.tap(find.widgetWithText(FilterChip, 'Rita').last);
      await tester.pumpAndSettle();

      await choose(tester, 'Só eu');
      expect(find.text('Saem deste evento: Rita.'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Cancelar').last);
      await tester.pumpAndSettle();
      expect(find.text('Quem participa'), findsOneWidget, reason: 'desistiu: fica tudo como estava');
      expect(find.text('Toda a casa'), findsOneWidget);

      await choose(tester, 'Os outros veem «Ocupado»');
      await tester.tap(find.text('Continuar'));
      await tester.pumpAndSettle();
      expect(find.textContaining('· Ocupado · Pai'), findsOneWidget, reason: 'mostra o que os outros veem');
      expect(find.text('Quem participa'), findsNothing);
      expect(find.text('Quem leva'), findsNothing);

      await choose(tester, 'Só eu');
      expect(find.text('Ninguém vê nada, nem quem administra a casa.'), findsOneWidget);
      await tester.tap(find.text('Guardar'));
      await tester.pumpAndSettle();
      expect(api.posts.single['visibility'], 'Private');
      expect(api.posts.single['participantUserIds'], ['dad']);
      expect(api.posts.single.containsKey('pickUpUserId'), isFalse);
    });

    testWidgets('as crianças não escolhem, e um evento de outra pessoa não se esconde', (tester) async {
      await _pump(tester, _FakeApi(), HouseholdRole.adult, me: 'kid');
      await tester.tap(find.text('Novo evento'));
      await tester.pumpAndSettle();
      expect(find.text('Os adultos da casa veem os teus eventos.'), findsOneWidget);
      expect(find.byType(DropdownButtonFormField<EventVisibility>), findsNothing);
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Futebol').first);
      await tester.pumpAndSettle();
      expect(find.byType(DropdownButtonFormField<EventVisibility>), findsNothing);
    });

    testWidgets('o tempo ocupado dos outros mostra só de quem é e não se abre; os meus dizem quem os vê', (
      tester,
    ) async {
      final api = _FakeApi()
        ..extra.addAll([
          (event('x1', owner: 'mom', visibility: 'Busy', redacted: true), occurrence('x1')),
          (event('x2', owner: 'dad', visibility: 'Private'), occurrence('x2')),
        ]);
      await CalendarPeople.choose('dad', (personId: 'dad', wholeHouse: true));
      await _pump(tester, api, HouseholdRole.adult, me: 'dad');
      expect(find.text('Ocupado'), findsNothing, reason: 'em "Eu" só o que me diz respeito');
      expect(find.text('só tu vês'), findsOneWidget);

      await tester.tap(find.widgetWithText(ChoiceChip, 'Casa'));
      await tester.pumpAndSettle();
      expect(find.text('Ocupado'), findsOneWidget);
      await tester.tap(find.text('Ocupado'));
      await tester.pumpAndSettle();
      expect(find.text('Editar evento'), findsNothing);

      await tester.tap(find.text('Semana'));
      await tester.pumpAndSettle();
      expect(find.text('Ocupado · Mãe'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('Consulta.*só tu vês')), findsOneWidget);
      await tester.tap(find.text('Ocupado · Mãe'));
      await tester.pumpAndSettle();
      expect(find.text('Editar evento'), findsNothing);
    });

    testWidgets('um aviso sem dados (mudou o tempo ocupado de alguém) volta a pedir o calendário', (tester) async {
      final api = _FakeApi();
      final realtime = await _pump(tester, api, HouseholdRole.adult, me: 'kid');
      final before = api.ranges.length;
      realtime.emitForTest(const CalendarChanged('outra-casa'));
      await tester.pump(const Duration(seconds: 3));
      expect(api.ranges.length, before);
      realtime.emitForTest(const CalendarChanged('h1'));
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(api.ranges.length, before + 1);
    });

    testWidgets('com a letra a 200 %, o editor e o tempo ocupado não cortam nada', (tester) async {
      final api = _FakeApi()
        ..extra.add((event('x1', owner: 'mom', visibility: 'Busy', redacted: true), occurrence('x1')));
      await _pump(tester, api, HouseholdRole.adult, me: 'kid', textScale: 2, size: const Size(400, 900));
      await tester.tap(find.text('Novo evento'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('o calendário de cada um (fase 5G)', () {
    // A escolha "Eu · Casa" guarda-se por pessoa: cada teste começa sem nenhuma.
    setUp(() => CalendarPeople.restore(MemoryKeyValueStore()));

    (Map<String, dynamic>, Map<String, dynamic>) at11(
      String id,
      String title,
      String createdBy, {
      List<int> reminders = const [],
    }) => (
      {..._dentist, 'id': id, 'title': title, 'createdByUserId': createdBy, 'reminderMinutes': reminders},
      {..._dentistOccurrence, 'eventId': id, 'conflictUserIds': <String>[]},
    );

    Map<String, dynamic> chore(String title, {String? who, String due = '2026-11-11'}) => {
      'id': title,
      'title': title,
      'dueDate': due,
      'assigneeUserId': who,
    };

    testWidgets('as tarefas, os pagamentos e quem está fora veem-se ao lado dos eventos, de quem se escolhe', (
      tester,
    ) async {
      final api = _FakeApi()
        ..chores = [chore('Lixo', who: 'dad'), chore('Regar'), chore('Estudar', who: 'kid')]
        ..absences = [
          {'id': 'a1', 'householdId': 'h1', 'userId': 'mom', 'startDate': '2026-11-11', 'endDate': '2026-11-12'},
        ];
      await _pump(tester, api, HouseholdRole.adult, me: 'dad');
      await tester.tap(find.byKey(ValueKey(DateTime(2026, 11, 11))));
      await tester.pumpAndSettle();

      expect(find.text('Lixo'), findsOneWidget);
      expect(find.text('Regar'), findsOneWidget);
      expect(find.text('Estudar'), findsNothing);
      expect(find.text('Mãe está fora'), findsNothing);

      await tester.tap(find.text('Casa'));
      await tester.pumpAndSettle();
      expect(find.text('Estudar'), findsOneWidget);
      expect(find.text('Mãe está fora'), findsOneWidget);

      // Tocar numa tarefa leva às Tarefas, onde se marca.
      OpenNotification.requested.value = null;
      addTearDown(() => OpenNotification.requested.value = null);
      await tester.tap(find.text('Lixo'));
      expect(OpenNotification.requested.value?.module, HouseholdModule.chores);

      await tester.tap(find.text('Semana'));
      await tester.pumpAndSettle();
      expect(find.text('Mãe está fora'), findsNWidgets(2));
      expect(find.text('+2'), findsOneWidget, reason: 'num dia cheio, o resto vê-se ao abrir o dia');
      expect(tester.takeException(), isNull);
    });

    testWidgets('uma criança muda o que marcou, sem pessoas nem boleias; nos dos outros só escolhe o seu lembrete', (
      tester,
    ) async {
      final api = _FakeApi()
        ..extra.addAll([
          at11('mine', 'Teste', 'kid'),
          at11('other', 'Consulta', 'mom', reminders: [30]),
        ]);
      await _pump(tester, api, HouseholdRole.child, me: 'kid');

      await tester.tap(find.text('Consulta'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextField, 'O que é?'), findsNothing);
      await tester.tap(find.text('Como no evento: 30 minutos antes'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('1 hora antes').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Guardar'));
      await tester.pumpAndSettle();
      expect(api.reminderChanges.single.$1, 'other');
      expect(api.reminderChanges.single.$2, [60]);
      expect(api.puts, isEmpty);

      await tester.tap(find.text('Teste'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextField, 'O que é?'), findsOneWidget);
      expect(find.text('Quem leva'), findsNothing);
      expect(find.text('Encontrar uma hora livre'), findsNothing);
      expect(find.textContaining('Quem gere o calendário também vê'), findsOneWidget);
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Novo evento'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'O que é?'), 'Anos da Ana');
      await tester.pump();
      await tester.tap(find.text('Guardar'));
      await tester.pumpAndSettle();
      expect(api.posts.single['participantUserIds'], ['kid']);
    });

    testWidgets('mudar só o meu lembrete não mexe no evento; mudar o evento não perde os lembretes que ele tem', (
      tester,
    ) async {
      final api = _FakeApi()
        ..extra.add(at11('e5', 'Consulta', 'mom', reminders: [30, 1440]))
        ..myReminders = {
          'e5': [10],
        };
      await _pump(tester, api, HouseholdRole.adult, me: 'dad');
      await tester.tap(find.text('Casa'));
      await tester.pumpAndSettle();
      expect(find.textContaining('O teu lembrete: 10 minutos antes'), findsOneWidget);

      await tester.tap(find.text('Consulta'));
      await tester.pumpAndSettle();
      expect(find.text('30 minutos antes + 1 dia antes'), findsOneWidget);
      await tester.ensureVisible(find.text('10 minutos antes').last);
      await tester.tap(find.text('10 minutos antes').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Não me lembres').last);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Guardar'));
      await tester.tap(find.text('Guardar'));
      await tester.pumpAndSettle();
      expect(api.puts, isEmpty);
      expect(api.reminderChanges.single.$2, isEmpty);

      await tester.tap(find.text('Consulta'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'O que é?'), 'Consulta da Rita');
      await tester.ensureVisible(find.text('Guardar'));
      await tester.tap(find.text('Guardar'));
      await tester.pumpAndSettle();
      expect(api.puts.single['reminderMinutes'], [30, 1440]);
      expect(api.reminderChanges, hasLength(1));
    });

    for (final scale in [1.0, 2.0]) {
      testWidgets('encontrar uma hora livre passa o evento para lá com quem se escolheu (letra × $scale)', (
        tester,
      ) async {
        final api = _FakeApi();
        await withClock(Clock.fixed(DateTime(2026, 11, 10, 9)), () async {
          await _pump(tester, api, HouseholdRole.adult, me: 'dad', textScale: scale, size: Size(420 * scale, 2400));
          await tester.tap(find.text('Novo evento'));
          await tester.pumpAndSettle();
          await tester.enterText(find.widgetWithText(TextField, 'O que é?'), 'Jantar');
          await tester.ensureVisible(find.text('Encontrar uma hora livre'));
          await tester.tap(find.text('Encontrar uma hora livre'));
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(FilterChip, 'Rita').last);
          await tester.pumpAndSettle();

          expect(api.searches.first['userIds'], ['dad']);
          expect(api.searches.last['userIds'], ['dad', 'kid']);
          expect(api.searches.last['durationMinutes'], 60);
          expect((api.searches.last['from'], api.searches.last['to']), ('2026-11-10', '2026-11-16'));
          await tester.ensureVisible(find.text('Livre das 18:15 às 20:00'));
          await tester.tap(find.text('Livre das 18:15 às 20:00'));
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.text('Guardar'));
          await tester.tap(find.text('Guardar'));
          await tester.pumpAndSettle();
        });

        expect(tester.takeException(), isNull);
        final body = api.posts.single;
        expect(DateTime.parse(body['startsAt'] as String).toLocal(), DateTime(2026, 11, 12, 18, 15));
        expect(DateTime.parse(body['endsAt'] as String).toLocal(), DateTime(2026, 11, 12, 19, 15));
        expect(body['participantUserIds'], ['dad', 'kid']);
      });
    }
  });

  testWidgets('um adulto cria um evento e é avisado do conflito', (tester) async {
    final api = _FakeApi();
    await _pump(tester, api, HouseholdRole.adult);

    await tester.tap(find.text('Novo evento'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'O que é?'), 'Dentista');
    await tester.tap(find.widgetWithText(FilterChip, 'Rita').last, warnIfMissed: false);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();

    final body = api.posts.single;
    final start = DateTime.parse(body['startsAt'] as String).toLocal();
    final end = DateTime.parse(body['endsAt'] as String).toLocal();
    expect(body['title'], 'Dentista');
    expect(body['participantUserIds'], ['kid']);
    expect(DateUtils.dateOnly(start), DateTime(2026, 11, 10));
    expect(end.difference(start), const Duration(hours: 1));
    expect(find.text('Há um conflito'), findsOneWidget, reason: 'num diálogo, não num aviso que desaparece');
    expect(find.text('Rita tem outro compromisso a essa hora.'), findsOneWidget);
    await tester.tap(find.text('Percebi'));
    await tester.pumpAndSettle();
    expect(find.text('Há um conflito'), findsNothing);
  });

  testWidgets('com a letra a 200 % (avós, baixa visão), a lista e o mês não cortam nada', (tester) async {
    await _pump(tester, _FakeApi(), HouseholdRole.adult, textScale: 2, size: const Size(360, 2400), me: 'mom');
    expect(tester.takeException(), isNull);
    expect(find.text('10'), findsWidgets);

    // No telemóvel, a vista está num menu.
    await tester.tap(find.byTooltip('Vista'));
    await tester.pumpAndSettle();
    expect(find.text('Com o que é da casa toda'), findsOneWidget);
    await tester.tap(find.text('Dia'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Futebol'), findsOneWidget);
  });

  testWidgets('o leitor de ecrã ouve o dia por inteiro e o que lá há, e na semana quem participa', (tester) async {
    final semantics = tester.ensureSemantics();
    final api = _FakeApi();
    await _pump(tester, api, HouseholdRole.adult);
    await tester.tap(find.text('Mês'));
    await tester.pumpAndSettle();

    final day = find.bySemanticsLabel(RegExp('10 de novembro.*evento.*Futebol.*há um conflito'));
    expect(day, findsOneWidget);
    expect(
      tester.getSemantics(day),
      matchesSemantics(
        label: tester.getSemantics(day).label,
        isButton: true,
        hasTapAction: true,
        hasSelectedState: true,
        isSelected: true,
      ),
    );
    expect(find.bySemanticsLabel(RegExp('1 de novembro.*Todos os Santos')), findsOneWidget);

    await tester.tap(find.text('Semana'));
    await tester.pumpAndSettle();
    final block = find.bySemanticsLabel(RegExp('Futebol, .*Rita'));
    expect(block, findsOneWidget);
    // Abre-se também com o leitor de ecrã (a ação de tocar estava escondida).
    tester.semantics.tap(find.semantics.byLabel(RegExp('Futebol, .*Rita')));
    await tester.pumpAndSettle();
    expect(find.text('Guardar'), findsOneWidget);
    semantics.dispose();
  });

  group('semana em grelha de horas', () {
    CalendarOccurrence at(String id, int h1, int m1, int h2, int m2) => CalendarOccurrence(
      eventId: id,
      occurrenceDate: DateTime(2026, 11, 10),
      startsAt: DateTime(2026, 11, 10, h1, m1),
      endsAt: DateTime(2026, 11, 10, h2, m2),
      startDate: null,
      endDate: null,
      conflictUserIds: const [],
    );

    test('os eventos que se sobrepõem ficam lado a lado; os seguintes voltam à largura toda', () {
      final blocks = layoutDay([
        at('c', 11, 0, 12, 0),
        at('a', 9, 0, 10, 0),
        at('b', 9, 30, 11, 0),
      ], DateTime(2026, 11, 10));

      final byId = {for (final b in blocks) b.occurrence.eventId: (b.column, b.columns)};
      expect(byId, {'a': (0, 2), 'b': (1, 2), 'c': (0, 1)});
    });

    test('as horas vão das 7 às 22, alargadas para o que houver fora disso', () {
      final day = DateTime(2026, 11, 10);
      CalendarRange range(List<CalendarOccurrence> o) =>
          CalendarRange(events: {'a': CalendarEvent.fromJson(_football)}, occurrences: o, holidays: const []);

      expect(WeekTimeGrid.hoursFor([day], range([at('a', 9, 0, 10, 0)])), (7, 22));
      expect(WeekTimeGrid.hoursFor([day], range([at('a', 6, 30, 23, 15)])), (6, 24));
    });
  });

  testWidgets('a semana em grelha num telemóvel com letra a 200 %: sem cortes, e tocar num dia abre-o', (tester) async {
    final api = _FakeApi();
    await _pump(tester, api, HouseholdRole.child, textScale: 2, size: const Size(360, 780));

    await tester.tap(find.byTooltip('Vista'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Semana').last);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Futebol'), findsOneWidget);

    // O evento é de outra pessoa: tocar nele mostra-o, com o lembrete de quem o abre.
    await tester.ensureVisible(find.text('Futebol'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Futebol'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Terça-feira, 10 de novembro, 10:00'), findsOneWidget);
    expect(find.text('O meu lembrete'), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('Guardar'));
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();
    expect(api.reminderChanges, isEmpty);

    await tester.tap(find.byKey(const ValueKey('week-day-20261111')));
    await tester.pumpAndSettle();
    expect(find.text('Quarta-feira, 11 de novembro'), findsWidgets);
  });

  testWidgets('num ecrã largo: o mês e o dia lado a lado, e o filtro de membros esconde os eventos de quem se tira', (
    tester,
  ) async {
    await _pump(tester, _FakeApi(), HouseholdRole.adult, size: const Size(1280, 900));

    // O dia escolhido vê-se ao lado do mês, sem descer.
    final month = tester.getRect(find.byKey(ValueKey(DateTime(2026, 11, 10))));
    final day = tester.getRect(find.text('Terça-feira, 10 de novembro'));
    expect(day.left, greaterThan(month.right), reason: 'a agenda do dia fica à direita do mês');
    expect(find.text('Futebol'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilterChip, 'Rita'));
    await tester.pumpAndSettle();
    expect(find.text('Futebol'), findsNothing, reason: 'o Futebol é só da Rita');

    await tester.tap(find.widgetWithText(FilterChip, 'Rita'));
    await tester.pumpAndSettle();
    expect(find.text('Futebol'), findsOneWidget);
  });

  testWidgets('"Eu" mostra o que me diz respeito e a casa toda; "Casa" mostra tudo; "Pessoa" escolhe-se', (
    tester,
  ) async {
    final store = MemoryKeyValueStore();
    await CalendarPeople.restore(store);
    addTearDown(() => CalendarPeople.restore(MemoryKeyValueStore()));
    final api = _FakeApi()..posts.add({}); // Com o dentista da Rita às 9h.
    await _pump(tester, api, HouseholdRole.adult, size: const Size(390, 2000), me: 'mom');

    // A Mãe leva a Rita ao futebol, mas não vai ao dentista.
    expect(find.text('Futebol'), findsOneWidget);
    expect(find.text('Dentista'), findsNothing);

    await tester.tap(find.byKey(ValueKey(DateTime(2026, 11, 12))));
    await tester.pumpAndSettle();
    expect(find.text('Férias'), findsOneWidget, reason: 'é da casa toda');
    await tester.tap(find.byTooltip('Vista'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Com o que é da casa toda'));
    await tester.pumpAndSettle();
    expect(find.text('Férias'), findsNothing);
    expect(find.text('Nada marcado para ti.'), findsOneWidget, reason: 'não parece que os dados desapareceram');
    await tester.tap(find.text('Ver a casa'));
    await tester.pumpAndSettle();
    expect(find.text('Férias'), findsOneWidget);

    await tester.tap(find.byKey(ValueKey(DateTime(2026, 11, 10))));
    await tester.pumpAndSettle();
    expect(find.text('Dentista'), findsOneWidget);

    await tester.tap(find.text('Pessoa'));
    await tester.pumpAndSettle();
    expect(find.text('Mãe'), findsNothing, reason: 'eu já tenho o "Eu"');
    await tester.tap(find.text('Pai'));
    await tester.pumpAndSettle();
    expect(find.text('Futebol'), findsOneWidget, reason: 'o Pai vai buscar');
    expect(find.text('Dentista'), findsNothing);

    // A escolha fica guardada neste aparelho, para esta pessoa.
    await CalendarPeople.restore(store);
    expect(CalendarPeople.of('mom'), (personId: 'dad', wholeHouse: false));
    expect(CalendarPeople.of('dad'), (personId: 'dad', wholeHouse: true), reason: 'cada pessoa tem a sua');
  });

  testWidgets('um evento novo em "Eu" já vem comigo; se ficar só para outra pessoa, mostra-se a casa', (tester) async {
    final api = _FakeApi();
    await _pump(tester, api, HouseholdRole.adult, me: 'mom');

    await tester.tap(find.text('Novo evento'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'O que é?'), 'Dentista');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();

    expect(api.posts.single['participantUserIds'], ['mom']);
    // O servidor falso guarda-o para a Rita: em "Eu" não se via.
    await tester.tap(find.text('Percebi'));
    await tester.pumpAndSettle();
    expect(find.text('Dentista'), findsOneWidget);
    expect(CalendarPeople.of('mom').personId, 'mom', reason: 'foi só desta vez');
  });
}
