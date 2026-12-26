import '../l10n/strings.dart';

/// O que se encontra ao procurar em tudo (fase 7), pela ordem do servidor.
enum SearchKind {
  event('Event', 'Eventos'),
  chore('Chore', 'Tarefas'),
  item('Item', 'Compras'),
  recipe('Recipe', 'Receitas'),
  expense('Expense', 'Despesas'),
  payment('Payment', 'Pagamentos'),
  appliance('Appliance', 'Equipamentos'),
  document('Document', 'Documentos'),
  contact('Contact', 'Contactos'),
  note('Note', 'Recados'),
  pet('Pet', 'Animais'),
  school('School', 'Escola'),
  wall('Wall', 'Mural'),
  memory('Memory', 'Memórias'),
  outside('Outside', 'Calendários de fora'),
  meter('Meter', 'Contadores'),
  pantry('Pantry', 'Despensa');

  const SearchKind(this.wire, this._label);

  final String wire;
  final String _label;

  String get label => _label.tr;
}

class SearchHit {
  const SearchHit({
    required this.kind,
    required this.id,
    required this.title,
    this.detail,
    this.date,
    this.time,
    this.amountCents,
    this.userId,
    this.listId,
    this.isDone = false,
  });

  final SearchKind kind;
  final String id;
  final String title;
  final String? detail;

  /// O dia e a hora, no fuso da casa (num evento que se repete, a próxima vez).
  final DateTime? date;
  final String? time;
  final int? amountCents;
  final String? userId;
  final String? listId;
  final bool isDone;

  /// Null para um tipo que esta versão da app ainda não conhece.
  static SearchHit? fromJson(Map<String, dynamic> json) {
    final kind = SearchKind.values.where((k) => k.wire == json['kind']).firstOrNull;
    if (kind == null) return null;
    final date = json['date'] as String?;
    return SearchHit(
      kind: kind,
      id: json['id'] as String,
      title: json['title'] as String,
      detail: json['detail'] as String?,
      date: date == null ? null : DateTime.parse(date),
      time: (json['time'] as String?)?.substring(0, 5),
      amountCents: json['amountCents'] as int?,
      userId: json['userId'] as String?,
      listId: json['listId'] as String?,
      isDone: json['isDone'] as bool? ?? false,
    );
  }
}
