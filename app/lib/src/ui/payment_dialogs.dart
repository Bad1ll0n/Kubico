import 'package:flutter/material.dart';

import '../api/models.dart';
import '../l10n/strings.dart';
import 'dates_pt.dart';
import 'payment_amounts.dart';
import 'theme.dart';

typedef PaidDetails = ({int amountCents, DateTime paidOn, String? paidByUserId});

String? _amountErrorOf(String text) {
  final cents = parseEuros(text);
  return cents == null || cents == 0 ? 'Escreve o valor, por exemplo 61,50.'.tr : null;
}

/// Quanto, quando e quem pagou.
class PayDialog extends StatefulWidget {
  const PayDialog({required this.due, required this.details, required this.today, required this.me, super.key});

  final DuePayment due;
  final HouseholdDetails details;
  final DateTime today;
  final String? me;

  @override
  State<PayDialog> createState() => _PayDialogState();
}

class _PayDialogState extends State<PayDialog> {
  late final _amount = TextEditingController(
    text: switch (widget.due.amountCents) {
      final cents? => formatEuros(cents, symbol: false),
      null => '',
    },
  );

  // O que sai sozinho da conta saiu no dia marcado; o resto paga-se hoje.
  late DateTime _paidOn = widget.due.state == DueState.toConfirm ? widget.due.dueDate : widget.today;
  late String? _paidBy = widget.due.isAutomatic ? widget.due.responsibleUserId ?? widget.me : widget.me;
  String? _error;

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  void _save() {
    setState(() => _error = _amountErrorOf(_amount.text));
    if (_error != null) return;
    Navigator.pop<PaidDetails>(context, (
      amountCents: parseEuros(_amount.text)!,
      paidOn: _paidOn,
      paidByUserId: widget.due.isPersonal ? null : _paidBy,
    ));
  }

  Future<void> _pickDay() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _paidOn,
      firstDate: DateTime(widget.today.year - 2),
      lastDate: widget.today,
    );
    if (picked != null && mounted) setState(() => _paidOn = picked);
  }

  @override
  Widget build(BuildContext context) {
    final adults = [...widget.details.members.where((m) => m.role != HouseholdRole.child)];
    return AlertDialog(
      title: Text('Quanto se pagou de «${widget.due.name}»?'.tr),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _amount,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(labelText: 'Valor (€)'.tr, errorText: _error),
              onSubmitted: (_) => _save(),
            ),
            const SizedBox(height: 8),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.event_rounded),
              title: Text('Dia em que se pagou'.tr),
              subtitle: Text(formatShortDate(_paidOn)),
              onTap: _pickDay,
            ),
            if (!widget.due.isPersonal && adults.length > 1)
              DropdownButtonFormField<String>(
                initialValue: adults.any((m) => m.userId == _paidBy) ? _paidBy : null,
                isExpanded: true,
                decoration: InputDecoration(labelText: 'Quem pagou'.tr),
                items: [for (final m in adults) DropdownMenuItem(value: m.userId, child: Text(m.displayName))],
                onChanged: (v) => setState(() => _paidBy = v),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text('Cancelar'.tr)),
        FilledButton(onPressed: _save, child: Text('Registar'.tr)),
      ],
    );
  }
}

typedef BillDetails = ({int? amountCents, String? entity, String? reference});

/// A fatura que chegou: quanto é e, se for por Multibanco, a entidade e a referência.
class BillDialog extends StatefulWidget {
  const BillDialog({required this.due, super.key});

  final DuePayment due;

  @override
  State<BillDialog> createState() => _BillDialogState();
}

class _BillDialogState extends State<BillDialog> {
  late final _amount = TextEditingController(
    text: widget.due.isEstimate || widget.due.amountCents == null
        ? ''
        : formatEuros(widget.due.amountCents!, symbol: false),
  );
  final _entity = TextEditingController();
  final _reference = TextEditingController();

