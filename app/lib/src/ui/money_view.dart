import 'package:flutter/material.dart';

import '../api/models.dart';
import '../l10n/strings.dart';
import 'budget_view.dart';
import 'expenses_view.dart';
import 'payments_view.dart';
import 'theme.dart';

/// O Dinheiro: os pagamentos que se repetem, as despesas partilhadas e o orçamento com a poupança. Uma criança a quem a casa abriu as Despesas só
/// vê essas. [request] muda quando um aviso, o Hoje ou a pesquisa pedem um separador, para se voltar a ele.
class MoneyView extends StatefulWidget {
  const MoneyView({required this.household, this.request = (tab: payments, count: 0), super.key});

  final HouseholdSummary household;
  final ({int tab, int count}) request;

  static const payments = 0;
  static const expenses = 1;

  @override
  State<MoneyView> createState() => _MoneyViewState();
}

class _MoneyViewState extends State<MoneyView> with SingleTickerProviderStateMixin {
  late final _controller = TabController(length: 3, initialIndex: widget.request.tab, vsync: this);

  @override
  void didUpdateWidget(MoneyView old) {
    super.didUpdateWidget(old);
    if (widget.request.count != old.request.count) _controller.animateTo(widget.request.tab);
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
            Tab(text: 'Pagamentos'.tr),
            Tab(text: 'Despesas'.tr),
            Tab(text: 'Orçamento'.tr),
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
