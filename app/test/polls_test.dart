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
import 'package:kubico/src/ui/poll_card.dart';
import 'package:kubico/src/ui/polls_screen.dart';
import 'package:provider/provider.dart';

http.Response _json(Object body) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Map<String, Object?> _dinner({bool open = true, List<Object> votes = const []}) => {
  'id': 'p1',
  'createdByUserId': 'kid',
  'question': 'O que jantamos?',
  'options': ['Piza', 'Sopa'],
  'multipleChoice': false,
  'closesAt': null,
  'isOpen': open,
  'votes': votes,
};

const _days = {
  'id': 'p2',
  'createdByUserId': 'me',
  'question': 'Que dias dão?',
  'options': ['Sexta', 'Sábado'],
  'multipleChoice': true,
  'isOpen': true,
  'votes': [
    {
      'userId': 'me',
      'choices': [0],
    },
  ],
};

Future<List<(String, Map<String, dynamic>)>> _pump(
  WidgetTester tester, {
  required List<Object> polls,
  String me = 'me',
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
      if (request.method == 'GET' && path == '/api/households/h1/polls/') return _json(polls);
      sent.add((
        '${request.method} ${path.replaceFirst('/api/households/h1/polls/', '')}',
        request.body.isEmpty ? {} : jsonDecode(request.body) as Map<String, dynamic>,
      ));
      return http.Response('', 204);
    }),
  );
  final session = SessionController(api: api, store: MemoryTokenStore())
    ..status = SessionStatus.signedIn
    ..user = User(id: me, email: 'a@b.pt', displayName: me);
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
        home: PollsScreen(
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
  testWidgets('um toque vota, outro tira, e vê-se quem falta', (tester) async {
    final sent = await _pump(
      tester,
      polls: [
        _dinner(
          votes: [
            {
              'userId': 'me',
              'choices': [0],
            },
          ],
        ),
        _days,
      ],
    );
    expect(find.text('Falta votar: Rita'), findsNWidgets(2));
    expect(find.bySemanticsLabel('Piza, votaram: Mãe'), findsOneWidget);
    expect(find.bySemanticsLabel('Sopa, sem votos'), findsOneWidget);

    await tester.tap(find.text('Sopa'));
    await tester.pumpAndSettle();
    expect(sent.last.$1, 'PUT p1/vote');
    expect(sent.last.$2['choices'], [1]);
    await tester.tap(find.text('Piza'));
    await tester.pumpAndSettle();
    expect(sent.last.$2['choices'], isEmpty, reason: 'tocar no que se escolheu tira o voto');
    // Quando se podem escolher várias, juntam-se.
    await tester.tap(find.text('Sábado'));
    await tester.pumpAndSettle();
    expect(sent.last.$1, 'PUT p2/vote');
    expect(sent.last.$2['choices'], [0, 1]);
  });

  testWidgets('uma votação fechada mostra a mais votada e já não aceita votos', (tester) async {
    final sent = await _pump(
      tester,
      polls: [
        _dinner(
          open: false,
          votes: [
            {
              'userId': 'kid',
              'choices': [1],
            },
          ],
        ),
      ],
    );
    expect(find.text('Rita · Fechada'), findsOneWidget);
    expect(find.text('Não votou: Mãe'), findsOneWidget);
    expect(find.bySemanticsLabel('Sopa, mais votada, votaram: Rita'), findsOneWidget);
    await tester.tap(find.text('Piza'));
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
  });

  testWidgets('quem criou e os adultos fecham; as crianças só mexem nas suas', (tester) async {
    var sent = await _pump(tester, polls: [_dinner()]);
    await tester.tap(find.byTooltip('Mais opções'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fechar e dizer o resultado'));
    await tester.pumpAndSettle();
    expect(sent.single.$1, 'POST p1/close');

    await tester.pumpWidget(const SizedBox());
    sent = await _pump(tester, polls: [_dinner(), _days], me: 'kid', role: HouseholdRole.child);
    expect(find.byTooltip('Mais opções'), findsOneWidget);
    await tester.tap(find.byTooltip('Mais opções'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apagar'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Apagar'));
    await tester.pumpAndSettle();
    expect(sent.single.$1, 'DELETE p1');
  });

  testWidgets('perguntar: confirma o que falta e leva o prazo escolhido', (tester) async {
    await withClock(_clock, () async {
      final sent = await _pump(tester, polls: const []);
      expect(find.text('Decidam em família'), findsOneWidget);
      await tester.tap(find.text('Nova votação'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Perguntar à família'));
      await tester.pumpAndSettle();
      expect(find.text('Escreve a pergunta.'), findsOneWidget);
      expect(find.text('Escreve pelo menos duas respostas.'), findsOneWidget);

      await tester.tap(find.text('Que filme vemos?'));
      await tester.tap(find.text('Juntar resposta'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Resposta 1'), 'Up');
      await tester.enterText(find.widgetWithText(TextField, 'Resposta 2'), 'up');
      await tester.tap(find.text('Perguntar à família'));
      await tester.pumpAndSettle();
      expect(find.text('Há duas respostas iguais.'), findsOneWidget);
      await tester.tap(find.byTooltip('Tirar a resposta 2'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Resposta 2'), 'Coco');
      await tester.tap(find.text('Amanhã às 20h'));
      await tester.pump();
      await tester.tap(find.text('Perguntar à família'));
      await tester.pumpAndSettle();
      final (path, body) = sent.single;
      expect(path, 'POST ');
      expect((body['question'], body['multipleChoice']), ('Que filme vemos?', false));
      expect(body['options'], ['Up', 'Coco']);
      expect(DateTime.parse(body['closesAt'] as String).toLocal(), DateTime(2026, 11, 5, 20));
      expect(find.text('Perguntar à família'), findsNothing);
    });
  });

  testWidgets('cabe num telemóvel pequeno com letra a 200 %', (tester) async {
    await _pump(tester, polls: [_dinner(), _days], width: 360, textScale: 2);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Nova votação'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  test('prazos em palavras, empates e para onde levam os avisos', () {
    final now = DateTime(2026, 11, 4, 10);
    expect(describePollDeadline(DateTime(2026, 11, 4, 20), now), 'Até às 20:00');
    expect(describePollDeadline(DateTime(2026, 11, 5, 9), now), 'Até amanhã às 09:00');
    expect(describePollDeadline(DateTime(2026, 11, 7, 20), now), 'Até 07/11 às 20:00');
    Poll poll(List<Set<int>> votes) => Poll(
      id: 'p',
      createdByUserId: 'a',
      question: 'Q?',
      options: const ['A', 'B', 'C'],
      votes: [for (final (i, v) in votes.indexed) PollVote(userId: '$i', choices: v)],
    );
    expect(poll([]).winners, isEmpty);
    expect(
      poll([
        {0},
        {1},
      ]).winners,
      {0, 1},
    );
    expect(
      poll([
        {0, 2},
        {2},
      ]).winners,
      {2},
    );
    expect(NotificationTarget.of('PollClosed', 'h1'), const NotificationTarget(householdId: 'h1'));
  });
}
