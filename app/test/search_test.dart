import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kubico/src/api/api_client.dart';
import 'package:kubico/src/api/models.dart';
import 'package:kubico/src/ui/search_screen.dart';
import 'package:provider/provider.dart';

void main() {
  const household = HouseholdSummary(id: 'h1', name: 'Casa', role: HouseholdRole.admin);
  final asked = <String>[];
  SearchHit? opened;

  Future<void> pump(WidgetTester tester, Future<Object> Function(String query) answer, {double textScale = 1}) async {
    asked.clear();
    opened = null;
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final api = ApiClient(
      baseUrl: 'http://api',
      httpClient: MockClient((request) async {
        // O que se escreve vai no corpo, nunca no endereço.
        expect((request.method, request.url.toString()), ('POST', 'http://api/api/households/h1/search'));
        final query = (jsonDecode(request.body) as Map)['query'] as String;
        asked.add(query);
        return http.Response.bytes(
          utf8.encode(jsonEncode(await answer(query))),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    )..accessToken = 't';
    await tester.pumpWidget(
      Provider.value(
        value: api,
        child: MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async => opened = await Navigator.push<SearchHit>(
                context,
                MaterialPageRoute(builder: (_) => const SearchScreen(household: household)),
              ),
              child: const Text('abrir'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
  }

  Future<void> type(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField), text);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
  }

  final hits = {
    'hits': [
      {'kind': 'Event', 'id': 'e1', 'title': 'Dentista', 'date': '2026-11-10', 'time': '15:00:00', 'detail': 'Clínica'},
      {'kind': 'Payment', 'id': 'p1', 'title': 'Seguro do dentista', 'date': '2026-11-20', 'amountCents': 1250},
      {'kind': 'Item', 'id': 'i1', 'title': 'Fio dentário', 'detail': 'Farmácia', 'listId': 'l1', 'isDone': true},
      {'kind': 'Futuro', 'id': 'x', 'title': 'De uma versão mais nova'},
    ],
    'hasMore': true,
  };

  testWidgets('mostra o que encontrou por áreas e devolve o que se tocou', (tester) async {
    await withClock(Clock.fixed(DateTime(2026, 11, 4, 10)), () async {
      await pump(tester, (_) async => hits);
      expect(find.text('O que procuras?'), findsOneWidget);
      await type(tester, 'dent');
      expect(asked, ['dent']);
      expect(find.text('Eventos'), findsOneWidget);
      expect(find.text('Terça-feira, 10 de novembro · 15:00 · Clínica'), findsOneWidget);
      expect(find.textContaining('Próximo: Sexta-feira, 20 de novembro · 12,50'), findsOneWidget);
      expect(find.text('Farmácia · No carrinho'), findsOneWidget);
      expect(find.text('De uma versão mais nova'), findsNothing);
      expect(find.textContaining('Há mais do que cabe aqui'), findsOneWidget);
      await tester.tap(find.text('Fio dentário'));
      await tester.pumpAndSettle();
      expect((opened?.kind, opened?.listId), (SearchKind.item, 'l1'));
    });
  });

  testWidgets('nada encontrado, uma letra só e limpar', (tester) async {
    await pump(tester, (_) async => {'hits': <Object>[], 'hasMore': false});
    await type(tester, 'x');
    expect(asked, isEmpty);
    await type(tester, 'xpto');
    expect(find.text('Não encontrei «xpto»'), findsOneWidget);
    await tester.tap(find.byTooltip('Limpar'));
    await tester.pumpAndSettle();
    expect(find.text('O que procuras?'), findsOneWidget);
  });

  testWidgets('uma resposta atrasada não tapa a mais recente', (tester) async {
    await pump(tester, (query) async {
      if (query == 'den') await Future<void>.delayed(const Duration(seconds: 2));
      return {
        'hits': [
          {'kind': 'Chore', 'id': query, 'title': 'Resposta a $query'},
        ],
      };
    });
    await tester.enterText(find.byType(TextField), 'den');
    await tester.pump(const Duration(milliseconds: 350));
    await type(tester, 'dentista');
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('Resposta a dentista'), findsOneWidget);
    expect(find.text('Resposta a den'), findsNothing);
  });

  testWidgets('aguenta letra a 200 %', (tester) async {
    await pump(tester, (_) async => hits, textScale: 2);
    await type(tester, 'dent');
    expect(tester.takeException(), isNull);
    expect(find.text('Dentista'), findsOneWidget);
  });
}
