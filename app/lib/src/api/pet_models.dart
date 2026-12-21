import 'package:flutter/material.dart' show IconData, Icons;

import '../l10n/strings.dart';

enum PetSpecies {
  dog('Dog', 'Cão', Icons.pets_rounded),
  cat('Cat', 'Gato', Icons.pets_rounded),
  rabbit('Rabbit', 'Coelho', Icons.cruelty_free_rounded),
  bird('Bird', 'Pássaro', Icons.flutter_dash_rounded),
  fish('Fish', 'Peixe', Icons.water_rounded),
  other('Other', 'Outro animal', Icons.pets_rounded);

  const PetSpecies(this.wire, this._label, this.icon);

  final String wire;
  final String _label;
  final IconData icon;

  String get label => _label.tr;

  static PetSpecies of(String? wire) => values.firstWhere((s) => s.wire == wire, orElse: () => other);
}

enum PetCareUnit {
  day('Day'),
  week('Week'),
  month('Month'),
  year('Year');

  const PetCareUnit(this.wire);

  final String wire;

  static PetCareUnit of(String? wire) => values.firstWhere((u) => u.wire == wire, orElse: () => month);

  /// "Todos os meses", "De 3 em 3 meses".
  String describe(int every) => switch ((this, every)) {
    (day, 1) => 'Todos os dias'.tr,
    (week, 1) => 'Todas as semanas'.tr,
    (month, 1) => 'Todos os meses'.tr,
    (year, 1) => 'Todos os anos'.tr,
    (day, _) => 'De $every em $every dias'.tr,
    (week, _) => 'De $every em $every semanas'.tr,
    (month, _) => 'De $every em $every meses'.tr,
    (year, _) => 'De $every em $every anos'.tr,
  };
}

/// O tipo de cuidado, com a repetição habitual (só uma sugestão: quem marca muda-a).
enum PetCareKind {
  vaccine('Vaccine', 'Vacina', Icons.vaccines_rounded, (1, PetCareUnit.year)),
  deworming('Deworming', 'Desparasitação', Icons.bug_report_rounded, (3, PetCareUnit.month)),
  vet('Vet', 'Veterinário', Icons.medical_services_rounded, null),
  medicine('Medicine', 'Medicamento', Icons.medication_rounded, null),
  grooming('Grooming', 'Banho e tosquia', Icons.content_cut_rounded, (2, PetCareUnit.month)),
  food('Food', 'Comprar ração', Icons.shopping_bag_rounded, (1, PetCareUnit.month)),
  weight('Weight', 'Peso', Icons.monitor_weight_rounded, (1, PetCareUnit.month)),
  other('Other', 'Outro cuidado', Icons.event_available_rounded, null);

  const PetCareKind(this.wire, this._label, this.icon, this.usual);

  final String wire;
  final String _label;
  final IconData icon;
  final (int, PetCareUnit)? usual;

  String get label => _label.tr;

  static PetCareKind of(String? wire) => values.firstWhere((k) => k.wire == wire, orElse: () => other);
}

/// Um cuidado por fazer, com a data da próxima vez.
class PetCare {
  const PetCare({
    required this.id,
    required this.kind,
    required this.title,
    required this.nextDate,
    this.every,
    this.unit = PetCareUnit.month,
  });

  factory PetCare.fromJson(Map<String, dynamic> json) => PetCare(
    id: json['id'] as String,
    kind: PetCareKind.of(json['kind'] as String?),
    title: json['title'] as String,
    nextDate: DateTime.parse(json['nextDate'] as String),
    every: json['every'] as int?,
    unit: PetCareUnit.of(json['unit'] as String?),
  );

  final String id;
  final PetCareKind kind;
  final String title;
  final DateTime nextDate;

  /// De quanto em quanto tempo (null: só uma vez).
  final int? every;
  final PetCareUnit unit;
}

/// O que já se fez: uma vacina, uma consulta, o peso.
class PetRecord {
  const PetRecord({
    required this.id,
    required this.kind,
    required this.title,
    required this.date,
    this.weightGrams,
    this.notes,
  });

  factory PetRecord.fromJson(Map<String, dynamic> json) => PetRecord(
    id: json['id'] as String,
    kind: PetCareKind.of(json['kind'] as String?),
    title: json['title'] as String,
    date: DateTime.parse(json['date'] as String),
    weightGrams: json['weightGrams'] as int?,
    notes: json['notes'] as String?,
  );

  final String id;
  final PetCareKind kind;
  final String title;
  final DateTime date;
  final int? weightGrams;
  final String? notes;
}

/// Uma refeição de hoje já dada, e por quem.
class PetMeal {
  const PetMeal({required this.number, required this.userId, required this.at});

  factory PetMeal.fromJson(Map<String, dynamic> json) => PetMeal(
    number: json['number'] as int,
    userId: json['userId'] as String,
    at: DateTime.parse(json['at'] as String).toLocal(),
  );

  final int number;
  final String userId;
  final DateTime at;
}

class Pet {
  const Pet({
    required this.id,
    required this.name,
    required this.species,
    this.breed,
    this.birthDate,
    this.chip,
    this.vetName,
    this.vetPhone,
    this.food,
    this.notes,
    this.mealsPerDay = 0,
    this.care = const [],
    this.records = const [],
    this.meals = const [],
  });

  factory Pet.fromJson(Map<String, dynamic> json) => Pet(
    id: json['id'] as String,
    name: json['name'] as String,
    species: PetSpecies.of(json['species'] as String?),
    breed: json['breed'] as String?,
    birthDate: switch (json['birthDate']) {
      final String date => DateTime.parse(date),
      _ => null,
    },
    chip: json['chip'] as String?,
    vetName: json['vetName'] as String?,
    vetPhone: json['vetPhone'] as String?,
    food: json['food'] as String?,
    notes: json['notes'] as String?,
    mealsPerDay: json['mealsPerDay'] as int? ?? 0,
    care: [for (final c in json['care'] as List? ?? const []) PetCare.fromJson(c as Map<String, dynamic>)],
    records: [for (final r in json['records'] as List? ?? const []) PetRecord.fromJson(r as Map<String, dynamic>)],
    meals: [for (final m in json['meals'] as List? ?? const []) PetMeal.fromJson(m as Map<String, dynamic>)],
  );

  final String id;
  final String name;
  final PetSpecies species;
  final String? breed;
  final DateTime? birthDate;
  final String? chip;
  final String? vetName;
  final String? vetPhone;
  final String? food;
  final String? notes;

  /// Quantas vezes come por dia (0: não se marca).
  final int mealsPerDay;
  final List<PetCare> care;
  final List<PetRecord> records;

  /// As refeições de hoje já dadas.
  final List<PetMeal> meals;

  PetMeal? meal(int number) {
    for (final m in meals) {
      if (m.number == number) return m;
    }
    return null;
  }

  /// A próxima refeição por dar hoje; null se já comeu todas.
  int? get nextMeal {
    for (var n = 1; n <= mealsPerDay; n++) {
      if (meal(n) == null) return n;
    }
    return null;
  }

  /// "3 anos", "5 meses"; null sem data de nascimento.
  String? age(DateTime today) {
    final birth = birthDate;
    if (birth == null) return null;
    final months = (today.year - birth.year) * 12 + today.month - birth.month - (today.day < birth.day ? 1 : 0);
    final years = months ~/ 12;
    return switch ((years, months)) {
      (0, <= 0) => 'menos de 1 mês'.tr,
      (0, 1) => '1 mês'.tr,
      (0, _) => '$months meses'.tr,
      (1, _) => '1 ano'.tr,
      _ => '$years anos'.tr,
    };
  }
}
