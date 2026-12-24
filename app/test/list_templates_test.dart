import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kubico/src/api/api_client.dart';
import 'package:kubico/src/api/models.dart';
import 'package:kubico/src/realtime/household_realtime.dart';
import 'package:kubico/src/shopping/shopping_repository.dart';
import 'package:kubico/src/storage/key_value_store.dart';
import 'package:kubico/src/ui/list_templates_screen.dart';
import 'package:kubico/src/ui/shopping_items_view.dart';
import 'package:provider/provider.dart';

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

class _Server {
  /// Os corpos enviados, por "MÉTODO caminho".
  final sent = <(String, Map<String, dynamic>)>[];
  bool failNextCreate = false;
  bool deleted = false;

  late final client = MockClient((request) async {
    final path = request.url.path;
    if (request.method != 'GET') {
      sent.add((
        '${request.method} $path',
        request.body.isEmpty ? {} : jsonDecode(request.body) as Map<String, dynamic>,
      ));
    }
    switch ((request.method, path)) {
      case ('GET', '/api/households/h1/list-templates'):
        return _json({
          'mine': [
            if (!deleted)
              {
                'id': 't1',
                'name': 'Compras do mês',
                'items': [
                  {'name': 'Arroz', 'quantity': '2 kg', 'category': 'Mercearia'},
                ],
              },
          ],
          'ready': [
            {
              'id': null,
              'name': 'Mala para a praia',
              'items': [
                for (final name in ['Protetor solar', 'Toalhas', 'Chapéus'])
                  {'name': name, 'quantity': null, 'category': null},
              ],
            },
          ],
        });
      case ('DELETE', '/api/households/h1/list-templates/t1'):
        deleted = true;
        return http.Response('', 204);
      case ('POST', '/api/households/h1/lists'):
        if (failNextCreate) {
          failNextCreate = false;
          return _json({'title': 'Falhou.'}, 500);
        }
        return _json({
          'id': sent.last.$2['id'],
          'householdId': 'h1',
          'name': sent.last.$2['name'],
          'itemCount': 2,
          'checkedCount': 0,
        }, 201);
      case ('POST', '/api/households/h1/list-templates'):
        return _json({'id': sent.last.$2['id'], 'name': sent.last.$2['name'], 'items': <Object>[]}, 201);
      case ('GET', '/api/households/h1/lists/l1/items'):
        return _json(<Object>[]);
      default:
        return http.Response('', 404);
    }
  });
}

Future<void> _pump(
  WidgetTester tester,
  _Server server,
  Widget child, {
  Size size = const Size(500, 1200),
  double text = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = text;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearAllTestValues);
  final api = ApiClient(baseUrl: 'http://api', httpClient: server.client)..accessToken = 't';
  final shopping = ShoppingRepository(
    api: api,
    store: MemoryKeyValueStore(),
    retryEvery: const Duration(hours: 1),
    saveDelay: Duration.zero,
  );
  addTearDown(shopping.dispose);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider.value(value: api),
        ChangeNotifierProvider.value(value: shopping),
        Provider.value(
          value: HouseholdRealtime(baseUrl: 'http://api', accessToken: () => 't'),
        ),
      ],
      child: MaterialApp(home: child),
    ),
  );
  await tester.pumpAndSettle();
}

/// Abre os modelos por cima de um ecrã, para se ver o que devolvem.
class _Host extends StatelessWidget {
  const _Host(this.created);

  final List<ShoppingList> created;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: TextButton(
      onPressed: () async {
        final list = await Navigator.of(context)
            .push<ShoppingList>(MaterialPageRoute(builder: (_) => const ListTemplatesScreen(householdId: 'h1')));
        if (list != null) created.add(list);
      },
      child: const Text('abrir'),
    ),
  );
}

