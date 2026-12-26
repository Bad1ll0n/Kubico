import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../l10n/strings.dart';
import '../realtime/household_realtime.dart';
import '../realtime/live_loader.dart';
import '../session/session_controller.dart';
import '../shopping/shopping_repository.dart' show newItemId;
import 'dates_pt.dart';
import 'deferred.dart';
import 'design/components.dart';
import 'design/house.dart';
import 'meters_screen.dart' deferred as meters;
import 'payment_amounts.dart';
import 'payment_dialogs.dart';
import 'payment_editor.dart' deferred as editor;
import 'room_status.dart';
import 'theme.dart';

IconData paymentIcon(PaymentCategory category) => switch (category) {
  PaymentCategory.housing => Icons.cottage_rounded,
  PaymentCategory.energy => Icons.bolt_rounded,
  PaymentCategory.water => Icons.water_drop_rounded,
  PaymentCategory.telecom => Icons.wifi_rounded,
  PaymentCategory.streaming => Icons.play_circle_rounded,
  PaymentCategory.health => Icons.fitness_center_rounded,
  PaymentCategory.insurance => Icons.shield_rounded,
  PaymentCategory.education => Icons.school_rounded,
  PaymentCategory.transport => Icons.directions_bus_rounded,
  PaymentCategory.loan => Icons.account_balance_rounded,
  PaymentCategory.other => Icons.event_repeat_rounded,
};

/// "Venceu a 12/11", "Vence hoje, 20/12", "Sai da conta amanhã, 21/12", "Deve ter saído a 12/11": quando é, em
/// palavras e sempre com a data.
String describeDue(DuePayment due, DateTime today) {
  final date = formatDayMonthShort(due.dueDate);
  final tomorrow = DateTime(today.year, today.month, today.day + 1);
  return switch (due.state) {
    DueState.paid => 'Pago'.tr,
    DueState.overdue => 'Venceu a $date'.tr,
    DueState.toConfirm => 'Deve ter saído a $date'.tr,
    DueState.upcoming when DateUtils.isSameDay(due.dueDate, today) =>
      due.isAutomatic ? 'Sai da conta hoje, $date'.tr : 'Vence hoje, $date'.tr,
    DueState.upcoming when DateUtils.isSameDay(due.dueDate, tomorrow) =>
      due.isAutomatic ? 'Sai da conta amanhã, $date'.tr : 'Vence amanhã, $date'.tr,
    DueState.upcoming => due.isAutomatic ? 'Sai da conta a $date'.tr : 'Vence a $date'.tr,
  };
}

/// Os modelos por onde se começa: nome, tipo, se o valor varia e como se costuma pagar.
const paymentModels = <({String name, PaymentCategory category, bool varies, PaymentMethod method})>[
  (name: 'Luz', category: PaymentCategory.energy, varies: true, method: PaymentMethod.other),
  (name: 'Água', category: PaymentCategory.water, varies: true, method: PaymentMethod.other),
  (name: 'Renda', category: PaymentCategory.housing, varies: false, method: PaymentMethod.transfer),
  (name: 'Internet', category: PaymentCategory.telecom, varies: false, method: PaymentMethod.directDebit),
  (name: 'Streaming', category: PaymentCategory.streaming, varies: false, method: PaymentMethod.card),
  (name: 'Ginásio', category: PaymentCategory.health, varies: false, method: PaymentMethod.directDebit),
  (name: 'Seguro', category: PaymentCategory.insurance, varies: false, method: PaymentMethod.other),
  (name: 'Outro', category: PaymentCategory.other, varies: false, method: PaymentMethod.other),
];

/// Abre o editor de um pagamento (novo, com ou sem [model], ou [payment]). Devolve se mudou alguma coisa.
Future<bool> openPaymentEditor(
  BuildContext context, {
  required HouseholdSummary household,
  required HouseholdDetails details,
  RecurringPayment? payment,
  int? model,
}) async =>
    await pushDeferred<bool>(
      context,
      editor.loadLibrary,
      () => editor.PaymentEditor(household: household, details: details, payment: payment, model: model),
      fullscreenDialog: true,
    ) ??
    false;

/// Os pagamentos que se repetem (fase 5E): o que está em atraso, o desta semana e o que vem a seguir, quanto custam
/// por mês e os botões para os dar como pagos. O Kubico lembra e regista: não paga nada.
class PaymentsView extends StatefulWidget {
  const PaymentsView({required this.household, super.key});

  final HouseholdSummary household;

  @override
  State<PaymentsView> createState() => _PaymentsViewState();
}

typedef _Data = ({PaymentsOverview overview, HouseholdDetails details});

