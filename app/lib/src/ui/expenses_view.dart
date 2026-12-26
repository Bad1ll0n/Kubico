import 'package:clock/clock.dart';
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
import 'design/components.dart';
import 'theme.dart';

/// Despesas partilhadas (F4-10): quem pagou o quê, o saldo de cada um e quem paga a quem para ficarem acertados.
class ExpensesView extends StatefulWidget {
  const ExpensesView({required this.household, super.key});

  final HouseholdSummary household;

  @override
  State<ExpensesView> createState() => _ExpensesViewState();
}

/// Abre o editor de uma despesa (nova ou [expense]) e guarda-a. Devolve se ficou guardada.
Future<bool> showExpenseEditor(
  BuildContext context, {
  required String householdId,
  required HouseholdDetails details,
  Expense? expense,
  ExpenseDraft? initial,
  String Function(String userId)? nameOf,
  Future<void> Function()? onDelete,
}) async {
  final api = context.read<ApiClient>();
  final me = context.read<SessionController>().user?.id;
  final adults = [
    for (final m in details.members)
      if (!m.isChildProfile) m,
  ];
  // Quem já estava na despesa continua a poder estar, mesmo que tenha saído da casa.
  final others = {
    ?expense?.paidByUserId,
    ...?expense?.shares.map((s) => s.userId),
  }.difference({for (final m in adults) m.userId});
  final newId = newItemId();
  var draft = initial;
  String? failure;
  // Se não se conseguir guardar, o editor volta a abrir com o que se escreveu (e o mesmo id: repetir não duplica).
  while (true) {
    if (!context.mounted) return false;
    final result = await showModalBottomSheet<Object>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _ExpenseEditor(
        members: [
          ...adults,
          for (final id in others)
            details.member(id) ??
                Member(
                  userId: id,
                  displayName: nameOf?.call(id) ?? '',
                  role: HouseholdRole.guest,
                  color: MemberPalette.former,
                ),
        ],
        me: me,
        expense: expense,
        draft: draft,
        error: failure,
      ),
    );
    if (result == null || !context.mounted) return false;
    if (result is! ExpenseDraft) {
      await onDelete?.call();
      return false;
    }
    draft = result;
    try {
      await api.saveExpense(householdId, draft, expenseId: expense?.id, newId: newId);
      HapticFeedback.selectionClick();
      return true;
    } catch (e) {
      // No próprio editor: um aviso em baixo ficava tapado por ele.
      failure = errorText(e);
    }
  }
}

class _ExpensesViewState extends State<ExpensesView> {
  late final LiveLoader<({ExpensesOverview overview, HouseholdDetails details})> _loader = LiveLoader(
    realtime: context.read<HouseholdRealtime>(),
    when: (event) => event is ExpensesChanged || event is MembersChanged,
    fetch: () async {
      final results = await Future.wait<Object>([_api.getExpenses(_householdId), _api.getHousehold(_householdId)]);
      return (overview: results[0] as ExpensesOverview, details: results[1] as HouseholdDetails);
    },
  );

  /// Os acertos cuja resposta se perdeu: repetir usa o mesmo id, e o servidor não os regista duas vezes.
  final _settling = <(String, String, int), String>{};

  HouseholdDetails? get _details => _loader.data?.details;
  ExpensesOverview? get _overview => _loader.data?.overview;
  ApiClient get _api => context.read<ApiClient>();
  String get _householdId => widget.household.id;
  ModuleAccess get _access => widget.household.accessTo(HouseholdModule.expenses);
  String? get _me => context.read<SessionController>().user?.id;

  @override
  void dispose() {
    _loader.dispose();
    super.dispose();
  }

  Widget _avatar(String userId) {
    final member = _details?.member(userId);
    return member == null
        ? const Icon(Icons.person_rounded)
        : MemberAvatar(
            name: member.displayName,
            color: member.color,
            emoji: member.avatar,
            photo: member.photo,
            size: 32,
          );
  }

  String _name(String userId) =>
      _details?.member(userId)?.displayName ?? _overview?.formerMembers[userId] ?? 'Antigo membro'.tr;

