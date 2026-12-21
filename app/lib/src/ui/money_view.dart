import 'package:flutter/material.dart';

import '../api/models.dart';
import '../l10n/strings.dart';
import 'budget_view.dart';
import 'expenses_view.dart';
import 'payments_view.dart';
import 'theme.dart';

/// O Dinheiro: os pagamentos que se repetem, as despesas partilhadas e o orçamento com a poupança. Uma criança a quem a casa abriu as Despesas só
/// vê essas. [paymentsRequest] muda quando um aviso ou o Hoje pedem os pagamentos, para se voltar a esse separador.
class MoneyView extends StatefulWidget {
  const MoneyView({required this.household, this.paymentsRequest = 0, super.key});

  final HouseholdSummary household;
  final int paymentsRequest;

  @override
  State<MoneyView> createState() => _MoneyViewState();
}

class _MoneyViewState extends State<MoneyView> with SingleTickerProviderStateMixin {
  late final _controller = TabController(length: 3, vsync: this);

  @override
  void didUpdateWidget(MoneyView old) {
    super.didUpdateWidget(old);
    if (widget.paymentsRequest != old.paymentsRequest) _controller.animateTo(0);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final expenses = ExpensesView(household: widget.household);
    if (widget.household.role == HouseholdRole.child) return expenses;
    return Column(
      children: [
        TabBar(
          controller: _controller,
          isScrollable: hasLargeText(context),
          tabAlignment: hasLargeText(context) ? TabAlignment.start : null,
          tabs: [
            Tab(icon: const Icon(Icons.event_repeat_rounded), text: 'Pagamentos'.tr),
            Tab(icon: const Icon(Icons.receipt_long_rounded), text: 'Despesas'.tr),
            Tab(icon: const Icon(Icons.savings_rounded), text: 'Orçamento'.tr),
          ],
        ),
        Expanded(
          child: TabBarView(
            controller: _controller,
            physics: const NeverScrollableScrollPhysics(),
            children: [
              PaymentsView(household: widget.household),
              expenses,
              BudgetView(household: widget.household),
            ],
          ),
        ),
      ],
    );
  }
}
