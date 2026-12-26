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
import 'package:kubico/src/ui/dates_pt.dart';
import 'package:kubico/src/ui/school_screen.dart';
import 'package:provider/provider.dart';

http.Response _json(Object body) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Map<String, dynamic> _work(String id, String title, String due, {String kind = 'Homework', String by = 'me'}) => {
  'id': id,
  'userId': 'kid',
  'kind': kind,
  'subject': 'Matemática',
  'title': title,
  'dueDate': due,
  'notes': null,
  'result': kind == 'Test' && due.compareTo('2026-11-04') < 0 ? '92 %' : null,
  'doneAt': null,
  'createdByUserId': by,
};

Map<String, dynamic> _kid({bool canEdit = true}) => {
  'userId': 'kid',
  'canEdit': canEdit,
  'card': {
    'school': 'Escola Básica',
    'className': '3.º B',
    'teacher': 'Prof. Ana',
    'teacherContact': 'ana@escola.test',
  },
  'lessons': [
    {'day': 'Monday', 'start': '08:30', 'end': '10:00', 'subject': 'Matemática', 'room': 'Sala 4'},
  ],
  'work': [
    _work('w0', 'Tabuada', '2026-10-20', kind: 'Test'),
    _work('w1', 'Ficha 3', '2026-11-05', by: canEdit ? 'me' : 'kid'),
    _work('w2', 'Frações', '2026-11-06', kind: 'Test'),
  ],
};

Future<List<String>> _pump(
  WidgetTester tester, {
  required HouseholdRole role,
  required String me,
  required List<Object> students,
  double width = 900,
  double textScale = 1,
}) async {
  tester.view.physicalSize = Size(width, 3000);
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
    if (request.method == 'GET' && path == '/api/households/h1/school/') return _json(students);
    sent.add('${request.method} $path ${request.body}');
    return http.Response('', 204);
  });
  final api = ApiClient(baseUrl: 'http://api', httpClient: client);
  final session = SessionController(api: api, store: MemoryTokenStore())
    ..user = User(id: me, email: null, displayName: 'Eu');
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
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: SchoolScreen(
          household: HouseholdSummary(id: 'h1', name: 'Casa', role: role),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return sent;
}

final _clock = Clock.fixed(DateTime(2026, 11, 4, 10));
const _mine = {'userId': 'me', 'canEdit': true, 'card': null, 'lessons': <Object>[], 'work': <Object>[]};

