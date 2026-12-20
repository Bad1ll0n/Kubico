import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../l10n/strings.dart';
import '../shopping/shopping_repository.dart' show newItemId;
import 'dates_pt.dart';
import 'design/components.dart';
import 'payments_view.dart' show paymentIcon, paymentModels;
import 'theme.dart';

/// Criar ou mudar um pagamento que se repete. Começa pelos modelos (Luz, Renda…) e pelo essencial: quanto, quando, de
/// quanto em quanto tempo e quem o vê; o resto está em "Mais opções". Devolve true se algo mudou.
class PaymentEditor extends StatefulWidget {
  const PaymentEditor({required this.household, required this.details, this.payment, this.model, super.key});

  final HouseholdSummary household;
  final HouseholdDetails details;
  final RecurringPayment? payment;

  /// O modelo por onde se começa (posição em [paymentModels]).
  final int? model;

  @override
  State<PaymentEditor> createState() => _PaymentEditorState();
}

class _PaymentEditorState extends State<PaymentEditor> {
  static const _rhythms = [
    (PaymentUnit.week, 1),
    (PaymentUnit.week, 2),
    (PaymentUnit.month, 1),
    (PaymentUnit.month, 2),
    (PaymentUnit.month, 3),
    (PaymentUnit.month, 6),
    (PaymentUnit.year, 1),
  ];

  late final PaymentDraft? _old = widget.payment?.draft;
  late final DateTime _today = widget.details.todayAt(clock.now());
  late final _name = TextEditingController(text: _old?.name ?? '');
  late final _amount = TextEditingController(
    text: switch (_old?.amountCents) {
      final cents? => formatEuros(cents, symbol: false),
      null => '',
    },
  );
  late final _notes = TextEditingController(text: _old?.notes ?? '');
  late final _notice = TextEditingController(text: '${_old?.noticeDays ?? 0}');

  /// Se a resposta se perder, repetir com o mesmo id não duplica.
  final _newId = newItemId();

  late PaymentCategory _category = _old?.category ?? PaymentCategory.other;
  late bool _varies = _old?.isVariable ?? false;
  late PaymentMethod _method = _old?.method ?? PaymentMethod.other;
  late (PaymentUnit, int) _rhythm = (_old?.unit ?? PaymentUnit.month, _old?.interval ?? 1);
  late DueRule _rule = _old?.rule ?? DueRule.fixedDay;
  late DateTime _next = _old?.nextDue ?? _today;
  late DateTime? _end = _old?.endDate;
  late String? _responsible = _old?.responsibleUserId;
  late bool _personal = _old?.isPersonal ?? false;
  late final Set<String> _split = {...?_old?.splitWith};
  late int? _remind = widget.payment == null ? 3 : _old?.remindDaysBefore;
  late DateTime? _contractEnd = _old?.contractEnd;
  late bool _trial = _old?.isTrial ?? false;
  String? _nameError;
  String? _amountError;
  String? _error;
  var _saving = false;

  @override
  void initState() {
    super.initState();
    if (widget.model case final index?) _use(index);
  }

  @override
  void dispose() {
    for (final c in [_name, _amount, _notes, _notice]) {
      c.dispose();
    }
    super.dispose();
  }

  void _use(int index) {
    final model = paymentModels[index];
    _category = model.category;
    _varies = model.varies;
    _method = model.method;
    _name.text = index == paymentModels.length - 1 ? '' : model.name.tr;
  }

  Future<void> _save() async {
    final cents = parseEuros(_amount.text);
    final noAmount = _amount.text.trim().isEmpty;
    setState(() {
      _error = null;
      _nameError = _name.text.trim().isEmpty ? 'Dá um nome ao pagamento.'.tr : null;
      _amountError = noAmount && _varies
          ? null
          : cents == null || cents == 0
          ? 'Escreve o valor, ou diz que varia.'.tr
          : null;
    });
    if (_nameError != null || _amountError != null) return;
    final draft = PaymentDraft(
      name: _name.text.trim(),
      category: _category,
      amountCents: cents,
      isVariable: _varies,
      method: _method,
      unit: _rhythm.$1,
      interval: _rhythm.$2,
      rule: _rhythm.$1 == PaymentUnit.week ? DueRule.fixedDay : _rule,
      nextDue: _next,
      endDate: _end,
      responsibleUserId: _personal ? null : _responsible,
      isPersonal: _personal,
      splitWith: _personal ? const [] : [..._split],
      remindDaysBefore: _remind,
      contractEnd: _contractEnd,
      noticeDays: _contractEnd == null ? 0 : (int.tryParse(_notice.text) ?? 0).clamp(0, 365),
      isTrial: _contractEnd != null && _trial,
      notes: _notes.text.trim().isEmpty ? null : _notes.text.trim(),
    );
    await _send((api) => api.savePayment(widget.household.id, draft, paymentId: widget.payment?.id, newId: _newId));
  }

