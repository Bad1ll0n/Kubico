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
import 'package:kubico/src/ui/wall_screen.dart';
import 'package:provider/provider.dart';

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Map<String, dynamic> _post(
  String id,
  String author,
  String text, {
  bool pinned = false,
  List<Map<String, String>> reactions = const [],
}) => {
  'id': id,
  'authorUserId': author,
  'text': text,
  'hasPhoto': false,
  'isPinned': pinned,
  'createdAt': '2026-11-04T09:00:00Z',
  'reactions': reactions,
};

void main() {
  testWidgets('o mural mostra o aviso fixado, as mensagens e as reações, e publica e reage', (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final sent = <String>[];
    String? published;
    String? reaction;
    final client = MockClient((request) async {
      final path = request.url.path;
      if (path == '/api/households/h1') {
        return _json({
          'id': 'h1',
          'name': 'Casa',
          'timeZoneId': 'Europe/Lisbon',
          'myRole': 'Adult',
          'members': [
            {'userId': 'mum', 'displayName': 'Mãe', 'role': 'Admin', 'color': '#4F7CAC'},
            {'userId': 'kid', 'displayName': 'Rita', 'role': 'Child', 'color': '#E07A5F'},
          ],
        });
      }
      if (request.method == 'GET' && path == '/api/households/h1/wall/') {
        return _json({
          'pinned': [_post('p1', 'mum', 'Sábado há almoço na avó.', pinned: true)],
          'posts': [
            _post(
              'p2',
              'kid',
              'Tive 5 a matemática!',
              reactions: [
                {'userId': 'mum', 'emoji': '🎉'},
              ],
            ),
          ],
          'hasMore': false,
        });
      }
      sent.add('${request.method} $path');
      if (request.method == 'POST' && path == '/api/households/h1/wall') {
        published = request.body;
        return _json(_post('p3', 'me', 'Olá'), 201);
      }
      if (path == '/api/households/h1/wall/p2/reaction') {
        reaction = (jsonDecode(request.body) as Map<String, dynamic>)['emoji'] as String?;
        return _json(_post('p2', 'kid', 'Tive 5 a matemática!'));
      }
      return http.Response('', 404);
    });
    final api = ApiClient(baseUrl: 'http://api', httpClient: client);
    final session = SessionController(api: api, store: MemoryTokenStore())
      ..user = const User(id: 'me', email: 'pai@kubico.test', displayName: 'Pai');

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider.value(value: api),
          ChangeNotifierProvider.value(value: session),
          Provider.value(
            value: HouseholdRealtime(baseUrl: 'http://api', accessToken: () => 't'),
          ),
        ],
        child: const MaterialApp(
          home: WallScreen(
            household: HouseholdSummary(id: 'h1', name: 'Casa', role: HouseholdRole.adult),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Sábado há almoço na avó.'), findsOneWidget);
    expect(find.text('Aviso'), findsOneWidget, reason: 'o fixado diz que é um aviso');
    expect(find.text('Tive 5 a matemática!'), findsOneWidget);
    expect(find.text('Rita'), findsOneWidget);
    expect(find.text('🎉 1'), findsOneWidget);
    expect(find.text('Fixar como aviso (toda a casa recebe)'), findsOneWidget, reason: 'um adulto pode fixar');

    // Publicar: vai com o id escolhido na app e o texto.
    await tester.enterText(find.byType(TextField), 'Olá');
    await tester.tap(find.byTooltip('Publicar'));
    await tester.pumpAndSettle();
    expect(sent, contains('POST /api/households/h1/wall'));
    expect(published, contains('name="text"'));
    expect(published, contains('Olá'));
    expect(published, contains('name="id"'));

    // Reagir à mensagem da Rita.
    await tester.tap(find.text('Reagir').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('❤️'));
    await tester.pumpAndSettle();
    expect(reaction, '❤️');
  });

  testWidgets('uma criança não vê a opção de fixar avisos', (tester) async {
    final client = MockClient((request) async {
      if (request.url.path == '/api/households/h1') {
        return _json({'id': 'h1', 'name': 'Casa', 'timeZoneId': 'Europe/Lisbon', 'myRole': 'Child', 'members': []});
      }
      return _json({'pinned': [], 'posts': [], 'hasMore': false});
    });
    final api = ApiClient(baseUrl: 'http://api', httpClient: client);
    final session = SessionController(api: api, store: MemoryTokenStore())
      ..user = const User(id: 'kid', email: null, displayName: 'Rita', isChildProfile: true);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider.value(value: api),
          ChangeNotifierProvider.value(value: session),
          Provider.value(
            value: HouseholdRealtime(baseUrl: 'http://api', accessToken: () => 't'),
          ),
        ],
        child: const MaterialApp(
          home: WallScreen(
            household: HouseholdSummary(id: 'h1', name: 'Casa', role: HouseholdRole.child),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('O mural ainda está vazio'), findsOneWidget);
    expect(find.text('Fixar como aviso (toda a casa recebe)'), findsNothing);
  });

  test('um aviso do mural ou do "Cheguei bem" abre a casa no Hoje', () {
    for (final kind in ['WallAnnouncement', 'CheckIn', 'CheckInRequested']) {
      expect(NotificationTarget.of(kind, 'h1'), const NotificationTarget(householdId: 'h1'), reason: kind);
    }
  });
}
