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
import 'package:kubico/src/ui/memories_screen.dart';
import 'package:kubico/src/ui/wall_parts.dart';
import 'package:provider/provider.dart';

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Map<String, dynamic> _memory(String id, String day, String text, {String author = 'mum', bool isMemory = true}) => {
  'id': id,
  'authorUserId': author,
  'text': text,
  'hasPhoto': false,
  'isPinned': false,
  'createdAt': '2026-11-04T09:00:00Z',
  'reactions': <Object>[],
  'memoryDate': day,
  'isMemory': isMemory,
};

/// Um servidor com um álbum de duas páginas, que guarda os pedidos que mudam alguma coisa.
class _Server {
  _Server({this.memories = const [], this.older = const []});

  final List<Map<String, dynamic>> memories;
  final List<Map<String, dynamic>> older;
  final sent = <String>[];

  late final client = MockClient((request) async {
    final path = request.url.path;
    if (request.method == 'GET' && path == '/api/households/h1') {
      return _json({
        'id': 'h1',
        'name': 'Casa',
        'timeZoneId': 'Europe/Lisbon',
        'myRole': 'Adult',
        'members': [
          {'userId': 'mum', 'displayName': 'Mãe', 'role': 'Admin', 'color': '#4F7CAC'},
        ],
      });
    }
    if (request.method == 'GET' && path == '/api/households/h1/memories') {
      final first = request.url.queryParameters['skip'] == null;
      return _json({'memories': first ? memories : older, 'hasMore': first && older.isNotEmpty});
    }
    sent.add('${request.method} $path ${request.body}');
    if (request.method == 'POST') return _json(_memory('new', '2020-05-01', 'x'), 201);
    return http.Response('', 204);
  });
}

Future<void> _pump(
  WidgetTester tester,
  _Server server,
  Widget Function(HouseholdSummary) screen, {
  HouseholdRole? role,
}) {
  tester.view.physicalSize = const Size(900, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final api = ApiClient(baseUrl: 'http://api', httpClient: server.client);
  final session = SessionController(api: api, store: MemoryTokenStore())
    ..user = const User(id: 'me', email: 'pai@kubico.test', displayName: 'Pai');
  return tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider.value(value: api),
        ChangeNotifierProvider.value(value: session),
        Provider.value(
          value: HouseholdRealtime(baseUrl: 'http://api', accessToken: () => 't'),
        ),
      ],
      child: MaterialApp(
        home: screen(HouseholdSummary(id: 'h1', name: 'Casa', role: role ?? HouseholdRole.adult)),
      ),
    ),
  );
}

