import 'dart:convert';
import 'dart:typed_data';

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
import 'package:kubico/src/ui/pdf_preview_screen.dart';
import 'package:kubico/src/ui/home_area_screen.dart';
import 'package:provider/provider.dart';

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

class _Server {
  final requests = <String>[];

  late final client = MockClient((request) async {
    final path = request.url.path;
    final body = utf8.decode(request.bodyBytes, allowMalformed: true);
    if (request.method != 'GET') requests.add('${request.method} ${request.url.path} $body');
    return switch ((request.method, path)) {
      ('GET', '/api/me') => _json({
        'user': {'id': 'mae', 'email': 'mae@kubico.test', 'displayName': 'Mãe', 'isChildProfile': false},
        'households': [
          {'id': 'h1', 'name': 'Casa', 'role': 'Admin'},
        ],
      }),
      ('GET', '/api/households/h1') => _json({
        'id': 'h1',
        'name': 'Casa',
        'timeZoneId': 'Europe/Lisbon',
        'myRole': 'Admin',
        'members': [
          {'userId': 'mae', 'displayName': 'Mãe', 'role': 'Admin', 'color': '#2F64A8', 'isChildProfile': false},
        ],
      }),
      ('GET', '/api/households/h1/home') => _json({
        'appliances': [
          {
            'id': 'a1',
            'name': 'Carro',
            'kind': 'Car',
            'room': null,
            'brand': null,
            'model': null,
            'purchasedOn': null,
            'warrantyUntil': null,
            'plate': 'AA-00-BB',
            'firstRegistration': '2020-05-10',
            'nextIuc': '2027-10-01',
            'nextInspection': '2028-05-10',
            'notes': null,
            'maintenance': [
              {'id': 'm1', 'title': 'Revisão', 'intervalDays': 365, 'lastDone': null, 'nextDue': '2027-01-10'},
            ],
            'files': [
              {'id': 'f1', 'fileName': 'fatura.pdf', 'contentType': 'application/pdf', 'size': 9},
            ],
          },
        ],
        'documents': [
          {
            'id': 'd1',
            'kind': 'Passport',
            'name': 'Passaporte da Mãe',
            'ownerUserId': 'mae',
            'hasNumber': true,
            'expiresOn': '2028-01-01',
            'files': <Object>[],
          },
        ],
        'notes': [
          {
            'id': 'n1',
            'text': 'Hoje há jantar fora',
            'until': null,
            'createdByUserId': 'mae',
            'createdAt': '2026-11-10T09:00:00Z',
          },
        ],
        'contacts': [
          {'id': 'c1', 'name': 'Dr. Silva', 'role': 'Médico', 'phone': '210000000', 'notes': null, 'birthday': null},
        ],
        'birthdays': [
          {'name': 'Avó', 'date': '2026-11-12'},
        ],
        'irsReminders': true,
      }),
      ('GET', '/api/households/h1/home/documents/d1/number') => _json({'number': 'P999'}),
      ('PUT', '/api/households/h1/home/documents/d1') => _json({}),
      ('GET', '/api/households/h1/home/files/f1') => http.Response.bytes(
        utf8.encode('%PDF-1.4 '),
        200,
        headers: {'content-type': 'application/pdf'},
      ),
      ('POST', _) => _json({}, 201),
      ('DELETE', _) => http.Response('', 204),
      _ => http.Response('', 404),
    };
  });
}

