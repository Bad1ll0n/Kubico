import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kubico/src/api/api_client.dart';
import 'package:kubico/src/session/session_controller.dart';
import 'package:kubico/src/session/token_store.dart';
import 'package:kubico/src/ui/auth_screen.dart';
import 'package:provider/provider.dart';

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  testWidgets('quem se esqueceu da palavra-passe recebe um código e volta a entrar com a nova', (tester) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final sent = <String, Map<String, dynamic>>{};
    final api = ApiClient(
      baseUrl: 'http://api',
      httpClient: MockClient((request) async {
        final body = request.body.isEmpty ? <String, dynamic>{} : jsonDecode(request.body) as Map<String, dynamic>;
        sent[request.url.path] = body;
        return switch (request.url.path) {
          '/api/auth/password/forgot' => http.Response('', 202),
          '/api/auth/password/reset' when body['code'] == '12345678' => http.Response('', 204),
          '/api/auth/password/reset' => _json({'title': 'O código não é válido ou já expirou. Pede um novo.'}, 400),
          _ => http.Response('', 404),
        };
      }),
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider.value(value: api),
          ChangeNotifierProvider.value(
            value: SessionController(api: api, store: MemoryTokenStore()),
          ),
        ],
        child: const MaterialApp(home: AuthScreen()),
      ),
    );
    await tester.enterText(find.widgetWithText(TextFormField, 'Email'), 'mae@kubico.test');
    await tester.tap(find.text('Esqueceste-te da palavra-passe?'));
    await tester.pumpAndSettle();

    // O email já vem escrito; a ajuda para o PIN e a verificação em dois passos está no mesmo ecrã.
    expect(find.text('Uma criança esqueceu-se do PIN'), findsOneWidget);
    await tester.tap(find.text('Enviar código'));
    await tester.pumpAndSettle();
    expect(sent['/api/auth/password/forgot'], {'email': 'mae@kubico.test'});

    await tester.enterText(find.widgetWithText(TextFormField, 'Código do email'), '00000000');
    await tester.enterText(find.widgetWithText(TextFormField, 'Palavra-passe nova'), 'nova-palavra');
    await tester.enterText(find.widgetWithText(TextFormField, 'Repete a palavra-passe nova'), 'outra-coisa');
    await tester.tap(find.text('Mudar a palavra-passe'));
    await tester.pumpAndSettle();
    expect(find.text('As palavras-passe não são iguais.'), findsOneWidget);
    expect(sent.containsKey('/api/auth/password/reset'), isFalse);

    await tester.enterText(find.widgetWithText(TextFormField, 'Repete a palavra-passe nova'), 'nova-palavra');
    await tester.tap(find.text('Mudar a palavra-passe'));
    await tester.pumpAndSettle();
    expect(find.text('O código não é válido ou já expirou. Pede um novo.'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextFormField, 'Código do email'), '12345678');
    await tester.tap(find.text('Mudar a palavra-passe'));
    await tester.pumpAndSettle();

    expect(sent['/api/auth/password/reset'], {
      'email': 'mae@kubico.test',
      'code': '12345678',
      'newPassword': 'nova-palavra',
    });
    expect(find.text('Palavra-passe mudada. Já podes entrar.'), findsOneWidget);
    expect(find.text('Entrar'), findsOneWidget, reason: 'voltou ao ecrã de entrada');
  });
}