void main() {
  testWidgets('um adulto vê o que a criança tem para fazer, marca, junta um teste e vê o horário', (tester) async {
    await withClock(_clock, () async {
      final sent = await _pump(tester, role: HouseholdRole.admin, me: 'me', students: [_mine, _kid()]);

      expect(find.text('Rita'), findsOneWidget);
      expect(find.text('A minha escola'), findsNothing, reason: 'sem nada na escola, só aparece se pedir');
      expect(find.text('Matemática: Ficha 3'), findsOneWidget);
      expect(find.text('Trabalho de casa · para amanhã'), findsOneWidget);
      expect(find.text('Teste · para sexta-feira, 6 de novembro'), findsOneWidget);
      expect(find.text('Matemática: Tabuada'), findsNothing, reason: 'os testes passados ficam recolhidos');

      await tester.tap(find.byType(Checkbox).first);
      await tester.pumpAndSettle();
      expect(sent.single, 'PUT /api/households/h1/school/work/w1/done ');

      await tester.tap(find.text('Feito e testes passados'));
      await tester.pumpAndSettle();
      expect(find.textContaining('nota: 92 %'), findsOneWidget);

      await tester.tap(find.text('Horário'));
      await tester.pumpAndSettle();
      expect(find.text('Segunda-feira'), findsOneWidget);
      expect(find.text('08:30 – 10:00 · Matemática · Sala 4'), findsOneWidget);

      await tester.tap(find.text('Juntar trabalho ou teste'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Guardar'));
      await tester.pumpAndSettle();
      expect(find.text('Diz o que é para fazer.'), findsOneWidget);
      await tester.tap(find.widgetWithText(ChoiceChip, 'Teste'));
      await tester.enterText(find.widgetWithText(TextField, 'O quê?'), 'Verbos');
      await tester.tap(find.widgetWithText(ActionChip, 'Matemática'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Guardar'));
      await tester.pumpAndSettle();
      expect(sent.last, startsWith('POST /api/households/h1/school/kid/work '));
      expect(sent.last, contains('"kind":"Test","title":"Verbos","dueDate":"2026-11-05","subject":"Matemática"'));

      await tester.tap(find.text('Também estudo'));
      await tester.pumpAndSettle();
      expect(find.text('A minha escola'), findsOneWidget);
    });
  });

  testWidgets('o horário junta uma aula depois da última e grava tudo; uma aula sobreposta avisa', (tester) async {
    await withClock(_clock, () async {
      final sent = await _pump(tester, role: HouseholdRole.admin, me: 'me', students: [_mine, _kid()]);
      await tester.tap(find.text('Horário'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mudar o horário'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('add-lesson-1')));
      await tester.pumpAndSettle();
      expect(find.text('Começa às 10:00'), findsOneWidget, reason: 'começa quando acaba a última');
      await tester.enterText(find.widgetWithText(TextField, 'Disciplina'), 'Inglês');
      await tester.tap(find.widgetWithText(FilledButton, 'Guardar'));
      await tester.pumpAndSettle();
      expect(find.text('10:00 – 10:50'), findsOneWidget);

      await tester.tap(find.widgetWithText(TextButton, 'Guardar'));
      await tester.pumpAndSettle();
      expect(sent.single, startsWith('PUT /api/households/h1/school/kid/lessons '));
      expect(sent.single, contains('"subject":"Matemática"'));
      expect(sent.single, contains('{"day":"Monday","start":"10:00","end":"10:50","subject":"Inglês","room":null}'));
      expect(find.text('Horário de Rita'), findsNothing);
    });
  });

  testWidgets('uma aula junta-se a vários dias de uma vez, e avisa se num deles já houver outra', (tester) async {
    await withClock(_clock, () async {
      final sent = await _pump(tester, role: HouseholdRole.admin, me: 'me', students: [_mine, _kid()]);
      await tester.tap(find.text('Horário'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mudar o horário'));
      await tester.pumpAndSettle();

      // Quarta às 08:30, e também à segunda, onde já há Matemática a essa hora.
      await tester.tap(find.byKey(const ValueKey('add-lesson-3')));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Disciplina'), 'Inglês');
      await tester.tap(find.widgetWithText(FilterChip, 'Segunda-feira'));
      await tester.tap(find.widgetWithText(FilterChip, 'Sexta-feira'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Guardar'));
      await tester.pumpAndSettle();
      expect(find.text('Há duas aulas à mesma hora.'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilterChip, 'Segunda-feira'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Guardar'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Guardar'));
      await tester.pumpAndSettle();
      for (final day in ['Wednesday', 'Friday']) {
        expect(sent.single, contains('{"day":"$day","start":"08:30","end":"09:20","subject":"Inglês","room":null}'));
      }
    });
  });

  testWidgets('à sexta, um trabalho novo é para segunda-feira', (tester) async {
    await withClock(Clock.fixed(DateTime(2026, 11, 6, 10)), () async {
      await _pump(tester, role: HouseholdRole.admin, me: 'me', students: [_mine, _kid()]);
      await tester.tap(find.text('Juntar trabalho ou teste'));
      await tester.pumpAndSettle();
      expect(find.text('Para segunda-feira, 9 de novembro'), findsOneWidget);
      expect(find.textContaining('/200'), findsNothing, reason: 'o contador só aparece perto do limite');
      await tester.enterText(find.widgetWithText(TextField, 'O quê?'), 'a' * 190);
      await tester.pumpAndSettle();
      expect(find.text('190/200'), findsOneWidget);
    });
  });

  testWidgets('sair do horário com mudanças por guardar pergunta antes', (tester) async {
    await withClock(_clock, () async {
      final sent = await _pump(tester, role: HouseholdRole.admin, me: 'me', students: [_mine, _kid()]);
      await tester.tap(find.text('Horário'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mudar o horário'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Matemática').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tirar'));
      await tester.pumpAndSettle();

      await tester.tap(find.byType(CloseButton));
      await tester.pumpAndSettle();
      expect(find.text('Sair sem guardar?'), findsOneWidget);
      await tester.tap(find.text('Sair'));
      await tester.pumpAndSettle();
      expect(find.text('Horário de Rita'), findsNothing);
      expect(sent, isEmpty);
    });
  });

  testWidgets('uma criança só muda o que juntou e não mexe no horário nem nos contactos', (tester) async {
    await withClock(_clock, () async {
      await _pump(tester, role: HouseholdRole.child, me: 'kid', students: [_kid(canEdit: false)]);
      expect(find.text('A minha escola'), findsOneWidget);
      expect(find.byTooltip('Mudar «Ficha 3»'), findsOneWidget);
      expect(find.byTooltip('Mudar «Frações»'), findsNothing);
      expect(find.text('Também estudo'), findsNothing);
      await tester.tap(find.text('Horário'));
      await tester.tap(find.text('Contactos da escola'));
      await tester.pumpAndSettle();
      expect(find.text('ana@escola.test'), findsOneWidget);
      expect(find.text('Mudar o horário'), findsNothing);
      expect(find.text('Mudar escola e contactos'), findsNothing);
    });
  });

  testWidgets('com a letra a 200 % num telemóvel, nada fica cortado', (tester) async {
    await withClock(_clock, () async {
      await _pump(tester, role: HouseholdRole.admin, me: 'me', students: [_mine, _kid()], width: 360, textScale: 2);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Juntar trabalho ou teste'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  test('o prazo diz-se por palavras', () {
    final today = DateTime(2026, 11, 4);
    expect(describeSchoolDue(DateTime(2026, 11, 4), today), 'para hoje');
    expect(describeSchoolDue(DateTime(2026, 11, 5), today), 'para amanhã');
    expect(describeSchoolDue(DateTime(2026, 11, 2), today), 'era para 2 de novembro');
  });

  test('um lembrete da escola abre a casa no Hoje', () {
    expect(NotificationTarget.of('SchoolReminder', 'h1'), const NotificationTarget(householdId: 'h1'));
  });
}
