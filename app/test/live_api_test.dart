// Testes ponta a ponta contra uma API real a correr, com PostgreSQL: os percursos que contam, com duas pessoas e o
// tempo real. Não correm por omissão; o CI corre-os (job "Ponta a ponta").
//
//   KUBICO_API_URL=http://localhost:5281 flutter test test/live_api_test.dart
@Tags(['live'])
library;

import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:kubico/src/api/api_client.dart';
import 'package:kubico/src/api/models.dart';
import 'package:kubico/src/realtime/household_realtime.dart';

/// Duas pessoas numa casa: quem a criou (administrador) e um adulto que entrou por convite.
typedef _Home = ({
  ApiClient admin,
  ApiClient partner,
  String adminId,
  String partnerId,
  String householdId,
  int suffix,
});

Future<_Home> _home(String baseUrl, String tag) async {
  final suffix = DateTime.now().microsecondsSinceEpoch;
  final admin = ApiClient(baseUrl: baseUrl);
  final partner = ApiClient(baseUrl: baseUrl);
  final adminAuth = await admin.register('admin-$tag$suffix@kubico.test', 'palavra-passe-segura', 'Admin');
  admin.accessToken = adminAuth.accessToken;
  final partnerAuth = await partner.register('partner-$tag$suffix@kubico.test', 'palavra-passe-segura', 'Parceiro');
  partner.accessToken = partnerAuth.accessToken;
  final household = await admin.createHousehold('Casa $suffix');
  await partner.acceptInvite((await admin.createInvite(household.id, HouseholdRole.adult)).code);
  return (
    admin: admin,
    partner: partner,
    adminId: adminAuth.user.id,
    partnerId: partnerAuth.user.id,
    householdId: household.id,
    suffix: suffix,
  );
}

/// Um GUID aleatório (versão 4), como os que a app gera para não repetir um pagamento.
String _guid() {
  final random = Random.secure();
  final hex = [for (var i = 0; i < 32; i++) random.nextInt(16).toRadixString(16)];
  hex[12] = '4';
  hex[16] = (8 + random.nextInt(4)).toRadixString(16);
  final s = hex.join();
  return '${s.substring(0, 8)}-${s.substring(8, 12)}-${s.substring(12, 16)}-${s.substring(16, 20)}-${s.substring(20)}';
}

/// O primeiro evento do tipo [T] que chega a [realtime], ou falha passados 10 s.
Future<T> _next<T extends HouseholdEvent>(HouseholdRealtime realtime) =>
    realtime.events.where((e) => e is T).cast<T>().first.timeout(const Duration(seconds: 10));