Future<void> _pump(WidgetTester tester, _Server server) async {
  tester.view.physicalSize = const Size(600, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final api = ApiClient(baseUrl: 'http://api', httpClient: server.client)..accessToken = 't';
  final session = SessionController(api: api, store: MemoryTokenStore());
  await session.refresh();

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
        home: HomeAreaScreen(
          pickFile: (_, {required pdf}) async => (
            bytes: Uint8List.fromList(utf8.encode(pdf ? '%PDF-1.4' : 'imagem')),
            name: pdf ? 'apolice.pdf' : 'foto.jpg',
            mediaType: pdf ? 'application/pdf' : 'image/jpeg',
          ),
          household: const HouseholdSummary(id: 'h1', name: 'Casa', role: HouseholdRole.admin),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  test('os avisos da Casa abrem a área Casa', () {
    expect(NotificationTarget.of('HomeReminder', 'h1')?.module, HouseholdModule.home);
  });

  testWidgets('a casa mostra recados, o carro com o IUC e a inspeção, o cofre e os aniversários', (tester) async {
    final server = _Server();
    await _pump(tester, server);

    expect(find.text('Hoje há jantar fora'), findsOneWidget);

    await tester.tap(find.text('Equipamentos'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Carro'));
    await tester.pumpAndSettle();
    expect(find.text('IUC: paga-se em outubro de 2027'), findsOneWidget);
    expect(find.textContaining('a 1.ª prestação é em julho'), findsOneWidget);
    expect(find.text('Próxima inspeção: 10/5/2028'), findsOneWidget);
    await tester.tap(find.text('Feita'));
    await tester.pumpAndSettle();
    expect(server.requests.last, 'POST /api/households/h1/home/appliances/a1/maintenance/m1/done ');

    // O PDF abre-se dentro da app (o PDFium não corre nos testes: um visualizador falso mostra o que recebeu).
    PdfPreviewScreen.debugViewer = (bytes, name) => Text('PDF $name com ${bytes.length} bytes');
    addTearDown(() => PdfPreviewScreen.debugViewer = null);
    await tester.tap(find.text('fatura.pdf'));
    await tester.pumpAndSettle();
    expect(find.text('PDF fatura.pdf com 9 bytes'), findsOneWidget);
    expect(find.byTooltip('Guardar no dispositivo'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Documentos'));
    await tester.pumpAndSettle();
    // O número não está à vista: pede-se para o ver.
    expect(find.textContaining('P999'), findsNothing);
    await tester.tap(find.byTooltip('Ver o número'));
    await tester.pumpAndSettle();
    expect(find.text('P999'), findsOneWidget);
    await tester.tap(find.text('Fechar'));
    await tester.pumpAndSettle();

    // Ao mudar, o número vem preenchido; vazio, apaga-se.
    await tester.tap(find.text('Passaporte da Mãe'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'P999'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'P999'), '');
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();
    expect(server.requests.last, startsWith('PUT /api/households/h1/home/documents/d1 '));
    expect(server.requests.last, contains('"number":""'));

    await tester.tap(find.text('Contactos'));
    await tester.pumpAndSettle();
    expect(find.text('Avó'), findsOneWidget);
    expect(find.text('Dr. Silva'), findsOneWidget);
  });

  testWidgets('um documento leva ficheiros, e apagar (equipamento, documento, contacto, ficheiro) pede confirmação', (
    tester,
  ) async {
    final server = _Server();
    await _pump(tester, server);

    await tester.tap(find.text('Documentos'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Juntar fotografia ou PDF'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Escolher um PDF'));
    await tester.pumpAndSettle();
    expect(server.requests.single, startsWith('POST /api/households/h1/home/files '));
    expect(server.requests.single, contains('apolice.pdf'));

    Future<void> deleteVia(Finder button, String confirm, String path) async {
      final before = server.requests.length;
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(server.requests, hasLength(before), reason: 'primeiro pergunta');
      await tester.tap(find.widgetWithText(FilledButton, confirm));
      await tester.pumpAndSettle();
      expect(server.requests.last, 'DELETE /api/households/h1/home/$path ');
    }

    await tester.tap(find.text('Passaporte da Mãe'));
    await tester.pumpAndSettle();
    await deleteVia(find.text('Apagar o documento'), 'Apagar', 'documents/d1');

    await tester.tap(find.text('Contactos'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dr. Silva'));
    await tester.pumpAndSettle();
    await deleteVia(find.text('Apagar o contacto'), 'Apagar', 'contacts/c1');

    await tester.ensureVisible(find.text('Equipamentos'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Equipamentos'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Carro'));
    await tester.pumpAndSettle();
    await deleteVia(find.byTooltip('Apagar o ficheiro'), 'Apagar', 'files/f1');
    await deleteVia(find.text('Tirar'), 'Tirar', 'appliances/a1');
  });
}