  Future<void> _edit([Expense? expense]) async {
    final details = _details;
    if (details == null) return;
    final saved = await showExpenseEditor(
      context,
      householdId: _householdId,
      details: details,
      expense: expense,
      nameOf: _name,
      onDelete: () => _delete(expense!),
    );
    if (saved) await _loader.load();
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
      await _loader.load();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _delete(Expense expense) async {
    final ok = await confirmAction(
      context,
      'Apagar «${expense.description}»?'.tr,
      'Os saldos voltam a ser calculados sem esta despesa. Não dá para desfazer.'.tr,
      'Apagar'.tr,
    );
    if (ok) await _run(() => _api.deleteExpense(_householdId, expense.id));
  }

  Future<void> _deleteSettlement(Settlement settlement) async {
    final ok = await confirmAction(
      context,
      'Apagar este acerto?'.tr,
      'A dívida volta a aparecer nos saldos. Não dá para desfazer.'.tr,
      'Apagar'.tr,
    );
    if (ok) await _run(() => _api.deleteSettlement(_householdId, settlement.id));
  }

  Future<void> _settle(ExpenseTransfer t) async {
    final ok = await confirmAction(
      context,
      'Registar o acerto?'.tr,
      '${_name(t.fromUserId)} pagou ${formatEuros(t.amountCents)} a ${_name(t.toUserId)}.'.tr,
      'Registar'.tr,
    );
    if (!ok || !mounted) return;
    final key = (t.fromUserId, t.toUserId, t.amountCents);
    final id = _settling.putIfAbsent(key, newItemId);
    await _run(() async {
      await _api.createSettlement(_householdId, t, DateUtils.dateOnly(clock.now()), id: id);
      _settling.remove(key);
    });
  }

  @override
  Widget build(BuildContext context) =>
      LiveLoaderView(loader: _loader, builder: (context, data) => _content(context, data.overview));

  /// O valor à direita ou, com letra grande, por baixo do nome.
  Widget _balance(BuildContext context, String userId, int netCents) {
    final value = Text(
      netCents > 0 ? 'recebe ${formatEuros(netCents)}'.tr : 'deve ${formatEuros(-netCents)}'.tr,
      style: Theme.of(context).textTheme.titleSmall?.copyWith(
        color: netCents > 0 ? context.kubico.success : context.kubico.warning,
        fontFeatures: tabularFigures,
      ),
    );
    final below = hasLargeText(context);
    return ListTile(
      leading: _avatar(userId),
      title: Text(_name(userId)),
      subtitle: below ? value : null,
      trailing: below ? null : value,
    );
  }

  Widget _content(BuildContext context, ExpensesOverview overview) {
    final theme = Theme.of(context);
    final canAdd = _access.canParticipate;
    return Scaffold(
      floatingActionButton: canAdd
          ? FloatingActionButton.extended(
              onPressed: _edit,
              icon: const Icon(Icons.add_rounded),
              label: Text('Nova despesa'.tr),
            )
          : null,
      body: RefreshIndicator(
        onRefresh: _loader.load,
        child: ListView(
          padding: readablePadding(context),
          children: [
            SectionHeader('Saldos'.tr),
            if (overview.balances.isEmpty)
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text('Está tudo acertado.'.tr, style: theme.textTheme.bodyLarge),
              ),
            for (final b in overview.balances) _balance(context, b.userId, b.netCents),
            if (overview.transfers.isNotEmpty) ...[
              SectionHeader('Para acertar'.tr),
              for (final t in overview.transfers)
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.swap_horiz_rounded),
                    title: Text('${_name(t.fromUserId)} para ${_name(t.toUserId)}'.tr),
                    subtitle: Text(formatEuros(t.amountCents)),
                    trailing: canAdd ? TextButton(onPressed: () => _settle(t), child: Text('Acertar'.tr)) : null,
                  ),
                ),
            ],
            SectionHeader('Despesas'.tr),
            if (overview.expenses.isEmpty)
              StateView(
                inList: true,
                icon: Icons.receipt_long_rounded,
                title: 'Ainda não há despesas'.tr,
                message: canAdd ? 'Regista quem pagou o quê e a app diz quem deve a quem.'.tr : null,
              ),
            for (final e in overview.expenses) _expense(context, e, canAdd),
            if (overview.settlements.isNotEmpty) ...[
              SectionHeader('Acertos registados'.tr),
              for (final s in overview.settlements)
                ListTile(
                  leading: const Icon(Icons.handshake_rounded),
                  title: Text('${_name(s.transfer.fromUserId)} para ${_name(s.transfer.toUserId)}'.tr),
                  subtitle: Text('${formatEuros(s.transfer.amountCents)} · ${s.date.day}/${s.date.month}'),
                  trailing: _access.canManage || (canAdd && s.createdByUserId == _me)
                      ? IconButton(
                          tooltip: 'Apagar o acerto'.tr,
                          icon: const Icon(Icons.delete_outline_rounded),
                          onPressed: () => _deleteSettlement(s),
                        )
                      : null,
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _expense(BuildContext context, Expense e, bool canAdd) {
    final below = hasLargeText(context);
    final amount = formatEuros(e.amountCents);
    final paid = 'Pagou ${_name(e.paidByUserId)} · ${e.date.day}/${e.date.month}'.tr;
    return Card(
      child: ListTile(
        leading: const Icon(Icons.receipt_long_rounded),
        title: Text(e.description),
        subtitle: Text(below ? '$amount\n$paid' : paid),
        trailing: below ? null : Text(amount, style: const TextStyle(fontFeatures: tabularFigures)),
        onTap: _access.canManage || (canAdd && e.createdByUserId == _me) ? () => _edit(e) : null,
      ),
    );
  }
}

/// Registar ou mudar uma despesa: descrição, valor, quem pagou e entre quem se divide (em partes iguais).
class _ExpenseEditor extends StatefulWidget {
  const _ExpenseEditor({required this.members, required this.me, this.expense, this.draft, this.error});

  /// O que o editor devolve quando se pede para apagar a despesa.
  static const delete = 'apagar';

  final List<Member> members;
  final String? me;
  final Expense? expense;

  /// O que já se tinha escrito (quando não se conseguiu guardar).
  final ExpenseDraft? draft;
  final String? error;

  @override
  State<_ExpenseEditor> createState() => _ExpenseEditorState();
}

class _ExpenseEditorState extends State<_ExpenseEditor> {
  late final _description = TextEditingController(text: widget.draft?.description ?? widget.expense?.description ?? '');
  late final int? _cents = widget.draft?.amountCents ?? widget.expense?.amountCents;
  late final _amount = TextEditingController(
    text: _cents == null ? '' : (_cents / 100).toStringAsFixed(2).replaceAll('.', ','),
  );
  late String? _paidBy =
      widget.draft?.paidByUserId ?? widget.expense?.paidByUserId ?? widget.me ?? widget.members.firstOrNull?.userId;
  late final Set<String> _split = {
    ...widget.draft?.splitWith ??
        widget.expense?.shares.map((s) => s.userId) ??
        widget.members.where((m) => m.splitsExpenses(widget.me)).map((m) => m.userId),
  };
  late SpendingCategory _category = widget.draft?.category ?? widget.expense?.category ?? SpendingCategory.other;
  late String? _error = widget.error;

  @override
  void dispose() {
    _description.dispose();
    _amount.dispose();
    super.dispose();
  }

  void _save() {
    final cents = parseEuros(_amount.text);
    if (_description.text.trim().isEmpty || cents == null || cents <= 0 || _paidBy == null || _split.isEmpty) {
      setState(() => _error = 'Escreve a descrição, o valor e entre quem se divide.'.tr);
      return;
    }
    Navigator.pop(
      context,
      ExpenseDraft(
        description: _description.text.trim(),
        amountCents: cents,
        paidByUserId: _paidBy!,
        date: widget.expense?.date ?? DateUtils.dateOnly(clock.now()),
        splitWith: [
          for (final m in widget.members)
            if (_split.contains(m.userId)) m.userId,
        ],
        category: _category,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(24, 0, 24, 24 + MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.expense == null ? 'Nova despesa'.tr : 'Mudar despesa'.tr,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _description,
              autofocus: widget.expense == null,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(labelText: 'O quê?'.tr, hintText: 'Supermercado, luz, gás…'.tr),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _amount,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(labelText: 'Valor (€)'.tr, errorText: _error),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<SpendingCategory>(
              initialValue: _category,
              decoration: InputDecoration(labelText: 'Categoria'.tr),
              items: [
                for (final c in SpendingCategory.values)
                  DropdownMenuItem(
                    value: c,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [Icon(c.icon, size: 20), const SizedBox(width: 8), Text(c.label)],
                    ),
                  ),
              ],
              onChanged: (v) => setState(() => _category = v ?? SpendingCategory.other),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: widget.members.any((m) => m.userId == _paidBy) ? _paidBy : null,
              decoration: InputDecoration(labelText: 'Quem pagou'.tr),
              items: [for (final m in widget.members) DropdownMenuItem(value: m.userId, child: Text(m.displayName))],
              onChanged: (v) => setState(() => _paidBy = v),
            ),
            const SizedBox(height: 12),
            Text('Dividir por'.tr, style: Theme.of(context).textTheme.titleSmall),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final m in widget.members)
                  FilterChip(
                    avatar: MemberAvatar(
                      name: m.displayName,
                      color: m.color,
                      emoji: m.avatar,
                      photo: m.photo,
                      size: 24,
                    ),
                    label: Text(m.displayName),
                    selected: _split.contains(m.userId),
                    onSelected: (on) => setState(() => on ? _split.add(m.userId) : _split.remove(m.userId)),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            FilledButton(onPressed: _save, child: Text('Guardar'.tr)),
            if (widget.expense != null)
              TextButton(
                onPressed: () => Navigator.pop(context, _ExpenseEditor.delete),
                child: Text('Apagar a despesa'.tr),
              ),
          ],
        ),
      ),
    );
  }
}