  /// Já há uma referência guardada e não se quer mudar.
  late var _keep = widget.due.hasReference;
  String? _amountError;
  String? _referenceError;

  @override
  void dispose() {
    _amount.dispose();
    _entity.dispose();
    _reference.dispose();
    super.dispose();
  }

  void _save() {
    final entity = _entity.text.replaceAll(RegExp(r'\s'), '');
    final reference = _reference.text.replaceAll(RegExp(r'\s'), '');
    final valid = RegExp(r'^\d{5}$').hasMatch(entity) && RegExp(r'^\d{9}$').hasMatch(reference);
    setState(() {
      _amountError = _amount.text.trim().isEmpty ? null : _amountErrorOf(_amount.text);
      _referenceError = _keep || valid || (entity.isEmpty && reference.isEmpty)
          ? null
          : 'A entidade tem 5 algarismos e a referência 9.'.tr;
    });
    if (_amountError != null || _referenceError != null) return;
    Navigator.pop<BillDetails>(context, (
      amountCents: parseEuros(_amount.text),
      entity: _keep ? null : entity,
      reference: _keep ? null : reference,
    ));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('Fatura de «${widget.due.name}»'.tr),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _amount,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: 'Valor (€)'.tr, errorText: _amountError),
          ),
          const SizedBox(height: 12),
          if (_keep)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('A referência está guardada.'.tr),
              trailing: TextButton(onPressed: () => setState(() => _keep = false), child: Text('Mudar'.tr)),
            )
          else ...[
            TextField(
              controller: _entity,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: 'Entidade Multibanco (opcional)'.tr),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _reference,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: 'Referência (opcional)'.tr,
                errorText: _referenceError,
                errorMaxLines: 3,
                helperText: 'Guarda-se cifrada e apaga-se depois de pago.'.tr,
                helperMaxLines: 3,
              ),
            ),
          ],
        ],
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: Text('Cancelar'.tr)),
      FilledButton(onPressed: _save, child: Text('Guardar'.tr)),
    ],
  );
}

/// O que já se pagou (ou saltou) de um pagamento, do mais recente para o mais antigo.
class PaymentHistorySheet extends StatelessWidget {
  const PaymentHistorySheet({
    required this.title,
    required this.history,
    required this.details,
    required this.onUndo,
    super.key,
  });

  final String title;
  final Future<List<PaymentHistoryEntry>> history;
  final HouseholdDetails details;
  final void Function(PaymentHistoryEntry entry)? onUndo;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: FutureBuilder(
      future: history,
      builder: (context, snapshot) {
        final entries = snapshot.data;
        return ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.only(bottom: 16),
          children: [
            ListTile(title: Text(title, style: Theme.of(context).textTheme.titleLarge)),
            if (snapshot.hasError)
              ListTile(title: Text(errorText(snapshot.error!)))
            else if (entries == null)
              const Center(child: CircularProgressIndicator())
            else if (entries.isEmpty)
              ListTile(title: Text('Ainda não se pagou nenhuma vez.'.tr))
            else
              for (final (i, e) in entries.indexed)
                ListTile(
                  title: Text(
                    e.skipped ? 'Sem nada a pagar'.tr : PaymentAmounts.text(e.amountCents),
                    style: const TextStyle(fontFeatures: tabularFigures),
                  ),
                  subtitle: Text(
                    [
                      'Vencimento: ${formatShortDate(e.dueDate)}'.tr,
                      if (details.member(e.paidByUserId) case final m?) 'Pagou ${m.displayName}'.tr,
                    ].join(' · '),
                  ),
                  // Só o mais recente se desfaz aqui: um engano de há meses já não se volta a pôr por pagar.
                  trailing: i == 0 && onUndo != null
                      ? TextButton(onPressed: () => onUndo!(e), child: Text('Desfazer'.tr))
                      : null,
                ),
          ],
        );
      },
    ),
  );
}