void main() {
  final baseUrl = Platform.environment['KUBICO_API_URL'];
  final skip = baseUrl == null ? 'Define KUBICO_API_URL para correr contra uma API real.' : null;

  test('entrar com a palavra-passe, renovar a sessão e sair', () async {
    final suffix = DateTime.now().microsecondsSinceEpoch;
    final email = 'entrar$suffix@kubico.test';
    await ApiClient(baseUrl: baseUrl!).register(email, 'palavra-passe-segura', 'Ana');
    final api = ApiClient(baseUrl: baseUrl);

    final auth = await api.login(email, 'palavra-passe-segura');
    api.accessToken = auth.accessToken;
    expect((await api.getMe()).user.displayName, 'Ana');

    final renewed = await api.refreshSession(auth.refreshToken!);
    api.accessToken = renewed.accessToken;
    expect(renewed.refreshToken, isNot(auth.refreshToken!));
    expect((await api.getMe()).user.id, auth.user.id);
    await expectLater(
      api.refreshSession(auth.refreshToken!),
      throwsA(isA<ApiException>()),
      reason: 'o antigo já não serve',
    );
  }, skip: skip);

  test('um evento marcado por um chega ao outro, que escolhe o seu lembrete', () async {
    final home = await _home(baseUrl!, 'e');
    final realtime = HouseholdRealtime(baseUrl: baseUrl, accessToken: () => home.partner.accessToken!);
    await realtime.connect(home.householdId);
    final received = _next<CalendarEventUpserted>(realtime);
    final day = DateTime.now().add(const Duration(days: 2));
    final start = DateTime(day.year, day.month, day.day, 18);

    final dinner = await home.admin.createEvent(
      home.householdId,
      CalendarEventDraft(
        title: 'Jantar',
        start: start,
        end: start.add(const Duration(hours: 2)),
        participantUserIds: [home.adminId, home.partnerId],
        reminderMinutes: const [60],
      ),
    );
    expect((await received).event.id, dinner.id);

    await home.partner.setMyReminder(home.householdId, dinner.id, const [1440]);
    final seen = await home.partner.getCalendar(home.householdId, DateTime(day.year, day.month, day.day), day);
    expect(seen.events[dinner.id]?.reminderMinutes, [60]);
    expect(seen.myReminders[dinner.id], [1440]);
    final slots = await home.admin.findFreeSlots(
      home.householdId,
      people: [home.adminId, home.partnerId],
      minutes: 60,
      from: day,
      to: day,
      firstHour: 18,
      lastHour: 22,
    );
    expect(slots.single.start, start.add(const Duration(hours: 2)), reason: 'livre depois do jantar');
    await realtime.dispose();
  }, skip: skip);

  test('pagar uma conta dividida a dois cria a despesa e avisa o outro', () async {
    final home = await _home(baseUrl!, 'p');
    final realtime = HouseholdRealtime(baseUrl: baseUrl, accessToken: () => home.partner.accessToken!);
    await realtime.connect(home.householdId);
    final today = DateTime.now();

    final created = _next<PaymentsChanged>(realtime);
    await home.admin.savePayment(
      home.householdId,
      PaymentDraft(
        name: 'Internet',
        amountCents: 3990,
        nextDue: today,
        responsibleUserId: home.adminId,
        splitWith: [home.adminId, home.partnerId],
      ),
    );
    await created;
    final due = ((await home.partner.getPayments(
      home.householdId,
    )).due.where((d) => d.name == 'Internet').toList()..sort((a, b) => a.dueDate.compareTo(b.dueDate))).first;

    final paid = _next<PaymentsChanged>(realtime);
    final requestId = _guid();
    final receipt = await home.admin.payPayment(home.householdId, due.paymentId, due.dueDate, requestId: requestId);
    final again = await home.admin.payPayment(home.householdId, due.paymentId, due.dueDate, requestId: requestId);
    await paid;

    expect(receipt.amountCents, 3990);
    expect(again.amountCents, 3990, reason: 'repetir o pedido não paga duas vezes');
    final expenses = await home.partner.getExpenses(home.householdId);
    expect(expenses.expenses.where((e) => e.description == 'Internet'), hasLength(1));
    expect(expenses.balanceOf(home.partnerId), -1995);
    await realtime.dispose();
  }, skip: skip);

  test('um membro recebe em tempo real o artigo que outro adiciona', () async {
    final suffix = DateTime.now().microsecondsSinceEpoch;
    final admin = ApiClient(baseUrl: baseUrl!);
    final partner = ApiClient(baseUrl: baseUrl);

    admin.accessToken = (await admin.register('admin$suffix@kubico.test', 'palavra-passe-segura', 'Admin')).accessToken;
    partner.accessToken = (await partner.register(
      'partner$suffix@kubico.test',
      'palavra-passe-segura',
      'Parceiro',
    )).accessToken;

    final household = await admin.createHousehold('Casa $suffix');
    final invite = await admin.createInvite(household.id, HouseholdRole.adult);
    await partner.acceptInvite(invite.code);
    final list = await admin.createList(household.id, 'Supermercado');

    final realtime = HouseholdRealtime(baseUrl: baseUrl, accessToken: () => partner.accessToken!);
    final received = realtime.events
        .where((e) => e is ShoppingItemUpserted)
        .cast<ShoppingItemUpserted>()
        .first
        .timeout(const Duration(seconds: 10));
    await realtime.connect(household.id);

    await admin.addItem(household.id, list.id, name: 'Café', quantity: '1');

    final event = await received;
    expect(event.item.name, 'Café');
    expect(event.item.listId, list.id);
    await realtime.dispose();
  }, skip: baseUrl == null ? 'Define KUBICO_API_URL para correr contra uma API real.' : false);

  test('tarefa em rotação passa ao membro seguinte e os outros veem em tempo real', () async {
    final suffix = DateTime.now().microsecondsSinceEpoch;
    final admin = ApiClient(baseUrl: baseUrl!);
    final partner = ApiClient(baseUrl: baseUrl);

    final adminAuth = await admin.register('admin-c$suffix@kubico.test', 'palavra-passe-segura', 'Admin');
    admin.accessToken = adminAuth.accessToken;
    final partnerAuth = await partner.register('partner-c$suffix@kubico.test', 'palavra-passe-segura', 'Parceiro');
    partner.accessToken = partnerAuth.accessToken;

    final household = await admin.createHousehold('Casa $suffix');
    final invite = await admin.createInvite(household.id, HouseholdRole.adult);
    await partner.acceptInvite(invite.code);

    final chore = await admin.createChore(
      household.id,
      ChoreDraft(
        title: 'Lixo',
        points: 3,
        dueDate: DateTime.now(),
        recurrence: ChoreRecurrence.weekly,
        rotationUserIds: [adminAuth.user.id, partnerAuth.user.id],
      ),
    );

    final realtime = HouseholdRealtime(baseUrl: baseUrl, accessToken: () => partner.accessToken!);
    final received = realtime.events
        .where((e) => e is ChoreUpserted)
        .cast<ChoreUpserted>()
        .first
        .timeout(const Duration(seconds: 10));
    await realtime.connect(household.id);

    final (chore: updated, :points, activityId: _) = await admin.completeChore(household.id, chore.id);

    expect(points, 3);
    expect(updated.assigneeUserId, partnerAuth.user.id);
    expect((await received).chore.assigneeUserId, partnerAuth.user.id);
    final stats = await partner.getChoreStats(household.id);
    expect(stats.firstWhere((s) => s.userId == adminAuth.user.id).points, 3);
    await realtime.dispose();
  }, skip: baseUrl == null ? 'Define KUBICO_API_URL para correr contra uma API real.' : false);
}
