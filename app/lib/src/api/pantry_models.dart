import '../l10n/strings.dart';
import 'models.dart' show apiDate;

enum PantryPlace {
  fridge('Fridge', 'Frigorífico'),
  freezer('Freezer', 'Congelador'),
  cupboard('Cupboard', 'Armário');

  const PantryPlace(this.wire, this._label);

  final String wire;
  final String _label;

  String get label => _label.tr;

  static PantryPlace parse(Object? wire) => values.firstWhere((p) => p.wire == wire, orElse: () => cupboard);
}

/// Uma coisa que há em casa.
class PantryItem {
  const PantryItem({
    required this.id,
    required this.name,
    required this.place,
    this.quantity,
    this.category,
    this.expiresOn,
    this.isLow = false,
  });

  final String id;
  final String name;
  final PantryPlace place;
  final String? quantity;
  final String? category;
  final DateTime? expiresOn;

  /// Está a acabar: ainda há, mas é preciso comprar.
  final bool isLow;

  PantryItem withLow(bool low) => PantryItem(
    id: id,
    name: name,
    place: place,
    quantity: quantity,
    category: category,
    expiresOn: expiresOn,
    isLow: low,
  );

  factory PantryItem.fromJson(Map<String, dynamic> json) => PantryItem(
    id: json['id'] as String,
    name: json['name'] as String,
    place: PantryPlace.parse(json['place']),
    quantity: json['quantity'] as String?,
    category: json['category'] as String?,
    expiresOn: DateTime.tryParse(json['expiresOn'] as String? ?? ''),
    isLow: json['isLow'] as bool? ?? false,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'place': place.wire,
    'quantity': quantity,
    'category': category,
    'expiresOn': switch (expiresOn) {
      final d? => apiDate(d),
      null => null,
    },
    'isLow': isLow,
  };
}

/// Uma receita que gasta o que está a passar do prazo.
class RecipeIdea {
  const RecipeIdea({required this.recipeId, required this.title, required this.uses, required this.missing});

  final String recipeId;
  final String title;
  final List<String> uses;
  final List<String> missing;

  factory RecipeIdea.fromJson(Map<String, dynamic> json) => RecipeIdea(
    recipeId: json['recipeId'] as String,
    title: json['title'] as String,
    uses: (json['uses'] as List).cast<String>(),
    missing: (json['missing'] as List).cast<String>(),
  );
}

class Pantry {
  const Pantry({required this.items, required this.ideas});

  /// Primeiro o que acaba o prazo mais cedo.
  final List<PantryItem> items;
  final List<RecipeIdea> ideas;

  factory Pantry.fromJson(Map<String, dynamic> json) => Pantry(
    items: [for (final i in json['items'] as List) PantryItem.fromJson(i as Map<String, dynamic>)],
    ideas: [for (final i in json['ideas'] as List) RecipeIdea.fromJson(i as Map<String, dynamic>)],
  );
}
