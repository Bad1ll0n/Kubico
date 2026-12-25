import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../l10n/strings.dart';
import '../realtime/household_realtime.dart';
import '../realtime/live_loader.dart';
import '../shopping/shopping_repository.dart' show newItemId;
import 'dates_pt.dart';
import 'design/components.dart';
import 'theme.dart';

class _BudgetData {
  _BudgetData(this.details, this.budget, this.goals);

  final HouseholdDetails details;
  final BudgetMonth budget;
  final List<SavingsGoal> goals;
}

/// O orçamento do mês (o gasto por categoria e os limites) e a poupança (objetivos da família e mealheiros).
class BudgetView extends StatefulWidget {
  const BudgetView({super.key, required this.household});

  final HouseholdSummary household;

  @override
  State<BudgetView> createState() => _BudgetViewState();
}

class _BudgetViewState extends State<BudgetView> {
  late DateTime _month = DateTime(clock.now().year, clock.now().month);

  late final LiveLoader<_BudgetData> _loader = LiveLoader(
    realtime: context.read<HouseholdRealtime>(),
    when: (event) => event is ExpensesChanged || event is SavingsChanged || event is MembersChanged,
    fetch: () async {
      final api = context.read<ApiClient>();
      final (details, budget, goals) = await (
        api.getHousehold(_id),
        api.getBudget(_id, month: _month),
        api.getSavings(_id),
      ).wait;
      return _BudgetData(details, budget, goals);
    },
  );

  String get _id => widget.household.id;

  ApiClient get _api => context.read<ApiClient>();

  ModuleAccess get _access => widget.household.accessTo(HouseholdModule.expenses);

  @override
  void dispose() {
    _loader.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
      await _loader.load();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  void _moveMonth(int by) {
    setState(() => _month = DateTime(_month.year, _month.month + by));
    _loader.load();
  }

  Future<void> _editLimits(BudgetMonth budget) async {
    final limits = await showModalBottomSheet<Map<SpendingCategory, int?>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _LimitsSheet(current: {for (final c in budget.categories) c.category: c.limitCents}),
    );
    if (limits != null) await _run(() => _api.saveBudgetLimits(_id, limits));
  }

