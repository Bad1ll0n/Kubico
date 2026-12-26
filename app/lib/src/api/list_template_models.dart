/// Um artigo de uma lista-modelo.
class TemplateItem {
  const TemplateItem({required this.name, this.quantity, this.category});

  factory TemplateItem.fromJson(Map<String, dynamic> json) => TemplateItem(
    name: json['name'] as String,
    quantity: json['quantity'] as String?,
    category: json['category'] as String?,
  );

  final String name;
  final String? quantity;
  final String? category;

  Map<String, dynamic> toJson() => {'name': name, 'quantity': quantity, 'category': category};
}

/// Uma lista-modelo: pronta (do Kubico, sem [id]) ou guardada pela casa.
class ListTemplate {
  const ListTemplate({required this.name, required this.items, this.id});

  factory ListTemplate.fromJson(Map<String, dynamic> json) => ListTemplate(
    id: json['id'] as String?,
    name: json['name'] as String,
    items: [for (final i in json['items'] as List) TemplateItem.fromJson(i as Map<String, dynamic>)],
  );

  final String? id;
  final String name;
  final List<TemplateItem> items;
}

/// Os modelos da casa e os prontos.
class ListTemplates {
  const ListTemplates({required this.mine, required this.ready});

  factory ListTemplates.fromJson(Map<String, dynamic> json) {
    List<ListTemplate> read(String key) => [
      for (final t in json[key] as List) ListTemplate.fromJson(t as Map<String, dynamic>),
    ];
    return ListTemplates(mine: read('mine'), ready: read('ready'));
  }

  final List<ListTemplate> mine;
  final List<ListTemplate> ready;
}
