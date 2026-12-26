import 'voice_input.dart' show spokenQuantity;

/// "2 leite" → ("leite", "2"); "leite" → ("leite", null); "1kg arroz" → ("arroz", "1kg").
(String name, String? quantity) parseItemInput(String raw) {
  final text = raw.trim();
  final match = RegExp(r'^(\d+(?:[.,]\d+)?\s?(?:x|kg|g|l|ml|un)?)\s+(.+)$', caseSensitive: false).firstMatch(text);
  if (match == null) return (text, null);
  return (match.group(2)!.trim(), match.group(1)!.trim());
}

final _commas = RegExp(r'\s*(?:[;\n]|,\s|(?<!\d),(?!\d))\s*');
final _and = RegExp(r'\s+(?:e|and)\s+', caseSensitive: false);

/// O que se escreve na caixa das compras. As vírgulas separam sempre ("tomate, cebola e arroz" são três); sem vírgulas,
/// o "e" só separa nomes curtos ("leite e pão"), para não partir "champô para cabelos secos e pintados".
List<(String name, String? quantity)> parseTypedItems(String text) {
  final whole = text.trim();
  final byComma = whole.split(_commas);
  final byAnd = whole.split(_and);
  final short = byAnd.length > 1 && byAnd.every((p) => parseItemInput(p).$1.split(RegExp(r'\s+')).length <= 2);
  final parts = byComma.where((p) => p.isNotEmpty).length > 1
      ? [for (final p in byComma) ...p.split(_and)]
      : short
      ? byAnd
      : byComma;
  final several = parts.length > 1;
  return [
    for (final part in parts)
      if (parseItemInput(several ? spokenQuantity(part.trim()) : part) case (final name, final quantity)
          when name.isNotEmpty)
        (name, quantity),
  ];
}