  Future<void> _editGoal(HouseholdDetails details, SavingsGoal? goal) async {
    final result = await showModalBottomSheet<Object>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _GoalSheet(goal: goal, members: details.members),
    );
    switch (result) {
      case _GoalSheet.delete:
        await _run(() => _api.deleteSavingsGoal(_id, goal!.id));
      case final _GoalDraft draft:
        await _run(
          () => _api.saveSavingsGoal(
            _id,
            id: goal?.id ?? newItemId(),
            isNew: goal == null,
            name: draft.name,
            targetCents: draft.targetCents,
            ownerUserId: draft.ownerUserId,
            deadline: draft.deadline,
          ),
        );
    }
  }

  Future<void> _move(SavingsGoal goal, {required bool put}) async {
    final result = await showModalBottomSheet<(int, String?)>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _MovementSheet(goal: goal, put: put),
    );
    if (result == null) return;
    final (cents, note) = result;
    await _run(
      () => _api.addSavingsMovement(_id, goal.id, id: newItemId(), amountCents: put ? cents : -cents, note: note),
    );
  }

  @override
  Widget build(BuildContext context) => LiveLoaderView(loader: _loader, builder: _content);

  Widget _content(BuildContext context, _BudgetData data) {
    final theme = Theme.of(context);
    final budget = data.budget;
    final limited = budget.categories.where((c) => c.limitCents != null).fold(0, (sum, c) => sum + c.spentCents);
    final newGoal = _access.canManage
        ? TextButton(onPressed: () => _editGoal(data.details, null), child: Text('Novo objetivo'.tr))
        : null;
    final now = clock.now();
    final isCurrent = _month.year == now.year && _month.month == now.month;
    return ListView(
      padding: readablePadding(context),
      children: [
        Row(
          children: [
            IconButton(
              tooltip: 'Mês anterior'.tr,
              icon: const Icon(Icons.chevron_left_rounded),
              onPressed: () => _moveMonth(-1),
            ),
            Expanded(
              child: Text(
                '${monthName(_month.month)} ${_month.year}',
                textAlign: TextAlign.center,
                style: theme.textTheme.titleLarge,
              ),
            ),
            IconButton(
              tooltip: 'Mês seguinte'.tr,
              icon: const Icon(Icons.chevron_right_rounded),
              onPressed: isCurrent ? null : () => _moveMonth(1),
            ),
          ],
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Gasto no mês'.tr, style: theme.textTheme.titleSmall),
                Text(formatEuros(budget.spentCents), style: theme.textTheme.headlineSmall),
                // Só o que tem limite se compara com os limites: o resto não gasta o orçamento de ninguém.
                if (budget.limitCents case final limit? when limit > 0) ...[
                  const SizedBox(height: 8),
                  _Bar(value: limited / limit),
                  const SizedBox(height: 4),
                  Text(
                    'Nas categorias com limite: ${formatEuros(limited)} / ${formatEuros(limit)}'.tr,
                    style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ],
              ],
            ),
          ),
        ),
        SectionHeader(
          'Por categoria'.tr,
          icon: Icons.pie_chart_rounded,
          action: _access.canManage
              ? TextButton(onPressed: () => _editLimits(budget), child: Text('Limites'.tr))
              : null,
        ),
        if (budget.categories.isEmpty)
          StateView(
            icon: Icons.savings_rounded,
            title: 'Ainda não há despesas este mês.'.tr,
            message: 'Escolhe a categoria ao registar uma despesa e define limites para saber quando estás perto.'.tr,
            inList: true,
          ),
        for (final c in budget.categories) _category(c),
        SectionHeader('Poupança'.tr, icon: Icons.savings_rounded, action: hasLargeText(context) ? null : newGoal),
        if (hasLargeText(context) && newGoal != null) newGoal,
        if (data.goals.isEmpty)
          StateView(
            icon: Icons.savings_rounded,
            title: 'Sem objetivos de poupança.'.tr,
            message: 'As férias, um carro novo ou o mealheiro de uma criança.'.tr,
            inList: true,
          ),
        for (final g in data.goals) _goal(data.details, g),
      ],
    );
  }

  Widget _category(CategorySpending c) {
    final theme = Theme.of(context);
    final used = c.used;
    // Com letra grande, o valor passa para baixo do nome.
    final large = hasLargeText(context);
    final amount = Text(
      c.limitCents == null ? formatEuros(c.spentCents) : '${formatEuros(c.spentCents)} / ${formatEuros(c.limitCents!)}',
      style: theme.textTheme.bodyMedium,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(c.category.icon, size: 20, color: theme.colorScheme.onSurfaceVariant),
              const SizedBox(width: 8),
              Expanded(child: Text(c.category.label, style: theme.textTheme.bodyLarge)),
              if (!large) amount,
            ],
          ),
          if (large) amount,
          if (used != null) ...[
            const SizedBox(height: 4),
            _Bar(value: used),
            if (used >= 1)
              Text(
                'Passou o limite em ${formatEuros(c.spentCents - c.limitCents!)}'.tr,
                style: theme.textTheme.bodySmall?.copyWith(color: context.kubico.warning),
              ),
          ],
        ],
      ),
    );
  }

  Widget _goal(HouseholdDetails details, SavingsGoal g) {
    final theme = Theme.of(context);
    final owner = g.ownerUserId == null ? null : details.member(g.ownerUserId!);
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (owner != null) ...[
                  MemberAvatar(
                    name: owner.displayName,
                    color: owner.color,
                    emoji: owner.avatar,
                    photo: owner.photo,
                    size: 32,
                  ),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(g.name, style: theme.textTheme.titleMedium),
                      Text(
                        [
                          if (owner != null) 'Mealheiro de ${owner.displayName}'.tr else 'Da família'.tr,
                          if (g.deadline case final d?) 'até ${formatShortDate(d)}'.tr,
                        ].join(' · '),
                        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                if (_access.canManage)
                  IconButton(
                    tooltip: 'Mudar «${g.name}»'.tr,
                    icon: const Icon(Icons.edit_rounded),
                    onPressed: () => _editGoal(details, g),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text('${formatEuros(g.savedCents)} / ${formatEuros(g.targetCents)}', style: theme.textTheme.titleLarge),
            const SizedBox(height: 4),
            _Bar(value: g.progress, saving: true),
            if (g.reached)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('Objetivo cumprido!'.tr, style: TextStyle(color: context.kubico.success)),
              ),
            if (_access.canParticipate)
              Wrap(
                spacing: 8,
                children: [
                  TextButton.icon(
                    onPressed: () => _move(g, put: true),
                    icon: const Icon(Icons.add_rounded),
                    label: Text('Pôr'.tr),
                  ),
                  if (g.savedCents > 0)
                    TextButton.icon(
                      onPressed: () => _move(g, put: false),
                      icon: const Icon(Icons.remove_rounded),
                      label: Text('Tirar'.tr),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// Uma barra de progresso: na poupança cresce em verde; no orçamento passa a cor de aviso aos 80 %.
class _Bar extends StatelessWidget {
  const _Bar({required this.value, this.saving = false});

  final double value;
  final bool saving;

  @override
  Widget build(BuildContext context) {
    final kubico = context.kubico;
    final color = saving ? kubico.success : (value >= 0.8 ? kubico.warning : Theme.of(context).colorScheme.primary);
    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: LinearProgressIndicator(
        value: value.clamp(0, 1).toDouble(),
        minHeight: 8,
        color: color,
        backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
      ),
    );
  }
}

/// O limite por mês de cada categoria (vazio = sem limite).
class _LimitsSheet extends StatefulWidget {
  const _LimitsSheet({required this.current});

  final Map<SpendingCategory, int?> current;

  @override
  State<_LimitsSheet> createState() => _LimitsSheetState();
}

class _LimitsSheetState extends State<_LimitsSheet> {
  late final _fields = {
    for (final c in SpendingCategory.values)
      c: TextEditingController(
        text: switch (widget.current[c]) {
          final cents? => formatEuros(cents, symbol: false),
          null => '',
        },
      ),
  };

  @override
  void dispose() {
    for (final f in _fields.values) {
      f.dispose();
    }
    super.dispose();
  }

  /// As que têm algo escrito que não é um valor: não se guardam como "sem limite" sem a pessoa dar por isso.
  Set<SpendingCategory> _wrong = {};

  void _save() {
    final limits = {for (final e in _fields.entries) e.key: parseEuros(e.value.text)};
    final wrong = {
      for (final e in _fields.entries)
        if (e.value.text.trim().isNotEmpty && limits[e.key] == null) e.key,
    };
    if (wrong.isNotEmpty) {
      setState(() => _wrong = wrong);
      return;
    }
    Navigator.pop(context, limits);
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Limites por mês'.tr, style: Theme.of(context).textTheme.titleLarge),
          Text('Deixa em branco as categorias sem limite.'.tr),
          const SizedBox(height: 12),
          for (final c in SpendingCategory.values)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: TextField(
                controller: _fields[c],
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(
                  labelText: c.label,
                  prefixIcon: Icon(c.icon),
                  suffixText: '€',
                  errorText: _wrong.contains(c) ? 'Escreve o valor.'.tr : null,
                ),
              ),
            ),
          FilledButton(onPressed: _save, child: Text('Guardar'.tr)),
        ],
      ),
    ),
  );
}

class _GoalDraft {
  const _GoalDraft(this.name, this.targetCents, this.ownerUserId, this.deadline);

  final String name;
  final int targetCents;
  final String? ownerUserId;
  final DateTime? deadline;
}

/// Um objetivo novo ou mudado: nome, quanto, de quem (a família ou o mealheiro de alguém) e até quando.
class _GoalSheet extends StatefulWidget {
  const _GoalSheet({required this.goal, required this.members});

  static const delete = 'apagar';

  final SavingsGoal? goal;
  final List<Member> members;

  @override
  State<_GoalSheet> createState() => _GoalSheetState();
}

class _GoalSheetState extends State<_GoalSheet> {
  late final _name = TextEditingController(text: widget.goal?.name ?? '');
  late final _target = TextEditingController(
    text: widget.goal == null ? '' : formatEuros(widget.goal!.targetCents, symbol: false),
  );
  late String? _owner = widget.goal?.ownerUserId;
  late DateTime? _deadline = widget.goal?.deadline;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _target.dispose();
    super.dispose();
  }

  void _save() {
    final cents = parseEuros(_target.text);
    if (_name.text.trim().isEmpty || cents == null || cents <= 0) {
      setState(() => _error = 'Escreve o nome e quanto queres juntar.'.tr);
      return;
    }
    Navigator.pop(context, _GoalDraft(_name.text.trim(), cents, _owner, _deadline));
  }

  Future<void> _delete() async {
    final sure = await confirmAction(
      context,
      'Apagar «${widget.goal!.name}»?'.tr,
      'O que lá está registado deixa de aparecer. Isto não se pode desfazer.'.tr,
      'Apagar'.tr,
    );
    if (sure && mounted) Navigator.pop(context, _GoalSheet.delete);
  }

  Future<void> _pickDeadline() async {
    final now = clock.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _deadline ?? DateTime(now.year, now.month + 6, now.day),
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 20),
    );
    if (picked != null) setState(() => _deadline = picked);
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.goal == null ? 'Novo objetivo'.tr : 'Mudar objetivo'.tr,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _name,
            maxLength: 60,
            buildCounter: quietCounter,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(labelText: 'Para quê?'.tr, hintText: 'Férias, bicicleta…'.tr),
          ),
          TextField(
            controller: _target,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: 'Quanto queres juntar'.tr, suffixText: '€', errorText: _error),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String?>(
            initialValue: _owner,
            decoration: InputDecoration(labelText: 'De quem'.tr),
            items: [
              DropdownMenuItem(value: null, child: Text('Da família'.tr)),
              for (final m in widget.members)
                DropdownMenuItem(value: m.userId, child: Text('Mealheiro de ${m.displayName}'.tr)),
            ],
            onChanged: (v) => setState(() => _owner = v),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.event_rounded),
            title: Text(_deadline == null ? 'Sem prazo'.tr : 'Até ${formatShortDate(_deadline!)}'.tr),
            trailing: _deadline == null
                ? null
                : IconButton(
                    tooltip: 'Sem prazo'.tr,
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => setState(() => _deadline = null),
                  ),
            onTap: _pickDeadline,
          ),
          const SizedBox(height: 8),
          FilledButton(onPressed: _save, child: Text('Guardar'.tr)),
          if (widget.goal != null)
            TextButton(
              onPressed: _delete,
              style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
              child: Text('Apagar o objetivo'.tr),
            ),
        ],
      ),
    ),
  );
}