class _PaymentsViewState extends State<PaymentsView> {
  late final LiveLoader<_Data> _loader = LiveLoader(
    realtime: context.read<HouseholdRealtime>(),
    when: (event) => event is PaymentsChanged || event is MembersChanged,
    fetch: () async {
      final results = await Future.wait<Object>([_api.getPayments(_householdId), _api.getHousehold(_householdId)]);
      return (overview: results[0] as PaymentsOverview, details: results[1] as HouseholdDetails);
    },
  );

  /// O id do pedido de cada vencimento: repetir depois de uma falha não paga duas vezes.
  final _paying = <(String, DateTime), String>{};
  final _busy = <(String, DateTime)>{};

  ApiClient get _api => context.read<ApiClient>();
  String get _householdId => widget.household.id;
  bool get _canAdd => widget.household.accessTo(HouseholdModule.expenses).canParticipate;

  @override
  void dispose() {
    _loader.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      if (mounted) showError(context, e);
    }
    if (mounted) await _loader.load();
  }

  Future<void> _edit({RecurringPayment? payment, int? model}) async {
    final data = _loader.data;
    if (data == null) return;
    final changed = await openPaymentEditor(
      context,
      household: widget.household,
      details: data.details,
      payment: payment,
      model: model,
    );
    if (changed && mounted) await _loader.load();
  }

  /// Dá como pago. Se o valor varia e ainda não se sabe o desta vez (ou com [ask]), pergunta-o primeiro.
  Future<void> _pay(DuePayment due, {bool ask = false}) async {
    final key = (due.paymentId, due.dueDate);
    if (_busy.contains(key)) return;
    PaidDetails? paid;
    if (ask || due.isEstimate || due.amountCents == null) {
      paid = await showDialog<PaidDetails>(
        context: context,
        builder: (_) => PayDialog(
          due: due,
          details: _loader.data!.details,
          today: _loader.data!.overview.today,
          me: context.read<SessionController>().user?.id,
        ),
      );
      if (paid == null || !mounted) return;
    }
    setState(() => _busy.add(key));
    try {
      final receipt = await _api.payPayment(
        _householdId,
        due.paymentId,
        due.dueDate,
        requestId: _paying.putIfAbsent(key, newItemId),
        amountCents: paid?.amountCents,
        paidOn: paid?.paidOn,
        paidByUserId: paid?.paidByUserId,
      );
      _paying.remove(key);
      HapticFeedback.selectionClick();
      if (mounted) _showPaid(due, receipt);
    } catch (e) {
      if (mounted) showError(context, e);
    }
    if (!mounted) return;
    setState(() => _busy.remove(key));
    await _loader.load();
  }

  void _showPaid(DuePayment due, PaidReceipt receipt) {
    final more = receipt.amountCents - (receipt.previousCents ?? receipt.amountCents);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            [
              '«${due.name}» pago.'.tr,
              if (receipt.shareCents case [final share, ...]) 'Criada a despesa: ${formatEuros(share)} a cada um.'.tr,
              if (more > 0) 'Subiu ${formatEuros(more)} desde a última vez.'.tr,
            ].join(' '),
          ),
          persist: false,
          duration: const Duration(seconds: 8),
          action: SnackBarAction(
            label: 'Desfazer'.tr,
            onPressed: () {
              if (mounted) _run(() => _api.undoPayment(_householdId, due.paymentId, due.dueDate));
            },
          ),
        ),
      );
  }

  Future<void> _copyReference(DuePayment due) async {
    try {
      final r = await _api.getPaymentReference(_householdId, due.paymentId, due.dueDate);
      await Clipboard.setData(ClipboardData(text: r.reference));
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Referência copiada. Entidade: ${r.entity}.'.tr)));
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _bill(DuePayment due) async {
    final bill = await showDialog<BillDetails>(
      context: context,
      builder: (_) => BillDialog(due: due),
    );
    if (bill == null || !mounted) return;
    await _run(
      () => _api.savePaymentBill(
        _householdId,
        due.paymentId,
        due.dueDate,
        amountCents: bill.amountCents,
        entity: bill.entity,
        reference: bill.reference,
      ),
    );
  }

  Future<void> _history(RecurringPayment payment, HouseholdDetails details) => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) => PaymentHistorySheet(
      title: payment.name,
      history: _api.getPaymentHistory(_householdId, payment.id),
      details: details,
      onUndo: payment.isEnded || !payment.canEdit
          ? null
          : (entry) {
              Navigator.pop(sheet);
              _run(
                () => entry.skipped
                    ? _api.unskipPayment(_householdId, payment.id, entry.dueDate)
                    : _api.undoPayment(_householdId, payment.id, entry.dueDate),
              );
            },
    ),
  );

  Future<void> _delete(RecurringPayment payment) async {
    final ok = await confirmAction(
      context,
      'Apagar «${payment.name}»?'.tr,
      'O histórico deste pagamento também se apaga. Não dá para desfazer.'.tr,
      'Apagar'.tr,
    );
    if (ok && mounted) await _run(() => _api.deletePayment(_householdId, payment.id));
  }

  /// Tudo o que se pode fazer com um vencimento.
  Future<void> _options(DuePayment due, _Data data) async {
    final payment = data.overview.payment(due.paymentId);
    if (payment == null) return;
    final run = await showModalBottomSheet<VoidCallback>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) {
        Widget option(IconData icon, String label, VoidCallback onTap) =>
            ListTile(leading: Icon(icon), title: Text(label), onTap: () => Navigator.pop(context, onTap));
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                title: Text(due.name, style: Theme.of(context).textTheme.titleLarge),
                subtitle: Text(
                  [
                    describeDue(due, data.overview.today),
                    describeRhythm(payment.draft.unit, payment.draft.interval),
                    ?payment.draft.notes,
                  ].join('\n'),
                ),
              ),
              if (due.canPay) ...[
                option(
                  Icons.check_circle_outline_rounded,
                  'Pago com outro valor, dia ou pessoa'.tr,
                  () => _pay(due, ask: true),
                ),
                option(Icons.description_rounded, 'Chegou a fatura: valor e referência'.tr, () => _bill(due)),
                if (due.hasReference) option(Icons.copy_rounded, 'Copiar a referência'.tr, () => _copyReference(due)),
                option(
                  Icons.skip_next_rounded,
                  'Desta vez não há nada a pagar'.tr,
                  () => _run(() => _api.skipPayment(_householdId, due.paymentId, due.dueDate)),
                ),
              ],
              option(Icons.history_rounded, 'Ver o que já se pagou'.tr, () => _history(payment, data.details)),
              if (payment.canEdit) option(Icons.edit_rounded, 'Mudar o pagamento'.tr, () => _edit(payment: payment)),
            ],
          ),
        );
      },
    );
    if (run != null && mounted) run();
  }

  void _byCategory(PaymentsOverview overview) => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        children: [
          Text('Por mês, em média'.tr, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          for (final c in overview.byCategory)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(paymentIcon(c.category)),
              title: Text(c.category.label),
              subtitle: Text(PaymentAmounts.text(c.monthlyCents)),
              trailing: SizedBox(
                width: 80,
                child: LinearProgressIndicator(
                  value: overview.monthlyCents == 0 ? 0 : c.monthlyCents / overview.monthlyCents,
                  color: context.kubico.area(KubicoArea.money).color,
                  minHeight: 6,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
          const SizedBox(height: 8),
          Text('Num ano: ${PaymentAmounts.text(overview.yearlyCents, estimate: overview.hasEstimates)}'.tr),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: PaymentAmounts.hidden,
    builder: (context, _, _) => LiveLoaderView(loader: _loader, builder: _content),
  );

  Widget _content(BuildContext context, _Data data) {
    final overview = data.overview;
    final today = overview.today;
    final me = context.read<SessionController>().user?.id;
    RoomStatus.report(context, _householdId, HouseRoomKind.money, RoomStatus.money(overview.due, me: me, today: today));
    final nextWeek = DateTime(today.year, today.month, today.day + 7);
    final late = [...overview.due.where((d) => d.state == DueState.overdue)];
    final toConfirm = [...overview.due.where((d) => d.state == DueState.toConfirm)];
    final upcoming = overview.due.where((d) => d.state == DueState.upcoming);
    final week = [...upcoming.where((d) => !d.dueDate.isAfter(nextWeek))];
    // Do que vem depois, só o próximo de cada um: um pagamento semanal não enche o ecrã.
    final seen = {for (final d in week) d.paymentId};
    final later = [...upcoming.where((d) => d.dueDate.isAfter(nextWeek) && seen.add(d.paymentId))];
    // Do mais próximo para o mais longe (os que já não têm data, no fim).
    final active = [...overview.payments.where((p) => !p.isEnded)]
      ..sort((a, b) => (a.nextDue ?? DateTime(9999)).compareTo(b.nextDue ?? DateTime(9999)));
    final ended = [...overview.payments.where((p) => p.isEnded)];
    final limit = DateTime(today.year, today.month, today.day + 30);
    final decide = [
      for (final p in active)
        if (p.decideBy case final by? when !by.isBefore(today) && !by.isAfter(limit)) p,
    ];
    Widget line(DuePayment due) => _DueTile(
      due: due,
      today: today,
      responsible: data.details.member(due.responsibleUserId),
      busy: _busy.contains((due.paymentId, due.dueDate)),
      onPay: due.canPay ? () => _pay(due) : null,
      onTap: () => _options(due, data),
    );

    return Scaffold(
      floatingActionButton: _canAdd && active.isNotEmpty
          ? FloatingActionButton.extended(
              onPressed: _edit,
              icon: const Icon(Icons.add_rounded),
              label: Text('Novo pagamento'.tr),
            )
          : null,
      body: RefreshIndicator(
        onRefresh: _loader.load,
        child: ListView(
          padding: readablePadding(context),
          children: [
            if (active.isEmpty) ...[
              _empty(context),
              _meters(context),
            ] else ...[
              _summary(context, overview, late.length, week),
              _meters(context),
              for (final p in decide) _decide(context, p),
              if (late.isNotEmpty) ...[
                SectionHeader('Em atraso'.tr, count: late.length, color: context.kubico.warning),
                for (final d in late) line(d),
              ],
              if (toConfirm.isNotEmpty) ...[
                SectionHeader(
                  'Por conferir'.tr,
                  count: toConfirm.length,
                  action: toConfirm.where((d) => d.canPay && d.amountCents != null).length > 1
                      ? TextButton(
                          onPressed: () => _run(() => _api.confirmPayments(_householdId)),
                          child: Text('Confirmar todos'.tr),
                        )
                      : null,
                ),
                for (final d in toConfirm) line(d),
              ],
              if (week.isNotEmpty) ...[
                SectionHeader('Próximos 7 dias'.tr, count: week.length),
                for (final d in week) line(d),
              ],
              if (later.isNotEmpty) ...[SectionHeader('Depois'.tr), for (final d in later) line(d)],
              SectionHeader('Todos os pagamentos'.tr, count: active.length),
              for (final p in active) _paymentTile(context, p, data.details),
            ],
            if (ended.isNotEmpty)
              ExpansionTile(
                shape: const Border(),
                title: Text('Terminados'.tr),
                children: [for (final p in ended) _paymentTile(context, p, data.details)],
              ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                'O Kubico lembra e regista: não paga nem mexe na tua conta.'.tr,
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _meters(BuildContext context) => ListTile(
    leading: Icon(Icons.speed_rounded, color: context.kubico.area(KubicoArea.money).color),
    title: Text('Contadores'.tr),
    subtitle: Text('Leituras e gasto da água, da luz e do gás'.tr),
    trailing: const Icon(Icons.chevron_right_rounded),
    onTap: () =>
        pushDeferred<void>(context, meters.loadLibrary, () => meters.MetersScreen(household: widget.household)),
  );

  /// Está a chegar o dia de decidir se um contrato (ou uma experiência grátis) continua.
  Widget _decide(BuildContext context, RecurringPayment p) {
    final by = formatDayMonthShort(p.decideBy!);
    return Card(
      color: context.kubico.infoContainer,
      child: ListTile(
        leading: Icon(Icons.event_available_rounded, color: context.kubico.onInfoContainer),
        title: Text(
          p.draft.isTrial
              ? 'A experiência de «${p.name}» acaba: decide até $by'.tr
              : '«${p.name}»: decide até $by se queres continuar'.tr,
          style: TextStyle(color: context.kubico.onInfoContainer),
        ),
        onTap: p.canEdit ? () => _edit(payment: p) : null,
      ),
    );
  }

  Widget _empty(BuildContext context) => StateView(
    inList: true,
    icon: Icons.event_repeat_rounded,
    color: context.kubico.area(KubicoArea.money).color,
    title: 'O que se paga todos os meses?'.tr,
    message: _canAdd
        ? 'Começa por um: o Kubico avisa antes de cada data e diz quanto gastas por mês.'.tr
        : 'Ainda não há pagamentos que te digam respeito.'.tr,
    action: !_canAdd
        ? null
        : Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (i, model) in paymentModels.indexed)
                ActionChip(
                  avatar: Icon(paymentIcon(model.category)),
                  label: Text(model.name.tr),
                  onPressed: () => _edit(model: i),
                ),
            ],
          ),
  );

  Widget _summary(BuildContext context, PaymentsOverview overview, int late, List<DuePayment> week) {
    final theme = Theme.of(context);
    final sum = week.fold(0, (total, d) => total + (d.amountCents ?? 0));
    final estimated = week.any((d) => d.isEstimate || d.amountCents == null);
    final hidden = PaymentAmounts.hidden.value;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Por mês, em média'.tr,
                    style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ),
                IconButton(
                  tooltip: hidden ? 'Mostrar os valores'.tr : 'Esconder os valores'.tr,
                  icon: Icon(hidden ? Icons.visibility_off_rounded : Icons.visibility_rounded),
                  onPressed: PaymentAmounts.toggle,
                ),
              ],
            ),
            Text(
              PaymentAmounts.text(overview.monthlyCents, estimate: overview.hasEstimates),
              style: theme.textTheme.headlineMedium?.copyWith(fontFeatures: tabularFigures),
            ),
            const SizedBox(height: 4),
            if (late > 0)
              Text(
                late == 1 ? '1 pagamento em atraso'.tr : '$late pagamentos em atraso'.tr,
                style: theme.textTheme.titleSmall?.copyWith(color: context.kubico.warning),
              ),
            Text(
              week.isEmpty
                  ? 'Nada a vencer nos próximos 7 dias.'.tr
                  : 'Próximos 7 dias: ${week.length} · ${PaymentAmounts.text(sum, estimate: estimated)}'.tr,
            ),
            if (overview.byCategory.length > 1)
              TextButton(onPressed: () => _byCategory(overview), child: Text('Ver por tipo'.tr)),
          ],
        ),
      ),
    );
  }

  Widget _paymentTile(BuildContext context, RecurringPayment p, HouseholdDetails details) {
    final amount = PaymentAmounts.text(p.draft.amountCents ?? p.lastPaidCents, estimate: p.draft.isVariable);
    final rhythm = [
      if (amount.isNotEmpty) amount,
      describeRhythm(p.draft.unit, p.draft.interval),
      if (p.draft.isPersonal) 'só tu vês'.tr,
    ].join(' · ');
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
      leading: Icon(p.draft.isPersonal ? Icons.lock_rounded : paymentIcon(p.draft.category)),
      title: Text(p.name),
      subtitle: Text([rhythm, if (p.nextDue case final next?) 'Próximo: ${formatShortDate(next)}'.tr].join('\n')),
      trailing: !p.canEdit
          ? null
          : p.isEnded
          ? IconButton(
              tooltip: 'Apagar'.tr,
              icon: const Icon(Icons.delete_outline_rounded),
              onPressed: () => _delete(p),
            )
          : IconButton(
              tooltip: 'Mudar o pagamento'.tr,
              icon: const Icon(Icons.edit_rounded),
              onPressed: () => _edit(payment: p),
            ),
      onTap: () => _history(p, details),
    );
  }
}

