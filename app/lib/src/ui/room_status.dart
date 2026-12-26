import 'package:flutter/material.dart';

import '../api/models.dart';
import '../l10n/strings.dart';
import 'design/house.dart';
import 'theme.dart';

/// O que se passa numa divisão ("2 por fazer") e se está acesa, à espera desta pessoa.
typedef RoomState = ({String text, bool lit});

/// O estado das divisões: as contas são as mesmas na casa do Hoje e no topo de cada área, para nunca dizerem coisas
/// diferentes.
abstract final class RoomStatus {
  static RoomState _of(int count, String busy, String quiet) => (text: count > 0 ? busy : quiet, lit: count > 0);

  /// As tarefas de hoje e em atraso, da pessoa ou de quem calhar. As feitas sem rede ([queued]) já não contam.
  static bool isDueFor(Chore c, {required String? me, required DateTime today, Set<String> queued = const {}}) =>
      isDue(c, today: today, queued: queued) && (c.assigneeUserId == null || c.assigneeUserId == me);

  static bool isDue(Chore c, {required DateTime today, Set<String> queued = const {}}) =>
      !c.isDone && !queued.contains(c.id) && c.dueDate != null && !c.dueDate!.isAfter(today) && c.isAvailableOn(today);

  static RoomState chores(
    Iterable<Chore> all, {
    required String? me,
    required DateTime today,
    Set<String> queued = const {},
  }) {
    final due = all.where((c) => isDueFor(c, me: me, today: today, queued: queued)).length;
    return _of(due, '$due por fazer'.tr, 'tudo feito'.tr);
  }

  static RoomState shopping(Iterable<ShoppingList> lists) {
    final toBuy = lists.fold(0, (sum, l) => sum + l.pendingCount);
    return _of(toBuy, '$toBuy por comprar'.tr, 'nada em falta'.tr);
  }

  /// Os pagamentos que são com a pessoa, em atraso ou nos próximos 7 dias.
  static RoomState money(Iterable<DuePayment> due, {required String? me, required DateTime today}) {
    final limit = DateTime(today.year, today.month, today.day + 7);
    final bills = due.where((p) => p.concerns(me) && !p.dueDate.isAfter(limit)).length;
    return _of(bills, '$bills por pagar'.tr, 'em dia'.tr);
  }

  /// Os eventos de hoje da pessoa ou da casa toda.
  static RoomState calendar(CalendarRange calendar, {required String? me, required DateTime today}) {
    final events = calendar.on(today).where((o) {
      final event = calendar.events[o.eventId];
      return event != null && (event.isForWholeHouse || event.concerns(me));
    }).length;
    final outside = calendar.outsideOn(today).where((event) => event.userId == null || event.userId == me).length;
    return _of(events + outside, '${events + outside} hoje'.tr, 'dia livre'.tr);
  }

  static RoomState rewards(RewardsOverview overview, {required String? me}) {
    final points = overview.pointsOf(me)?.available ?? 0;
    final within = overview.rewards.where((r) => r.cost <= points).length;
    return _of(within, 'já podes escolher'.tr, pointsText(points));
  }

  /// Uma área aberta diz ao topo do ecrã principal o que lá se passa. Fora dele (num ecrã próprio), não faz nada.
  static void report(BuildContext context, String householdId, HouseRoomKind kind, RoomState state) {
    final statuses = context.getInheritedWidgetOfExactType<RoomStatusScope>()?.statuses;
    if (statuses == null || statuses.value[(householdId, kind)] == state.text) return;
    // Chama-se ao desenhar a área: o topo redesenha-se logo a seguir.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (context.mounted) statuses.value = {...statuses.value, (householdId, kind): state.text};
    });
  }
}

typedef RoomStatuses = ValueNotifier<Map<(String, HouseRoomKind), String>>;

/// Leva o estado das áreas até ao topo do ecrã principal.
class RoomStatusScope extends InheritedWidget {
  const RoomStatusScope({required this.statuses, required super.child, super.key});

  final RoomStatuses statuses;

  @override
  bool updateShouldNotify(RoomStatusScope old) => old.statuses != statuses;
}