/// Pôr ou tirar dinheiro de um objetivo.
class _MovementSheet extends StatefulWidget {
  const _MovementSheet({required this.goal, required this.put});

  final SavingsGoal goal;
  final bool put;

  @override
  State<_MovementSheet> createState() => _MovementSheetState();
}

class _MovementSheetState extends State<_MovementSheet> {
  final _amount = TextEditingController();
  final _note = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  void _save() {
    final cents = parseEuros(_amount.text);
    if (cents == null || cents <= 0) {
      setState(() => _error = 'Escreve o valor.'.tr);
      return;
    }
    if (!widget.put && cents > widget.goal.savedCents) {
      setState(() => _error = 'Só há ${formatEuros(widget.goal.savedCents)} poupados.'.tr);
      return;
    }
    final note = _note.text.trim();
    Navigator.pop(context, (cents, note.isEmpty ? null : note));
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          widget.put ? 'Pôr em «${widget.goal.name}»'.tr : 'Tirar de «${widget.goal.name}»'.tr,
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _amount,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: 'Valor'.tr, suffixText: '€', errorText: _error),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _note,
          maxLength: 100,
          buildCounter: quietCounter,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(labelText: 'Nota (opcional)'.tr, hintText: 'Da mesada, prenda da avó…'.tr),
        ),
        FilledButton(onPressed: _save, child: Text(widget.put ? 'Pôr'.tr : 'Tirar'.tr)),
      ],
    ),
  );
}