void main() {
  testWidgets('cria-se uma lista só com o que se escolheu, e repetir depois de uma falha usa o mesmo id', (
    tester,
  ) async {
    final server = _Server()..failNextCreate = true;
    final created = <ShoppingList>[];
    await _pump(tester, server, _Host(created));
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mala para a praia'));
    await tester.pumpAndSettle();
    expect(find.text('Criar com 3 artigos'), findsOneWidget);

    await tester.tap(find.text('Toalhas'));
    await tester.enterText(find.byType(TextField), 'Praia de domingo');
    await tester.pump();
    await tester.tap(find.text('Criar com 2 artigos'));
    await tester.pumpAndSettle();
    expect(created, isEmpty, reason: 'a primeira tentativa falhou');

    await tester.tap(find.text('Criar com 2 artigos'));
    await tester.pumpAndSettle();
    expect(created.single.name, 'Praia de domingo');
    expect(find.text('abrir'), findsOneWidget, reason: 'volta às listas');
    final posts = [
      for (final (path, body) in server.sent)
        if (path.endsWith('/lists')) body,
    ];
    expect(posts, hasLength(2));
    expect(posts[0]['id'], posts[1]['id']);
    expect([for (final i in posts[1]['items'] as List) (i as Map)['name']], ['Protetor solar', 'Chapéus']);
  });

  testWidgets('sem nome não se cria; tirar tudo e escolher tudo', (tester) async {
    final server = _Server();
    await _pump(tester, server, const _Host([]));
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mala para a praia'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tirar tudo'));
    await tester.enterText(find.byType(TextField), ' ');
    await tester.pump();
    await tester.tap(find.text('Criar lista vazia'));
    await tester.pumpAndSettle();
    expect(find.text('Escreve o nome da lista.'), findsOneWidget);
    expect(server.sent, isEmpty);
    await tester.tap(find.text('Escolher tudo'));
    await tester.pump();
    expect(find.text('Criar com 3 artigos'), findsOneWidget);
  });

  testWidgets('um modelo da casa apaga-se depois de confirmar; os prontos não', (tester) async {
    final server = _Server();
    await _pump(tester, server, const ListTemplatesScreen(householdId: 'h1'));
    expect(find.byTooltip('Apagar modelo'), findsOneWidget);
    await tester.tap(find.byTooltip('Apagar modelo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apagar'));
    await tester.pumpAndSettle();
    expect(server.sent.single.$1, 'DELETE /api/households/h1/list-templates/t1');
    expect(find.text('Compras do mês'), findsNothing);
    expect(find.textContaining('Ainda não guardaram nenhum'), findsOneWidget);
  });

  const list = ShoppingList(id: 'l1', householdId: 'h1', name: 'Supermercado', itemCount: 2, checkedCount: 0);

  testWidgets('quem não gere as Compras não guarda modelos', (tester) async {
    await _pump(
      tester,
      _Server(),
      const Scaffold(
        body: ShoppingItemsView(householdId: 'h1', list: list),
      ),
    );
    await tester.tap(find.byTooltip('Mais opções da lista'));
    await tester.pumpAndSettle();
    expect(find.text('Artigos que se repetem'), findsOneWidget);
    expect(find.text('Guardar como modelo'), findsNothing);
  });

  testWidgets('quem gere as Compras guarda a lista como modelo', (tester) async {
    final server = _Server();
    await _pump(
      tester,
      server,
      const Scaffold(
        body: ShoppingItemsView(householdId: 'h1', list: list, canManage: true),
      ),
    );
    await tester.tap(find.byTooltip('Mais opções da lista'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Guardar como modelo'));
    await tester.pumpAndSettle();
    final field = find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField));
    await tester.enterText(field, 'Compras do mês');
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();
    final (path, body) = server.sent.single;
    expect(path, 'POST /api/households/h1/list-templates');
    expect((body['name'], body['listId']), ('Compras do mês', 'l1'));
    expect(find.text('Modelo «Compras do mês» guardado.'), findsOneWidget);
  });

  testWidgets('cabe num telemóvel pequeno com letra a 200 %', (tester) async {
    await _pump(tester, _Server(), const _Host([]), size: const Size(360, 740), text: 2);
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(find.text('Mala para a praia'), 100, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('Mala para a praia'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
