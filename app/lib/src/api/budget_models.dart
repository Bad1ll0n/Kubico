import 'package:flutter/material.dart';

import '../l10n/strings.dart';

/// As categorias das despesas (para o orçamento do mês). O nome em [wire] é o que vai para a API.
enum SpendingCategory {
  groceries('Groceries', 'Supermercado', Icons.local_grocery_store_rounded),
  home('Home', 'Casa', Icons.chair_rounded),
  bills('Bills', 'Contas da casa', Icons.bolt_rounded),
  transport('Transport', 'Transportes', Icons.directions_car_rounded),
  health('Health', 'Saúde', Icons.medical_services_rounded),
  education('Education', 'Educação', Icons.school_rounded),
  leisure('Leisure', 'Lazer', Icons.attractions_rounded),
  restaurants('Restaurants', 'Restaurantes', Icons.restaurant_rounded),
  clothing('Clothing', 'Roupa', Icons.checkroom_rounded),
  kids('Kids', 'Crianças', Icons.child_care_rounded),
  other('Other', 'Outros', Icons.category_rounded);

  const SpendingCategory(this.wire, this._label, this.icon);

  final String wire;
  final String _label;
  final IconData icon;

  String get label => _label.tr;

  /// A de uma despesa (sem categoria, ou uma antiga com texto livre, é "Outros").
  static SpendingCategory of(String? value) =>
      SpendingCategory.values.where((c) => c.wire == value).firstOrNull ?? SpendingCategory.other;
}

/// O gasto de uma categoria no mês e o limite, se houver.
class CategorySpending {
  const CategorySpending({required this.category, required this.spentCents, required this.limitCents});

  final SpendingCategory category;
  final int spentCents;
  final int? limitCents;

  /// De 0 a 1 (ou mais, se passou); null sem limite.
  double? get used => limitCents == null || limitCents == 0 ? null : spentCents / limitCents!;

  factory CategorySpending.fromJson(Map<String, dynamic> json) => CategorySpending(
    category: SpendingCategory.of(json['category'] as String?),
    spentCents: json['spentCents'] as int,
    limitCents: json['limitCents'] as int?,
  );
}

/// O orçamento de um mês.
class BudgetMonth {
  const BudgetMonth({
    required this.month,
    required this.categories,
    required this.spentCents,
    required this.limitCents,
  });

  final DateTime month;
  final List<CategorySpending> categories;
  final int spentCents;
  final int? limitCents;

  factory BudgetMonth.fromJson(Map<String, dynamic> json) => BudgetMonth(
    month: DateTime.parse(json['month'] as String),
    categories: [for (final c in json['categories'] as List) CategorySpending.fromJson(c as Map<String, dynamic>)],
    spentCents: json['spentCents'] as int,
    limitCents: json['limitCents'] as int?,
  );
}

class SavingsMovement {
  const SavingsMovement({
    required this.id,
    required this.userId,
    required this.amountCents,
    required this.note,
    required this.date,
  });

  final String id;
  final String userId;
  final int amountCents;
  final String? note;
  final DateTime date;

  factory SavingsMovement.fromJson(Map<String, dynamic> json) => SavingsMovement(
    id: json['id'] as String,
    userId: json['userId'] as String,
    amountCents: json['amountCents'] as int,
    note: json['note'] as String?,
    date: DateTime.parse(json['date'] as String),
  );
}

/// Um objetivo de poupança da família ou o mealheiro de uma pessoa ([ownerUserId]).
class SavingsGoal {
  const SavingsGoal({
    required this.id,
    required this.name,
    required this.targetCents,
    required this.savedCents,
    required this.ownerUserId,
    required this.deadline,
    required this.recent,
  });

  final String id;
  final String name;
  final int targetCents;
  final int savedCents;
  final String? ownerUserId;
  final DateTime? deadline;
  final List<SavingsMovement> recent;

  double get progress => targetCents == 0 ? 0 : (savedCents / targetCents).clamp(0, 1).toDouble();

  bool get reached => savedCents >= targetCents;

  factory SavingsGoal.fromJson(Map<String, dynamic> json) => SavingsGoal(
    id: json['id'] as String,
    name: json['name'] as String,
    targetCents: json['targetCents'] as int,
    savedCents: json['savedCents'] as int,
    ownerUserId: json['ownerUserId'] as String?,
    deadline: json['deadline'] == null ? null : DateTime.parse(json['deadline'] as String),
    recent: [for (final m in json['recent'] as List) SavingsMovement.fromJson(m as Map<String, dynamic>)],
  );
}
