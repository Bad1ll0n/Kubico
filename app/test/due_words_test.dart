import 'package:flutter_test/flutter_test.dart';
import 'package:kubico/src/api/payment_models.dart';
import 'package:kubico/src/ui/chores_view.dart';
import 'package:kubico/src/ui/payments_view.dart';

DuePayment _due(DateTime date, {bool automatic = false}) => DuePayment.fromJson({
  'paymentId': 'p1',
  'name': 'Água',
  'category': 'Water',
  'dueDate': '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}',
  'amountCents': 1400,
  'isEstimate': true,
  'state': 'Upcoming',
  'isAutomatic': automatic,
  'isPersonal': false,
  'responsibleUserId': null,
  'hasReference': false,
});

void main() {
  final today = DateTime(2026, 12, 20);

  test('o prazo de uma tarefa diz-se em palavras, com a data quando não é hoje nem amanhã', () {
    expect(describeChoreDue(DateTime(2026, 12, 18), today), 'Atrasada desde 18/12');
    expect(describeChoreDue(DateTime(2026, 12, 20), today), 'Hoje');
    expect(describeChoreDue(DateTime(2026, 12, 21), today), 'Amanhã');
    expect(describeChoreDue(DateTime(2027, 1, 3), today), 'Até 03/01');
  });

  test('um pagamento de hoje ou de amanhã mostra também a data', () {
    expect(describeDue(_due(DateTime(2026, 12, 20)), today), 'Vence hoje, 20/12');
    expect(describeDue(_due(DateTime(2026, 12, 21), automatic: true), today), 'Sai da conta amanhã, 21/12');
    expect(describeDue(_due(DateTime(2026, 12, 28)), today), 'Vence a 28/12');
  });
}
