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
import 'package:kubico/src/shopping/shopping_repository.dart';
import 'package:kubico/src/storage/key_value_store.dart';
import 'package:kubico/src/ui/design/house.dart';
import 'package:kubico/src/ui/design/screen_awake.dart';
import 'package:kubico/src/ui/kitchen_panel.dart';
import 'package:kubico/src/ui/quick_add.dart';
import 'package:kubico/src/ui/theme.dart';
import 'package:kubico/src/ui/today_view.dart';
import 'package:provider/provider.dart';

http.Response _json(Object body) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

/// Terça, 10/11/2026: a Mãe, a Rita (criança) e o Rui (fora), um evento com conflito, tarefas de hoje e em atraso,
/// uma lista com compras e um pedido de recompensa à espera.
class _Server {
  _Server({required this.me, required this.role, this.pickUp = 'mae', this.meetingDue = false, this.care = false});

  /// A Avó fica com a Rita esta noite, e a escola tem um calendário de fora.
  final bool care;

  final bool meetingDue;

  /// Quem vai buscar a Rita à natação.
  final String? pickUp;
  final String me;
  final String role;
  final requests = <String>[];

  Map<String, dynamic> _member(String id, String name, String role, String color) => {
    'userId': id,
    'displayName': name,
    'role': role,
    'color': color,
    'isChildProfile': role == 'Child',
  };

  Map<String, dynamic> _chore(String id, String title, String? assignee, String due, {int points = 0}) => {
    'id': id,
    'householdId': 'h1',
    'title': title,
    'notes': null,
    'points': points,
    'dueDate': due,
    'recurrence': 'None',
    'assigneeUserId': assignee,
    'rotationUserIds': <String>[],
    'isDone': false,
    'updatedAt': '2026-11-01T10:00:00Z',
  };

  late final client = MockClient((request) async {
    final path = request.url.path;
    queries.add(request.url.query);
    requests.add('${request.method} $path${request.body.isEmpty ? '' : ' ${request.body}'}');
    if (request.method == 'POST' && path.endsWith('/items')) {
      final item = jsonDecode(request.body) as Map<String, dynamic>;
      return _json({
        ...item,
        'listId': 'l1',
        'isChecked': false,
        'addedByUserId': me,
        'createdAt': '2026-11-10T09:00:00Z',
        'updatedAt': '2026-11-10T09:00:00Z',
      });
    }
    return _respond(path);
  });

  final queries = <String>[];

  /// A resposta de uma área, já descodificada (para compor o /today).
  Object? _read(String path) => jsonDecode(utf8.decode(_respond(path).bodyBytes));

