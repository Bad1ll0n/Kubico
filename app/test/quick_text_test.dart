import 'package:flutter_test/flutter_test.dart';
import 'package:kubico/src/api/models.dart';
import 'package:kubico/src/shopping/item_text.dart';
import 'package:kubico/src/ui/quick_add.dart';
import 'package:kubico/src/ui/quick_text.dart';

/// O que se percebe de uma frase escrita à pressa. Agora: quarta-feira, 4 de novembro de 2026, às 10:30.
void main() {
  Member member(String id, String name) =>
      Member(userId: id, displayName: name, role: HouseholdRole.adult, color: '#3B5F4C');
  final members = [member('rita', 'Rita Silva'), member('rui', 'Rui'), member('mae', 'Mãe')];
  QuickText parse(String text) =>
      QuickText.parse(text, now: DateTime(2026, 11, 4, 10, 30), today: DateTime(2026, 11, 4), members: members);

  /// "título | dia | início-fim | quem | repetição"
  String read(String text) {
    final t = parse(text);
    String two(int n) => n.toString().padLeft(2, '0');
    String clock(int? m) => m == null ? '' : '${two(m ~/ 60)}:${two(m % 60)}';
    return [
      t.title,
      t.date == null ? '' : '${t.date!.day}/${t.date!.month}/${t.date!.year}',
      t.end == null ? clock(t.start) : '${clock(t.start)}-${clock(t.end)}',
      t.people.join(','),
      t.recurrence?.toRule() ?? '',
    ].join(' | ');
  }

  final cases = {
    // O dia e as horas
    'dentista Rita terça 15h': 'Dentista | 10/11/2026 | 15:00 | rita | ',
    'Reunião da escola amanhã às 18:30': 'Reunião da escola | 5/11/2026 | 18:30 |  | ',
    'almoço no domingo ao meio-dia': 'Almoço | 8/11/2026 | 12:00 |  | ',
    'consulta quarta-feira às 9': 'Consulta | 11/11/2026 | 09:00 |  | ',
    'consulta depois de amanhã 9h15': 'Consulta | 6/11/2026 | 09:15 |  | ',
    'festa dia 15 às 3 da tarde': 'Festa | 15/11/2026 | 15:00 |  | ',
    'festa dia 2': 'Festa | 2/12/2026 |  |  | ',
    'inspeção do carro 15/1': 'Inspeção do carro | 15/1/2027 |  |  | ',
    'férias 20 de julho': 'Férias | 20/7/2027 |  |  | ',
    'férias 20 de julho.': 'Férias | 20/7/2027 |  |  | ',
    'natação hoje das 17h às 18h30': 'Natação | 4/11/2026 | 17:00-18:30 |  | ',
    'natação sexta 15h-16h30': 'Natação | 6/11/2026 | 15:00-16:30 |  | ',
    'jantar sábado à noite': 'Jantar | 7/11/2026 | 20:00 |  | ',
    'lanche às 3': 'Lanche | 4/11/2026 | 15:00 |  | ',
    // Essa hora já passou hoje: é amanhã.
    'pequeno-almoço 9h': 'Pequeno-almoço | 5/11/2026 | 09:00 |  | ',
    'voo amanhã 05:40': 'Voo | 5/11/2026 | 05:40 |  | ',
    // Quem
    'cinema com o Rui sábado': 'Cinema | 7/11/2026 |  | rui | ',
    'cinema com a Rita e o Rui sábado': 'Cinema | 7/11/2026 |  | rita,rui | ',
    'festa da Rita sábado': 'Festa da Rita | 7/11/2026 |  | rita | ',
    'levar a Rita ao dentista amanhã': 'Levar a Rita ao dentista | 5/11/2026 |  | rita | ',
    'consulta mae sexta': 'Consulta | 6/11/2026 |  | mae | ',
    // Repetições
    'natação todas as terças às 17h': 'Natação | 10/11/2026 | 17:00 |  | FREQ=WEEKLY;BYDAY=TU',
    'ginásio às segundas e quartas 19h': 'Ginásio | 4/11/2026 | 19:00 |  | FREQ=WEEKLY;BYDAY=MO,WE',
    'regar as plantas todos os dias': 'Regar as plantas | 4/11/2026 |  |  | FREQ=DAILY',
    'pagar a renda dia 8 de todos os meses': 'Pagar a renda | 8/11/2026 |  |  | FREQ=MONTHLY',
    // Inglês
    'dentist Rita tuesday 3pm': 'Dentist | 10/11/2026 | 15:00 | rita | ',
    'swimming every tuesday at 5': 'Swimming | 10/11/2026 | 17:00 |  | FREQ=WEEKLY;BYDAY=TU',
    'holiday 20 july': 'Holiday | 20/7/2027 |  |  | ',
    // O que não diz nada disto fica como está
    'Trocar 2 lâmpadas da cozinha': 'Trocar 2 lâmpadas da cozinha |  |  |  | ',
    'amanhã': 'Amanhã | 5/11/2026 |  |  | ',
    'Rita': 'Rita |  |  | rita | ',
    'evento 31/4': 'Evento 31/4 |  |  |  | ',
    'reunião 99h': 'Reunião 99h |  |  |  | ',
  };
  for (final MapEntry(key: text, value: expected) in cases.entries) {
    test('«$text»', () => expect(read(text), expected));
  }

  test('o valor sai do título e aponta para uma despesa', () {
    for (final (text, title, cents) in [
      ('pizza 12,50€', 'Pizza', 1250),
      ('gasolina 40 euros', 'Gasolina', 4000),
      ('bolo por 7€', 'Bolo', 700),
      ('cinema €8.5', 'Cinema', 850),
    ]) {
      final t = parse(text);
      expect((t.title, t.amountCents), (title, cents), reason: text);
      expect(quickAddsForText(t, QuickAdd.values).first, QuickAdd.expense, reason: text);
    }
  });

  test('o mais provável vem primeiro, e só o que a pessoa pode criar', () {
    QuickAdd first(String text) => quickAddsForText(parse(text), QuickAdd.values).first;
    expect(first('dentista Rita terça 15h'), QuickAdd.event);
    expect(first('regar as plantas amanhã'), QuickAdd.chore);
    expect(first('leite, pão'), QuickAdd.item);
    expect(first('comprar fraldas'), QuickAdd.item);
    expect(quickAddsForText(parse('regar as plantas'), [QuickAdd.event, QuickAdd.item]), [
      QuickAdd.item,
      QuickAdd.event,
    ]);
  });

  test('vários artigos de uma vez, sem partir nomes compridos', () {
    String items(String text) => parseTypedItems(text).map((i) => '${i.$2 ?? ''}:${i.$1}').join('|');
    expect(items('tomate, cebola e arroz'), ':tomate|:cebola|:arroz');
    expect(items('2 leite, 1,5 L sumo'), '2:leite|1,5 L:sumo');
    expect(items('ovos 6, pão'), ':ovos 6|:pão');
    expect(items('leite e pão'), ':leite|:pão');
    expect(items('dois iogurtes, um pão'), '2:iogurtes|:pão');
    expect(items('Champô para cabelos secos e pintados'), ':Champô para cabelos secos e pintados');
    expect(items('1,5 L sumo'), '1,5 L:sumo');
    expect(items('leite,'), ':leite');
    expect(items(' , '), '');
  });
}