  Future<void> _delete() async {
    final payment = widget.payment!;
    final paid = payment.lastPaidCents != null;
    final ok = await confirmAction(
      context,
      paid ? 'Terminar «${payment.name}»?'.tr : 'Apagar «${payment.name}»?'.tr,
      paid
          ? 'Deixa de se pagar e de avisar. O que já se pagou fica em «Terminados».'.tr
          : 'Ainda não se pagou nenhuma vez: apaga-se de vez.'.tr,
      paid ? 'Terminar'.tr : 'Apagar'.tr,
    );
    if (ok && mounted) await _send((api) => api.deletePayment(widget.household.id, payment.id));
  }

  Future<void> _send(Future<void> Function(ApiClient api) action) async {
    setState(() => _saving = true);
    try {
      await action(context.read<ApiClient>());
      HapticFeedback.selectionClick();
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = errorText(e);
      });
    }
  }

  Widget _date(String label, DateTime? value, ValueChanged<DateTime?> onChanged, {bool optional = false}) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: const Icon(Icons.event_rounded),
    title: Text(label),
    subtitle: Text(value == null ? 'Sem data'.tr : formatShortDate(value)),
    trailing: optional && value != null
        ? IconButton(
            tooltip: 'Tirar a data'.tr,
            icon: const Icon(Icons.close_rounded),
            onPressed: () => setState(() => onChanged(null)),
          )
        : null,
    onTap: () async {
      final initial = value ?? _next;
      final earliest = DateTime(_today.year - 1, _today.month, _today.day);
      final picked = await showDatePicker(
        context: context,
        initialDate: initial,
        firstDate: initial.isBefore(earliest) ? initial : earliest,
        lastDate: DateTime(_today.year + 40),
      );
      if (picked != null && mounted) setState(() => onChanged(picked));
    },
  );

  Widget _choice<T>(String label, T value, List<(T, String)> options, ValueChanged<T> onChanged) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: DropdownButtonFormField<T>(
      // Um modelo novo muda também o que está escolhido aqui.
      key: ValueKey((label, value)),
      initialValue: value,
      isExpanded: true,
      decoration: InputDecoration(labelText: label),
      items: [for (final (v, text) in options) DropdownMenuItem(value: v, child: Text(text))],
      onChanged: (v) => setState(() => onChanged(v as T)),
    ),
  );

  Widget _hint(String text) => Text(
    text,
    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isNew = widget.payment == null;
    final adults = [...widget.details.members.where((m) => m.role != HouseholdRole.child)];
    return Scaffold(
      appBar: AppBar(title: Text(isNew ? 'Novo pagamento'.tr : 'Mudar o pagamento'.tr)),
      body: ListView(
        padding: readablePadding(context, bottom: 24),
        children: [
          if (isNew)
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final (i, model) in paymentModels.indexed)
                  ActionChip(
                    avatar: Icon(paymentIcon(model.category)),
                    label: Text(model.name.tr),
                    onPressed: () => setState(() => _use(i)),
                  ),
              ],
            ),
          const SizedBox(height: 12),
          TextField(
            controller: _name,
            maxLength: 100,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(labelText: 'Nome do pagamento'.tr, counterText: '', errorText: _nameError),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _amount,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: _varies ? 'Valor habitual (€, opcional)'.tr : 'Valor (€)'.tr,
              errorText: _amountError,
            ),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('O valor varia'.tr),
            subtitle: Text('Como a luz ou a água: pergunta-se quanto foi ao pagar.'.tr),
            value: _varies,
            onChanged: (v) => setState(() => _varies = v),
          ),
          _date('Próximo pagamento'.tr, _next, (d) => _next = d!),
          _choice('Repete-se'.tr, _rhythm, [
            for (final r in {..._rhythms, _rhythm}) (r, describeRhythm(r.$1, r.$2)),
          ], (r) => _rhythm = r),
          const SizedBox(height: 16),
          if (isNew) ...[
            Text('Quem vê'.tr, style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                for (final personal in [false, true])
                  ChoiceChip(
                    avatar: Icon(personal ? Icons.lock_rounded : Icons.cottage_rounded),
                    label: Text(personal ? 'Só eu'.tr : 'A casa'.tr),
                    selected: _personal == personal,
                    showCheckmark: false,
                    onSelected: (_) => setState(() => _personal = personal),
                  ),
              ],
            ),
            const SizedBox(height: 4),
          ],
          _hint(
            _personal
                ? 'Só tu o vês: nem quem administra a casa sabe que existe.'.tr
                : 'Os adultos da casa veem-no; os convidados, só se o dividirem ou tratarem dele. As crianças nunca.'
                      .tr,
          ),
          const SizedBox(height: 12),
          if (!_personal && adults.length > 1) ..._people(theme, adults),
          const SizedBox(height: 8),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            shape: const Border(),
            title: Text('Mais opções'.tr),
            subtitle: Text('Forma de pagar, avisos, contrato e notas'.tr),
            childrenPadding: const EdgeInsets.only(bottom: 8),
            children: _more(),
          ),
          if (_error case final error?)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Semantics(
                liveRegion: true,
                child: Text(error, style: TextStyle(color: theme.colorScheme.error)),
              ),
            ),
          const SizedBox(height: 8),
          FilledButton(onPressed: _saving ? null : _save, child: Text('Guardar'.tr)),
          if (!isNew)
            TextButton(
              onPressed: _saving ? null : _delete,
              child: Text(widget.payment!.lastPaidCents != null ? 'Terminar o pagamento'.tr : 'Apagar o pagamento'.tr),
            ),
        ],
      ),
    );
  }

  List<Widget> _people(ThemeData theme, List<Member> adults) => [
    _choice<String?>('Quem trata'.tr, adults.any((m) => m.userId == _responsible) ? _responsible : null, [
      (null, 'Ninguém em especial'.tr),
      for (final m in adults) (m.userId, m.displayName),
    ], (v) => _responsible = v),
    const SizedBox(height: 16),
    Text('Dividir por'.tr, style: theme.textTheme.titleSmall),
    _hint('Se escolheres pessoas, cada pagamento cria uma despesa em partes iguais.'.tr),
    const SizedBox(height: 4),
    Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        for (final m in adults)
          FilterChip(
            avatar: MemberAvatar(name: m.displayName, color: m.color, emoji: m.avatar, photo: m.photo, size: 24),
            label: Text(m.displayName),
            selected: _split.contains(m.userId),
            onSelected: (on) => setState(() => on ? _split.add(m.userId) : _split.remove(m.userId)),
          ),
      ],
    ),
  ];

  List<Widget> _more() => [
    _choice('Como se paga'.tr, _method, [for (final m in PaymentMethod.values) (m, m.label)], (m) => _method = m),
    if (_method.isAutomatic)
      Padding(
        padding: const EdgeInsets.only(top: 4),
        child: _hint('Sai sozinho da conta: o Kubico avisa antes e depois pede para confirmares.'.tr),
      ),
    _choice('Tipo'.tr, _category, [for (final c in PaymentCategory.values) (c, c.label)], (c) => _category = c),
    if (_rhythm.$1 != PaymentUnit.week)
      _choice('Dia'.tr, _rule, [for (final r in DueRule.values) (r, r.label)], (r) => _rule = r),
    _choice<int?>('Avisar'.tr, _remind, [
      for (final d in {null, 0, 1, 3, 7, 15, _remind})
        (
          d,
          switch (d) {
            null => 'Não avisar'.tr,
            0 => 'Só no próprio dia'.tr,
            1 => '1 dia antes'.tr,
            final n => '$n dias antes'.tr,
          },
        ),
    ], (d) => _remind = d),
    _date('Último pagamento'.tr, _end, (d) => _end = d, optional: true),
    _date('Fim do contrato ou da experiência'.tr, _contractEnd, (d) => _contractEnd = d, optional: true),
    if (_contractEnd != null) ...[
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text('É uma experiência grátis'.tr),
        value: _trial,
        onChanged: (v) => setState(() => _trial = v),
      ),
      TextField(
        controller: _notice,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(3)],
        decoration: InputDecoration(
          labelText: 'Dias de aviso para cancelar'.tr,
          helperText: 'O Kubico lembra a tempo de decidires se continuas.'.tr,
          helperMaxLines: 3,
        ),
      ),
    ],
    const SizedBox(height: 12),
    TextField(
      controller: _notes,
      maxLength: 1000,
      minLines: 1,
      maxLines: 4,
      decoration: InputDecoration(
        labelText: 'Notas'.tr,
        counterText: '',
        helperText: 'Nunca escrevas aqui IBAN, cartões, PIN nem palavras-passe.'.tr,
        helperMaxLines: 3,
      ),
    ),
  ];
}
