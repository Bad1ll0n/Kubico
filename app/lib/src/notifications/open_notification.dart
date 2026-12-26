import 'package:flutter/foundation.dart';

import '../api/models.dart';

/// Para onde leva tocar num aviso: a casa e a área (ou o ecrã dos membros, num perfil de criança bloqueado).
@immutable
class NotificationTarget {
  const NotificationTarget({
    required this.householdId,
    this.module,
    this.members = false,
    this.meters = false,
    this.pantry = false,
  });

  final String householdId;
  final HouseholdModule? module;

  /// O ecrã dos membros e convites (por exemplo, para mudar o PIN de uma criança bloqueada).
  final bool members;

  /// Os contadores, por cima dos pagamentos.
  final bool meters;

  /// A despensa, por cima das refeições.
  final bool pantry;

  /// O destino de um aviso pelo tipo (o mesmo nome no servidor, `NotificationKind`, e no `data` do FCM).
  static NotificationTarget? of(String kind, String? householdId) {
    if (householdId == null || householdId.isEmpty) return null;
    return switch (kind) {
      'ChoreAssigned' ||
      'ChoreCompleted' ||
      'ChoreRejected' ||
      'ChoreReminder' ||
      'WeeklySummary' => NotificationTarget(householdId: householdId, module: HouseholdModule.chores),
      'EventAssigned' ||
      'RideAssigned' ||
      'EventReminder' => NotificationTarget(householdId: householdId, module: HouseholdModule.calendar),
      'RewardRequested' ||
      'RewardDecided' ||
      'AllowancePaid' ||
      'AllowanceDue' => NotificationTarget(householdId: householdId, module: HouseholdModule.rewards),
      'PaymentReminder' ||
      'BudgetAlert' => NotificationTarget(householdId: householdId, module: HouseholdModule.expenses),
      'MeterReading' => NotificationTarget(householdId: householdId, module: HouseholdModule.expenses, meters: true),
      'PantryExpiring' => NotificationTarget(householdId: householdId, module: HouseholdModule.meals, pantry: true),
      'ChildPinLocked' => NotificationTarget(householdId: householdId, members: true),
      'HomeReminder' => NotificationTarget(householdId: householdId, module: HouseholdModule.home),
      // Um aviso no mural: abre o Hoje, onde o aviso fixado está no topo.
      // "Cheguei bem" e os pedidos para avisar: também no Hoje.
      'WallAnnouncement' ||
      'CheckIn' ||
      'CheckInRequested' ||
      'MedicationReminder' ||
      'SchoolReminder' ||
      'PollOpened' ||
      'PollClosed' ||
      'PetReminder' => NotificationTarget(householdId: householdId),
      _ => NotificationTarget(householdId: householdId),
    };
  }

  @override
  bool operator ==(Object other) =>
      other is NotificationTarget &&
      other.householdId == householdId &&
      other.module == module &&
      other.members == members &&
      other.meters == meters &&
      other.pantry == pantry;

  @override
  int get hashCode => Object.hash(householdId, module, members, meters, pantry);
}

/// Pedidos para abrir um aviso (tocado no sino da app ou no telemóvel). O ecrã principal ouve-os: muda para a casa
/// e abre a área.
abstract final class OpenNotification {
  static final requested = ValueNotifier<NotificationTarget?>(null);

  static void open(NotificationTarget? target) {
    if (target == null) return;
    // Um novo pedido igual ao anterior também tem de chegar a quem ouve.
    requested.value = null;
    requested.value = target;
  }
}