/// Um vencimento: o que é, quando, quanto, e o botão para o dar como pago. Com letra grande, o valor e o botão passam
/// para baixo do nome.
class _DueTile extends StatelessWidget {
  const _DueTile({
    required this.due,
    required this.today,
    required this.responsible,
    required this.busy,
    required this.onPay,
    required this.onTap,
  });

  final DuePayment due;
  final DateTime today;
  final Member? responsible;
  final bool busy;
  final VoidCallback? onPay;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final large = hasLargeText(context);
    final late = due.state == DueState.overdue;
    final amount = PaymentAmounts.text(due.amountCents, estimate: due.isEstimate);
    final value = Text(amount, style: theme.textTheme.titleMedium?.copyWith(fontFeatures: tabularFigures));
    final pay = onPay == null
        ? null
        : OutlinedButton(
            onPressed: busy ? null : onPay,
            child: Text(due.state == DueState.toConfirm ? 'Confirmar'.tr : 'Pago'.tr),
          );
    final details = [
      describeDue(due, today),
      if (responsible case final m?) 'trata ${m.displayName}'.tr,
      if (due.isPersonal) 'só tu vês'.tr,
    ].join(' · ');
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(due.name, style: theme.textTheme.titleMedium),
        Text(
          details,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: late ? context.kubico.warning : theme.colorScheme.onSurfaceVariant,
          ),
        ),
        if (large && amount.isNotEmpty) value,
      ],
    );
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
          child: Row(
            children: [
              Icon(
                due.isPersonal ? Icons.lock_rounded : paymentIcon(due.category),
                color: late ? context.kubico.warning : context.kubico.area(KubicoArea.money).color,
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    text,
                    if (large && pay != null) Padding(padding: const EdgeInsets.only(top: 8), child: pay),
                  ],
                ),
              ),
              if (!large) ...[
                const SizedBox(width: 8),
                value,
                if (pay != null) ...[const SizedBox(width: 12), pay],
              ],
            ],
          ),
        ),
      ),
    );
  }
}