  http.Response _respond(String path) {
    return switch (path) {
      '/api/households/h1/today' => _json({
        'meetingDue': meetingDue,
        'care': [
          if (care)
            {
              'id': 's1',
              'caregiverUserId': null,
              'caregiverName': 'Avó',
              'startsAt': '2026-11-10T19:00:00Z',
              'endsAt': '2026-11-10T23:00:00Z',
              'childIds': ['rita'],
              'notes': null,
              'isOpen': true,
            },
        ],
        'household': _read('/api/households/h1'),
        'absences': _read('/api/households/h1/absences'),
        'chores': _read('/api/households/h1/chores'),
        'calendar': {
          ..._read('/api/households/h1/events') as Map<String, dynamic>,
          if (care)
            'outside': [
              {'title': 'Magusto', 'startDate': '2026-11-10', 'endDate': '2026-11-10', 'calendar': 'Escola'},
            ],
        },
        'lists': _read('/api/households/h1/lists'),
        'rewards': _read('/api/households/h1/rewards'),
        'payments': role == 'Child'
            ? null
            : [
                if (role != 'Child') ...[
                  {
                    'paymentId': 'p1',
                    'name': 'Renda',
                    'category': 'Energy',
                    'dueDate': '2026-11-08',
                    'amountCents': 75000,
                    'isEstimate': false,
                    'state': 'Overdue',
                    'isPersonal': false,
                    'responsibleUserId': 'mae',
                    'canPay': true,
                  },
                  {
                    'paymentId': 'p2',
                    'name': 'Ginásio',
                    'category': 'Energy',
                    'dueDate': '2026-11-12',
                    'amountCents': 2990,
                    'isEstimate': false,
                    'state': 'Upcoming',
                    'isPersonal': true,
                    'responsibleUserId': null,
                    'canPay': true,
                  },
                  {
                    'paymentId': 'p3',
                    'name': 'Seguro do carro',
                    'category': 'Energy',
                    'dueDate': '2026-11-11',
                    'amountCents': 24000,
                    'isEstimate': false,
                    'state': 'Upcoming',
                    'isPersonal': false,
                    'responsibleUserId': 'rui',
                    'canPay': true,
                  },
                ],
              ],
        'medications': [
          {
            'medicationId': 'm1',
            'userId': 'rita',
            'name': 'Xarope',
            'dose': '5 ml',
            'date': '2026-11-10',
            'time': '20:00',
            'takenAt': null,
            'takenByUserId': null,
          },
        ],
        'memories': [
          {
            'id': 'w1',
            'authorUserId': 'rita',
            'text': 'O primeiro dia de escola',
            'hasPhoto': false,
            'createdAt': '2026-11-01T10:00:00Z',
            'memoryDate': '2023-11-10',
            'isMemory': true,
          },
        ],
        'polls': [
          {
            'id': 'v1',
            'createdByUserId': 'rita',
            'question': 'O que jantamos?',
            'options': ['Piza', 'Sopa'],
            'isOpen': true,
            'votes': <Object>[],
          },
        ],
        'pets': [
          {
            'id': 'rex',
            'name': 'Rex',
            'species': 'Dog',
            'mealsPerDay': 2,
            'care': [
              {'id': 'pc1', 'kind': 'Vaccine', 'title': 'Raiva', 'nextDate': '2026-11-08', 'every': 1, 'unit': 'Year'},
            ],
            'records': <Object>[],
            'meals': [
              {'number': 1, 'userId': 'rita', 'at': '2026-11-10T08:10:00Z'},
            ],
          },
        ],
        'school': [
          {
            'userId': 'rita',
            'lessons': [
              {'day': 'Monday', 'start': '08:30', 'end': '10:00', 'subject': 'Matemática', 'room': null},
              {'day': 'Monday', 'start': '10:20', 'end': '13:00', 'subject': 'Inglês', 'room': null},
            ],
            'work': [
              {
                'id': 'sw1',
                'userId': 'rita',
                'kind': 'Homework',
                'subject': 'Português',
                'title': 'Ficha 3',
                'dueDate': '2020-01-02',
                'notes': null,
                'result': null,
                'doneAt': null,
                'createdByUserId': 'rita',
              },
            ],
          },
        ],
        'savings': [
          if (me == 'rita')
            {
              'id': 'g1',
              'name': 'Bicicleta',
              'targetCents': 12000,
              'savedCents': 3000,
              'ownerUserId': 'rita',
              'deadline': null,
              'recent': [],
            },
        ],
        'checkIns': [
          {'id': 'k1', 'userId': 'rita', 'place': 'School', 'label': null, 'createdAt': '2026-11-10T08:42:00Z'},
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
      }),
      '/api/households/h1/check-ins' => _json({}),
      '/api/me' => _json({
        'user': {
          'id': me,
          'email': null,
          'displayName': me == 'mae' ? 'Mãe Silva' : 'Rita',
          'isChildProfile': me != 'mae',
        },
        'households': [
          {'id': 'h1', 'name': 'Casa', 'role': role},
        ],
      }),
      '/api/households/h1' => _json({
        'id': 'h1',
        'name': 'Casa',
        'myRole': role,
        'members': [
          _member('mae', 'Mãe Silva', 'Admin', '#2F64A8'),
          _member('rita', 'Rita', 'Child', '#A9500B'),
          _member('rui', 'Rui', 'Adult', '#2E7550'),
        ],
      }),
      '/api/households/h1/absences' => _json([
        {'id': 'a1', 'userId': 'rui', 'startDate': '2026-11-09', 'endDate': '2026-11-12', 'reason': null},
      ]),
      '/api/households/h1/chores' => _json([
        _chore('c1', 'Pôr a mesa', 'rita', '2026-11-10', points: 5),
        _chore('c2', 'Regar as plantas', 'mae', '2026-11-08'),
        _chore('c3', 'Tirar o lixo', null, '2026-11-10'),
        _chore('c4', 'Aspirar', 'mae', '2026-11-12'),
      ]),
      '/api/households/h1/events' => _json({
        'events': [
          {
            'id': 'e1',
            'householdId': 'h1',
            'title': 'Natação',
            'isAllDay': false,
            'startsAt': '2026-11-10T17:30:00Z',
            'endsAt': '2026-11-10T18:30:00Z',
            'participantUserIds': ['rita'],
            'pickUpUserId': pickUp,
            'updatedAt': '2026-11-01T10:00:00Z',
          },
        ],
        'occurrences': [
          {
            'eventId': 'e1',
            'occurrenceDate': '2026-11-10',
            'startsAt': '2026-11-10T17:30:00Z',
            'endsAt': '2026-11-10T18:30:00Z',
            'startDate': null,
            'endDate': null,
            'conflictUserIds': ['mae'],
          },
        ],
        'holidays': <Object>[],
      }),
      '/api/households/h1/lists' => _json([
        {'id': 'l1', 'householdId': 'h1', 'name': 'Supermercado', 'itemCount': 14, 'checkedCount': 6},
        {'id': 'l2', 'householdId': 'h1', 'name': 'Farmácia', 'itemCount': 2, 'checkedCount': 2},
      ]),
      '/api/households/h1/rewards' => _json({
        'rewards': [
          {'id': 'r1', 'householdId': 'h1', 'title': 'Gelado', 'cost': 50, 'updatedAt': '2026-11-01T10:00:00Z'},
        ],
        'redemptions': [
          {
            'id': 'x1',
            'householdId': 'h1',
            'rewardId': 'r1',
            'userId': 'rita',
            'rewardTitle': 'Gelado',
            'points': 50,
            'status': 'Pending',
            'requestedAt': '2026-11-09T18:00:00Z',
            'updatedAt': '2026-11-09T18:00:00Z',
          },
        ],
        'points': [
          {
            'userId': 'rita',
            'displayName': 'Rita',
            'color': '#A9500B',
            'earned': 30,
            'spent': 0,
            'reserved': 0,
            'available': 30,
          },
          {
            'userId': 'mae',
            'displayName': 'Mãe',
            'color': '#2F64A8',
            'earned': 0,
            'spent': 0,
            'reserved': 0,
            'available': 0,
          },
        ],
      }),
      '/api/households/h1/lists/l1/items' => _json([
        for (final (id, name) in [('i1', 'Bananas'), ('i2', 'Leite')])
          {
            'id': id,
            'listId': 'l1',
            'name': name,
            'quantity': null,
            'category': null,
            'isChecked': false,
            'addedByUserId': 'mae',
            'createdAt': '2026-11-01T10:00:00Z',
            'updatedAt': '2026-11-01T10:00:00Z',
          },
      ]),
      '/api/households/h1/chores/c1/complete' => _json({
        'chore': {..._chore('c1', 'Pôr a mesa', 'rita', '2026-11-10', points: 5), 'isDone': true},
        'pointsEarned': 5,
      }),
      '/api/households/h1/chores/c3/complete' => _json({
        'chore': {..._chore('c3', 'Tirar o lixo', null, '2026-11-10'), 'isDone': true},
        'pointsEarned': 0,
        'activityId': 7,
      }),
      '/api/households/h1/activity/7/undo' => http.Response('', 204),
      '/api/households/h1/polls/v1/vote' => http.Response('', 204),
      '/api/households/h1/pets/rex/meals/2' => http.Response('', 204),
      _ => http.Response('', 404),
    };
  }
}

Future<List<HouseholdModule>> _pump(WidgetTester tester, _Server server, {double textScale = 1}) async {
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  tester.view.physicalSize = Size(textScale > 1 ? 360 : 500, textScale > 1 ? 6000 : 3000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final api = ApiClient(baseUrl: 'http://api', httpClient: server.client)..accessToken = 't';
  final session = SessionController(api: api, store: MemoryTokenStore());
  await session.refresh();
  final shopping = ShoppingRepository(api: api, store: MemoryKeyValueStore(), saveDelay: Duration.zero);
  await shopping.restore();
  addTearDown(shopping.dispose);
  final opened = <HouseholdModule>[];
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        Provider.value(value: api),
        ChangeNotifierProvider.value(value: session),
        ChangeNotifierProvider.value(value: shopping),
        Provider.value(
          value: HouseholdRealtime(baseUrl: 'http://api', accessToken: () => 't'),
        ),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: TodayView(household: session.currentHousehold!, onOpen: opened.add),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return opened;
}

void main() {
  final morning = DateTime(2026, 11, 10, 9);

  testWidgets('o Hoje de um adulto: quem está fora, a agenda com o conflito, as tarefas e o que espera aprovação', (
    tester,
  ) async {
    await withClock(Clock.fixed(morning), () async {
      final semantics = tester.ensureSemantics();
      final server = _Server(me: 'mae', role: 'Admin');
      final opened = await _pump(tester, server);

      expect(find.text('Bom dia, Mãe'), findsOneWidget);
      expect(find.text('• Hoje há jantar fora'), findsOneWidget, reason: 'os recados da casa aparecem no Hoje (F4-12)');
      expect(server.requests.where((r) => r.startsWith('GET /api/households/h1')), [
        'GET /api/households/h1/today',
      ], reason: 'um só pedido para o ecrã todo (F4-19)');
      // O Rui está fora: o avatar leva o selo e o leitor de ecrã di-lo.
      expect(find.byIcon(Icons.flight_takeoff_rounded), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp(r'Rui \(fora\)')), findsOneWidget);
      semantics.dispose();
      expect(find.text('Natação'), findsOneWidget);
      expect(find.text('Há um conflito neste evento.'), findsOneWidget);
      expect(find.text('vais buscar'), findsOneWidget, reason: 'a boleia diz porque está na minha agenda');
      expect(find.text('As minhas tarefas'), findsOneWidget);
      expect(find.text('Regar as plantas'), findsOneWidget);
      expect(
        find.textContaining('Atrasada desde'),
        findsOneWidget,
        reason: 'diz qual é e desde quando, na própria linha',
      );

      // O que é dos outros está recolhido.
      expect(find.text('Pôr a mesa'), findsNothing);
      expect(find.text('O resto da casa'), findsOneWidget);
      expect(find.text('1 tarefa'), findsOneWidget);
      await tester.tap(find.text('O resto da casa'));
      await tester.pumpAndSettle();
      expect(find.text('Pôr a mesa'), findsOneWidget);
      expect(find.text('Aspirar'), findsNothing, reason: 'é para daqui a dois dias');
      expect(find.text('Supermercado'), findsOneWidget);
      expect(find.text('8 por comprar'), findsNWidgets(2), reason: 'na lista e na divisão das Compras');
      expect(find.text('Farmácia'), findsNothing, reason: 'já está tudo comprado');
      expect(find.text('À espera de ti'), findsOneWidget);

      await tester.tap(find.text('Supermercado'));
      expect(opened, [HouseholdModule.shopping]);
    });
  });

  testWidgets('o Hoje diz quem fica com as crianças e o que vem dos calendários de fora', (tester) async {
    await withClock(Clock.fixed(morning), () async {
      await _pump(tester, _Server(me: 'mae', role: 'Admin', care: true));
      expect(find.text('Avó fica com: Rita'), findsOneWidget);
      expect(find.textContaining('ver a folha'), findsOneWidget);
      expect(find.text('Magusto'), findsOneWidget);
      expect(find.text('Dia todo · Escola'), findsOneWidget);
    });
  });

  testWidgets('no dia da reunião da semana, o Hoje convida a começá-la', (tester) async {
    await withClock(Clock.fixed(morning), () async {
      await _pump(tester, _Server(me: 'mae', role: 'Admin', meetingDue: true));
      expect(find.text('Reunião da semana'), findsOneWidget);
      expect(find.text('Começar'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await _pump(tester, _Server(me: 'mae', role: 'Admin'));
      expect(find.text('Reunião da semana'), findsNothing);
    });
  });

  testWidgets('o Hoje de uma criança: as suas tarefas e os pontos até à recompensa, sem aprovações', (tester) async {
    await withClock(Clock.fixed(morning), () async {
      await _pump(tester, _Server(me: 'rita', role: 'Child'));

      expect(find.text('Bom dia, Rita'), findsOneWidget);
      expect(find.text('Mãe vai buscar-te'), findsOneWidget);
      expect(find.text('O resto da casa'), findsNothing, reason: 'as tarefas dos outros não são com ela');
      expect(find.text('As minhas tarefas'), findsOneWidget);
      expect(find.text('Pôr a mesa'), findsOneWidget);
      expect(find.text('Tirar o lixo'), findsOneWidget, reason: 'é de qualquer pessoa');
      expect(find.text('Regar as plantas'), findsNothing, reason: 'é da Mãe');
      expect(find.text('Faltam 20 para «Gelado»'), findsOneWidget);
      expect(find.text('O meu mealheiro'), findsOneWidget);
      expect(find.text('Aulas das 08:30 às 13:00'), findsOneWidget);
      expect(find.text('Português: Ficha 3'), findsOneWidget);
      expect(find.text('Trabalho de casa · era para 2 de janeiro'), findsOneWidget);
      expect(find.text('30,00 € / 120,00 € · faltam 90,00 €'), findsOneWidget);
      expect(find.text('À espera de ti'), findsNothing);
    });
  });

  testWidgets('a casa: cada divisão diz o que lá há e abre a área; a criança vê os Prémios em vez das Contas', (
    tester,
  ) async {
    final house = find.byType(HouseView);
    Map<String, bool> rooms() => {
      for (final r in tester.widget<HouseView>(house).rooms) '${r.title}: ${r.status}': r.lit,
    };
    await withClock(Clock.fixed(morning), () async {
      final opened = await _pump(tester, _Server(me: 'mae', role: 'Admin'));
      expect(rooms().keys.map((r) => r.split(':').first), ['Tarefas', 'Compras', 'Contas', 'Calendário']);
      expect(rooms(), containsPair('Compras: 8 por comprar', true));
      final lit = rooms().values.where((l) => l).length;
      expect(find.text('Há $lit divisões acesas à tua espera.'), findsOneWidget);
      await tester.tap(find.descendant(of: house, matching: find.text('Compras')));
      expect(opened, [HouseholdModule.shopping]);

      await tester.pumpWidget(const SizedBox());
      await _pump(tester, _Server(me: 'rita', role: 'Child'));
      expect(rooms().keys.map((r) => r.split(':').first), contains('Prémios'));
      expect(rooms().keys.map((r) => r.split(':').first), isNot(contains('Contas')));
    });
  });

  testWidgets('a casa no leitor de ecrã: cada divisão é um botão com o nome e o estado', (tester) async {
    final handle = tester.ensureSemantics();
    await withClock(Clock.fixed(morning), () async {
      await _pump(tester, _Server(me: 'mae', role: 'Admin'));
      expect(
        tester.getSemantics(find.bySemanticsLabel(RegExp(r'^Compras\n8 por comprar$'))),
        matchesSemantics(
          label: 'Compras\n8 por comprar',
          isButton: true,
          hasTapAction: true,
          hasFocusAction: true,
          isFocusable: true,
        ),
      );
    });
    handle.dispose();
  });

  testWidgets('o círculo conclui a tarefa no próprio Hoje e dá para desfazer', (tester) async {
    await withClock(Clock.fixed(morning), () async {
      final server = _Server(me: 'mae', role: 'Admin');
      final opened = await _pump(tester, server);

      await tester.tap(find.byTooltip('Marcar «Tirar o lixo» como feita'));
      await tester.pumpAndSettle();
      expect(opened, isEmpty, reason: 'não salta para as Tarefas');
      expect(server.requests, contains('POST /api/households/h1/chores/c3/complete'));
      expect(find.text('Feito!'), findsOneWidget);

      await tester.tap(find.text('Desfazer'));
      await tester.pumpAndSettle();
      expect(server.requests, contains('POST /api/households/h1/activity/7/undo'));
      expect(server.requests.last, 'GET /api/households/h1/today');
    });
  });

  testWidgets('o Hoje mostra os pagamentos que são comigo, com o atraso assinalado, e leva ao Dinheiro', (
    tester,
  ) async {
    await withClock(Clock.fixed(morning), () async {
      final opened = await _pump(tester, _Server(me: 'mae', role: 'Admin'));
      expect(find.text('Venceu a 08/11'), findsOneWidget);
      expect(find.text('750,00 €'), findsOneWidget);
      expect(find.text('Vence a 12/11'), findsOneWidget);
      expect(find.text('Seguro do carro'), findsNothing, reason: 'trata o Rui');
      await tester.tap(find.text('Renda'));
      expect(opened, [HouseholdModule.expenses]);
    });
  });

  testWidgets('"Cheguei bem": mostra quem já chegou e avisa a casa com um toque', (tester) async {
    await withClock(Clock.fixed(morning), () async {
      final server = _Server(me: 'mae', role: 'Admin');
      await _pump(tester, server);
      expect(find.text('Rita chegou à escola'), findsOneWidget);

      await tester.scrollUntilVisible(find.widgetWithText(FilledButton, 'Cheguei bem'), 200);
      await tester.tap(find.widgetWithText(FilledButton, 'Cheguei bem'));
      await tester.pumpAndSettle();
      expect(find.text('A casa recebe um aviso. Não se partilha a tua localização.'), findsOneWidget);
      await tester.tap(find.text('Trabalho'));
      await tester.tap(find.text('Avisar a casa'));
      await tester.pumpAndSettle();
      final sent = server.requests.singleWhere((r) => r.startsWith('POST /api/households/h1/check-ins'));
      expect(sent, contains('"place":"Work"'));
      expect(sent, contains('"id":'));
      expect(find.text('A casa já sabe que chegaste.'), findsOneWidget);
    });
  });

  test('quem chegou lê-se na pessoa certa', () {
    final mine = CheckIn(id: 'k', userId: 'u', place: CheckInPlace.other, label: 'Natação', at: DateTime(2026));
    expect(mine.arrived, 'chegou: Natação');
    expect(mine.arrivedMine, 'Chegaste: Natação');
    expect(
      CheckIn(id: 'k', userId: 'u', place: CheckInPlace.school, label: null, at: DateTime(2026)).arrivedMine,
      'Chegaste à escola',
    );
  });

  testWidgets('os medicamentos de hoje: o de uma criança aparece ao adulto e marca-se ali mesmo', (tester) async {
    await withClock(Clock.fixed(morning), () async {
      final server = _Server(me: 'mae', role: 'Admin');
      await _pump(tester, server);
      expect(find.text('Medicamentos de hoje'), findsOneWidget);
      expect(find.text('Rita: Xarope (5 ml)'), findsOneWidget);
      expect(find.text('Às 20:00'), findsOneWidget);
      await tester.ensureVisible(
        find.descendant(of: find.byKey(const ValueKey('medications')), matching: find.byType(Checkbox)),
      );
      await tester.tap(find.descendant(of: find.byKey(const ValueKey('medications')), matching: find.byType(Checkbox)));
      await tester.pumpAndSettle();
      expect(server.requests, contains('PUT /api/households/h1/health/medications/m1/doses/2026-11-10/20:00'));
    });
  });

  testWidgets('"Neste dia" traz as memórias de outros anos e abre-as', (tester) async {
    await withClock(Clock.fixed(morning), () async {
      await _pump(tester, _Server(me: 'mae', role: 'Admin'));
      expect(find.text('Neste dia'), findsOneWidget);
      expect(find.text('Há 3 anos'), findsOneWidget);
      await tester.ensureVisible(find.text('O primeiro dia de escola'));
      await tester.tap(find.text('O primeiro dia de escola'));
      await tester.pumpAndSettle();
      expect(find.text('10 de novembro de 2023'), findsOneWidget);
      expect(find.text('Juntada por Rita'), findsOneWidget);
    });
  });

  testWidgets('vota-se no Hoje com um toque', (tester) async {
    await withClock(Clock.fixed(morning), () async {
      final server = _Server(me: 'mae', role: 'Admin');
      await _pump(tester, server);
      expect(find.text('O que jantamos?'), findsOneWidget);
      await tester.ensureVisible(find.text('Sopa'));
      await tester.tap(find.text('Sopa'));
      await tester.pumpAndSettle();
      expect(server.requests, contains('PUT /api/households/h1/polls/v1/vote {"choices":[1]}'));
    });
  });

  testWidgets('os animais: quem deu de comer, a vacina em atraso e dar a próxima refeição', (tester) async {
    await withClock(Clock.fixed(morning), () async {
      final server = _Server(me: 'mae', role: 'Admin');
      await _pump(tester, server);
      expect(find.textContaining('Comeu 1 de 2 vezes · Rita, às '), findsOneWidget);
      expect(find.text('Rex: Raiva'), findsOneWidget);
      expect(find.text('Por fazer há 2 dias'), findsOneWidget);
      await tester.ensureVisible(find.byTooltip('Marcar que Rex já comeu'));
      await tester.tap(find.byTooltip('Marcar que Rex já comeu'));
      await tester.pumpAndSettle();
      expect(server.requests, contains('PUT /api/households/h1/pets/rex/meals/2'));
      expect(find.text('Rex já comeu.'), findsOneWidget);
    });
  });

  testWidgets('um evento só dos outros fica no resto da casa', (tester) async {
    await withClock(Clock.fixed(morning), () async {
      await _pump(tester, _Server(me: 'mae', role: 'Admin', pickUp: 'rui'));
      expect(find.text('Nada marcado para ti hoje.'), findsOneWidget);
      expect(find.text('Natação'), findsNothing);
      expect(find.text('1 evento · 1 tarefa'), findsOneWidget);
    });
  });

  testWidgets('"Juntar" escrito de uma vez: vários artigos, e um evento já preenchido', (tester) async {
    await withClock(Clock.fixed(morning), () async {
      final server = _Server(me: 'mae', role: 'Admin');
      await _pump(tester, server);
      await tester.tap(find.text('Juntar'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'tomate, cebola e 2 leite');
      await tester.pumpAndSettle();
      // O que não faz sentido para uma frase sai da frente.
      expect(find.text('Votação'), findsNothing);
      await tester.tap(find.text('tomate · cebola · 2 leite'));
      await tester.pumpAndSettle();
      // Há duas listas: falta só dizer em qual.
      await tester.tap(find.widgetWithText(FilledButton, 'Juntar'));
      await tester.pumpAndSettle();
      expect(find.text('3 artigos ficaram na lista «Supermercado».'), findsOneWidget);
      expect(server.requests.where((r) => r.startsWith('POST /api/households/h1/lists/l1/items')), hasLength(3));

      // O aviso sai de cima do botão ao fim de uns segundos.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Juntar'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'cinema com a Rita amanhã 21h');
      await tester.pumpAndSettle();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextField, 'Cinema'), findsOneWidget);
      expect(find.text('21:00'), findsOneWidget);
      expect(find.text('22:00'), findsOneWidget);
    });
  });

  testWidgets('"Juntar" põe um artigo na lista sem sair do Hoje; só oferece o que cada um pode fazer', (tester) async {
    await withClock(Clock.fixed(morning), () async {
      final server = _Server(me: 'mae', role: 'Admin');
      await _pump(tester, server);

      await tester.tap(find.text('Juntar'));
      await tester.pumpAndSettle();
      for (final option in ['Evento', 'Tarefa', 'Artigo para comprar', 'Despesa', 'Escrever ou fotografar']) {
        expect(find.text(option), findsOneWidget);
      }
      await tester.tap(find.text('Artigo para comprar'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Café');
      await tester.tap(find.widgetWithText(FilledButton, 'Juntar'));
      await tester.pumpAndSettle();
      expect(find.text('«Café» ficou na lista «Supermercado».'), findsOneWidget);
      expect(
        server.requests.where((r) => r.startsWith('POST /api/households/h1/lists/l1/items') && r.contains('Café')),
        hasLength(1),
      );
    });
    expect(quickAddsFor(const HouseholdSummary(id: 'h1', name: 'Casa', role: HouseholdRole.child)), [
      QuickAdd.event,
      QuickAdd.item,
      QuickAdd.poll,
    ]);
    expect(
      quickAddsFor(const HouseholdSummary(id: 'h1', name: 'Casa', role: HouseholdRole.guest)),
      contains(QuickAdd.item),
    );
    expect(
      quickAddsFor(const HouseholdSummary(id: 'h1', name: 'Casa', role: HouseholdRole.guest)),
      isNot(contains(QuickAdd.event)),
    );
  });

  testWidgets('com a letra a 200 %, a hora vai por baixo do título e nada transborda', (tester) async {
    await withClock(Clock.fixed(morning), () async {
      await _pump(tester, _Server(me: 'mae', role: 'Admin'), textScale: 2);
      expect(tester.takeException(), isNull);
      expect(find.text('A minha agenda'), findsOneWidget);
      // As divisões ficam umas por baixo das outras, com a largura toda.
      final house = find.byType(HouseView);
      double top(String room) => tester.getTopLeft(find.descendant(of: house, matching: find.text(room))).dy;
      expect(top('Compras'), greaterThan(top('Tarefas')));
      final time = find.textContaining(RegExp(r'^\d\d:30'));
      expect(tester.getTopLeft(time).dy, greaterThanOrEqualTo(tester.getBottomLeft(find.text('Natação')).dy));
    });
  });

  Future<void> pumpPanel(WidgetTester tester, _Server server) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final api = ApiClient(baseUrl: 'http://api', httpClient: server.client)..accessToken = 't';
    final session = SessionController(api: api, store: MemoryTokenStore());
    await session.refresh();
    final shopping = ShoppingRepository(api: api, store: MemoryKeyValueStore(), saveDelay: Duration.zero);
    addTearDown(shopping.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider.value(value: api),
          ChangeNotifierProvider.value(value: session),
          ChangeNotifierProvider.value(value: shopping),
          Provider.value(
            value: HouseholdRealtime(baseUrl: 'http://api', accessToken: () => 't'),
          ),
        ],
        child: MaterialApp(home: KitchenPanelScreen(household: session.currentHousehold!)),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('o painel de cozinha: agenda, tarefas, compras e pontos; conclui-se dizendo quem fez', (tester) async {
    final awake = <bool>[];
    final original = ScreenAwake.toggle;
    ScreenAwake.toggle = (on) async => awake.add(on);
    addTearDown(() => ScreenAwake.toggle = original);

    await withClock(Clock.fixed(DateTime(2026, 11, 10, 10, 5)), () async {
      final server = _Server(me: 'mae', role: 'Admin');
      await pumpPanel(tester, server);
      expect(awake, [true], reason: 'o ecrã fica ligado enquanto o painel está aberto');

      expect(server.queries, contains('audience=household'), reason: 'toda a casa vê este ecrã (5F)');

      expect(find.text('10:05'), findsOneWidget);
      expect(find.text('Natação'), findsOneWidget);
      expect(find.text('Supermercado'), findsOneWidget, reason: 'a lista com mais por comprar');
      expect(find.text('Bananas'), findsOneWidget);
      expect(find.text('Pôr a mesa'), findsOneWidget);

      await tester.tap(find.byTooltip('Marcar «Pôr a mesa» como feita'));
      await tester.pumpAndSettle();
      expect(find.text('Quem fez «Pôr a mesa»?'), findsOneWidget);
      await tester.tap(find.text('Rita').last);
      await tester.pumpAndSettle();

      expect(server.requests, contains('POST /api/households/h1/chores/c1/complete {"doneByUserId":"rita"}'));
      await tester.pumpWidget(const SizedBox());
      expect(awake, [true, false], reason: 'ao sair, o ecrã volta a poder apagar-se');
    });
  });

  testWidgets('"Quem és?" no painel: as tarefas ficam em nome de quem escolheu, durante 2 minutos', (tester) async {
    var now = DateTime(2026, 11, 10, 10, 5);
    await withClock(Clock(() => now), () async {
      final server = _Server(me: 'mae', role: 'Admin');
      await pumpPanel(tester, server);

      await tester.tap(find.byKey(const ValueKey('who-rita')));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Rita está a usar o painel'), findsOneWidget);

      await tester.tap(find.byTooltip('Marcar «Pôr a mesa» como feita'));
      await tester.pumpAndSettle();
      expect(find.text('Quem fez «Pôr a mesa»?'), findsNothing, reason: 'já se sabe quem está a usar o painel');
      expect(server.requests, contains('POST /api/households/h1/chores/c1/complete {"doneByUserId":"rita"}'));

      // Passados 2 minutos sem mexer, o painel volta a ser de todos.
      now = now.add(const Duration(minutes: 3));
      await tester.pump(const Duration(seconds: 21));
      expect(find.bySemanticsLabel('Rita está a usar o painel'), findsNothing);
      expect(find.bySemanticsLabel('Sou Rita'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('à noite o painel mostra só o relógio e o primeiro evento de amanhã', (tester) async {
    await withClock(Clock.fixed(DateTime(2026, 11, 9, 23, 30)), () async {
      await pumpPanel(tester, _Server(me: 'mae', role: 'Admin'));

      expect(find.text('23:30'), findsOneWidget);
      expect(find.textContaining('Natação'), findsOneWidget);
      expect(find.text('Agenda'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
