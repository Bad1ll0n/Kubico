import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubico/src/realtime/household_realtime.dart';
import 'package:kubico/src/realtime/live_loader.dart';

void main() {
  testWidgets('só conta a resposta mais recente, e uma falha deixa o que já se via com um aviso', (tester) async {
    final answers = <Completer<String>>[];
    final loader = LiveLoader<String>(
      realtime: HouseholdRealtime(baseUrl: 'http://api', accessToken: () => 't'),
      when: (_) => false,
      fetch: () => (answers..add(Completer())).last.future,
    );
    addTearDown(loader.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LiveLoaderView(loader: loader, builder: (_, data) => Text(data)),
        ),
      ),
    );
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    unawaited(loader.load());
    answers[1].complete('nova');
    await tester.pump();
    answers[0].complete('velha');
    await tester.pump();
    expect(find.text('nova'), findsOneWidget, reason: 'a resposta do primeiro pedido chegou tarde');

    unawaited(loader.load());
    answers[2].completeError(Exception('falhou'));
    await tester.pump();
    await tester.pump();
    expect(find.text('nova'), findsOneWidget);
    expect(find.textContaining('Não foi possível atualizar'), findsOneWidget);

    await tester.tap(find.text('Tentar de novo'));
    answers[3].complete('mais nova');
    await tester.pump();
    await tester.pump();
    expect(find.text('mais nova'), findsOneWidget);
    expect(find.textContaining('Não foi possível atualizar'), findsNothing);
  });
}