void main() {
  testWidgets('o álbum junta as memórias por mês, traz as mais antigas e abre uma para reagir', (tester) async {
    final server = _Server(
      memories: [
        _memory('m1', '2026-10-21', 'O magusto'),
        _memory('m2', '2026-10-03', 'A avó veio', isMemory: false),
        _memory('m3', '2019-08-15', 'A praia'),
      ],
      older: [_memory('m4', '1998-06-01', 'O casamento')],
    );
    await _pump(tester, server, (h) => MemoriesScreen(household: h));
    await tester.pumpAndSettle();

    expect(find.text('Outubro de 2026'), findsOneWidget);
    expect(find.text('Agosto de 2019'), findsOneWidget);
    expect(find.text('O magusto'), findsOneWidget);
    expect(find.text('21 de outubro'), findsOneWidget);
    expect(find.text('O casamento'), findsNothing);

    await tester.ensureVisible(find.text('Ver memórias mais antigas'));
    await tester.tap(find.text('Ver memórias mais antigas'));
    await tester.pumpAndSettle();
    expect(find.text('Junho de 1998'), findsOneWidget);
    expect(find.text('Ver memórias mais antigas'), findsNothing);

    await tester.ensureVisible(find.text('A praia'));
    await tester.tap(find.text('A praia'));
    await tester.pumpAndSettle();
    expect(find.text('15 de agosto de 2019'), findsOneWidget);
    expect(find.text('Juntada por Mãe'), findsOneWidget);
    await tester.tap(find.text('Reagir'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('❤️'));
    await tester.pumpAndSettle();
    expect(server.sent, ['PUT /api/households/h1/wall/m3/reaction {"emoji":"❤️"}']);
    expect(find.text('❤️ 1'), findsOneWidget);
  });

  testWidgets('apagar pergunta antes, e diz quando a fotografia também está no mural', (tester) async {
    final server = _Server(memories: [_memory('m2', '2026-10-03', 'A avó veio', isMemory: false)]);
    await _pump(tester, server, (h) => MemoriesScreen(household: h));
    await tester.pumpAndSettle();
    await tester.tap(find.text('A avó veio'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Apagar'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Está também no mural'), findsOneWidget);
    expect(server.sent, isEmpty);
    await tester.tap(find.text('Apagar'));
    await tester.pumpAndSettle();
    expect(server.sent.single, startsWith('DELETE /api/households/h1/wall/m2'));
    expect(find.text('Memórias'), findsOneWidget, reason: 'volta ao álbum');
  });

  testWidgets('uma criança não apaga as memórias dos outros', (tester) async {
    final server = _Server(memories: [_memory('m1', '2026-10-21', 'O magusto')]);
    await _pump(tester, server, (h) => MemoriesScreen(household: h), role: HouseholdRole.child);
    await tester.pumpAndSettle();
    await tester.tap(find.text('O magusto'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Apagar'), findsNothing);
    expect(find.text('Reagir'), findsOneWidget);
  });

  testWidgets('juntar uma memória pede o dia, envia-o e deixa juntar outra do mesmo dia', (tester) async {
    await withClock(Clock.fixed(DateTime(2026, 11, 10, 9)), () async {
      final server = _Server();
      await _pump(tester, server, (h) => NewMemoryScreen(household: h));
      await tester.pumpAndSettle();
      FilledButton save() => tester.widget(find.widgetWithText(FilledButton, 'Guardar no álbum'));

      await tester.enterText(find.byType(TextField), 'Os anos do avô');
      await tester.pump();
      expect(save().onPressed, isNull, reason: 'falta o dia');

      await tester.tap(find.text('Quando aconteceu?'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2025'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('15'));
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.text('15 de novembro de 2025'), findsOneWidget);

      await tester.tap(find.text('Guardar e juntar outra'));
      await tester.pumpAndSettle();
      expect(server.sent.single, startsWith('POST /api/households/h1/wall '));
      expect(server.sent.single, contains('name="happenedOn"'));
      expect(server.sent.single, contains('2025-11-15'));
      expect(server.sent.single, contains('Os anos do avô'));
      expect(find.text('Os anos do avô'), findsNothing);
      expect(find.text('15 de novembro de 2025'), findsOneWidget, reason: 'o dia fica para a próxima');
      expect(save().onPressed, isNull);
    });
  });

  testWidgets('um álbum vazio explica como começa', (tester) async {
    await _pump(tester, _Server(), (h) => MemoriesScreen(household: h));
    await tester.pumpAndSettle();
    expect(find.text('O álbum da família começa aqui'), findsOneWidget);
    expect(find.text('Juntar memória'), findsOneWidget);
  });

  test('há quanto tempo foi', () {
    final today = DateTime(2026, 12, 21);
    expect(describeMemoryAge(DateTime(2026, 11, 21), today), 'Há um mês');
    expect(describeMemoryAge(DateTime(2026, 6, 21), today), 'Há 6 meses');
    expect(describeMemoryAge(DateTime(2025, 12, 21), today), 'Há um ano');
    expect(describeMemoryAge(DateTime(1998, 12, 21), today), 'Há 28 anos');
    expect(describeMemoryAge(DateTime(2024, 2, 29), DateTime(2027, 2, 28)), 'Há 3 anos');
    expect(describeMemoryAge(DateTime(2026, 7, 5), DateTime(2027, 1, 5)), 'Há 6 meses');
  });
}
