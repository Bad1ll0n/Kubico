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
import 'dates_pt.dart';
import 'design/components.dart';
import 'meter_words.dart';
import 'payment_amounts.dart';
import 'theme.dart';

/// Os contadores da água, da luz e do gás: quando é a próxima leitura, quanto se gastou em cada mês e as leituras
/// feitas. Segue as permissões das Despesas: quem as usa escreve leituras, quem as gere muda os contadores.
class MetersScreen extends StatefulWidget {
  const MetersScreen({super.key, required this.household});

  final HouseholdSummary household;

  @override
  State<MetersScreen> createState() => _MetersScreenState();
}

class _MetersScreenState extends State<MetersScreen> {
  late final LiveLoader<(HouseholdDetails, List<Meter>)> _loader = LiveLoader(
    realtime: context.read<HouseholdRealtime>(),
    when: (event) => event is MetersChanged || event is MembersChanged,
    fetch: () => (_api.getHousehold(_id), _api.getMeters(_id)).wait,
  );

  /// Os contadores em que se pediu para ver todos os meses.
  final _allMonths = <String>{};

  ApiClient get _api => context.read<ApiClient>();

  String get _id => widget.household.id;

  ModuleAccess get _access => widget.household.accessTo(HouseholdModule.expenses);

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

  Future<T?> _sheet<T>(Widget child) =>
      showModalBottomSheet<T>(context: context, isScrollControlled: true, showDragHandle: true, builder: (_) => child);

  Future<void> _edit(Meter? meter, DateTime today) async {
    final saved = await _sheet<bool>(
      _MeterSheet(
        meter: meter,
        today: today,
        onSave: (draft) => _api.saveMeter(_id, draft, isNew: meter == null),
      ),
    );
    if (!mounted || saved == null) return;
    await (saved ? _loader.load() : _run(() => _api.deleteMeter(_id, meter!.id)));
  }

  Future<void> _read(Meter meter, DateTime today) async {
    final saved = await _sheet<bool>(
      _ReadingSheet(meter: meter, today: today, onSave: (reading) => _api.addMeterReading(_id, meter.id, reading)),
    );
    if (saved != null && mounted) await _loader.load();
  }

  Future<void> _deleteReading(Meter meter, MeterReading reading) async {
    final sure = await confirmAction(
      context,
      'Apagar a leitura de ${formatShortDate(reading.date)}?'.tr,
      'O gasto dos meses volta a calcular-se sem ela. Isto não se pode desfazer.'.tr,
      'Apagar'.tr,
    );
    if (sure) await _run(() => _api.deleteMeterReading(_id, meter.id, reading.id));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('Contadores'.tr)),
    body: ValueListenableBuilder(
      valueListenable: PaymentAmounts.hidden,
      builder: (_, _, _) => LiveLoaderView(loader: _loader, builder: _content),
    ),
  );

  Widget _content(BuildContext context, (HouseholdDetails, List<Meter>) data) {
    final (details, meters) = data;
    final today = details.todayAt(clock.now());
    return ListView(
      padding: readablePadding(context, bottom: 24),
      children: [
        if (meters.isEmpty)
          StateView(
            icon: Icons.speed_rounded,
            color: context.kubico.area(KubicoArea.money).color,
            title: 'Ainda não há contadores'.tr,
            message: _access.canManage
                ? 'Junta o da água, da luz ou do gás: o Kubico lembra o dia da leitura e mostra o gasto de cada mês.'.tr
                : 'Quando alguém juntar um contador, aparece aqui.'.tr,
            inList: true,
          ),
        for (final meter in meters) _meter(details, meter, today),
        if (_access.canManage)
          TextButton.icon(
            onPressed: () => _edit(null, today),
            icon: const Icon(Icons.add_rounded),
            label: Text('Juntar contador'.tr),
          ),
      ],
    );
  }

  Widget _meter(HouseholdDetails details, Meter meter, DateTime today) {
    final theme = Theme.of(context);
    final due = meter.nextDue;
    final isDue = due != null && !due.isAfter(today);
    final facts = [
      if (meter.reference case final v?) ('Referência'.tr, v),
      if (meter.unitPrice case final v?) ('Preço por ${meter.kind.unit}'.tr, '${formatUnitPrice(v)} €'),
      if (meter.notes case final v?) ('Notas'.tr, v),
    ];
    return Card(
      key: ValueKey('meter-${meter.id}'),
      margin: const EdgeInsets.only(bottom: KubicoSpace.s16),
      child: Padding(
        padding: const EdgeInsets.all(KubicoSpace.s16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 20,
                  backgroundColor: theme.colorScheme.secondaryContainer,
                  foregroundColor: theme.colorScheme.onSecondaryContainer,
                  child: Icon(meterIcon(meter.kind)),
                ),
                const SizedBox(width: KubicoSpace.s12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(meter.name, style: theme.textTheme.titleLarge),
                      if (due != null)
                        Text(
                          describeMeterDue(due, today),
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: due.isBefore(today) ? context.kubico.warning : theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                if (_access.canManage)
                  IconButton(
                    tooltip: 'Mudar «${meter.name}»'.tr,
                    icon: const Icon(Icons.edit_rounded),
                    onPressed: () => _edit(meter, today),
                  ),
              ],
            ),
            if (meter.unusualPercent case final percent? when meter.kind != MeterKind.other) _unusual(meter, percent),
            const SizedBox(height: KubicoSpace.s12),
            if (_access.canParticipate)
              isDue
                  ? FilledButton.icon(
                      onPressed: () => _read(meter, today),
                      icon: const Icon(Icons.speed_rounded),
                      label: Text('Escrever a leitura'.tr),
                    )
                  : OutlinedButton.icon(
                      onPressed: () => _read(meter, today),
                      icon: const Icon(Icons.speed_rounded),
                      label: Text('Escrever a leitura'.tr),
                    ),
            const SizedBox(height: KubicoSpace.s12),
            ..._months(meter),
            if (meter.readings.isNotEmpty)
              _section('Leituras'.tr, [for (final r in meter.readings) _reading(details, meter, r)]),
            if (facts.isNotEmpty || meter.phone != null)
              _section('Para comunicar a leitura'.tr, [
                if (meter.phone case final phone?) ...[CallButton(phone), const SizedBox(height: KubicoSpace.s8)],
                for (final (label, value) in facts) _Fact(label, value),
              ]),
          ],
        ),
      ),
    );
  }

  /// Só aviso: pode haver uma razão (visitas, frio), mas uma fuga vê-se primeiro aqui.
  Widget _unusual(Meter meter, int percent) {
    final colors = context.kubico;
    // O espaço que não quebra: o "%" não fica sozinho na linha seguinte.
    final more = '$percent\u00A0%';
    return Padding(
      padding: const EdgeInsets.only(top: KubicoSpace.s12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.trending_up_rounded, color: colors.warning),
          const SizedBox(width: KubicoSpace.s8),
          Expanded(
            child: Text(
              [
                'Desde a leitura anterior, gastou-se mais $more por dia do que o habitual.'.tr,
                if (meter.kind == MeterKind.water) 'Se nada mudou em casa, vê se há uma fuga.'.tr,
              ].join(' '),
              style: TextStyle(color: colors.warning),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _months(Meter meter) {
    final theme = Theme.of(context);
    if (meter.months.isEmpty) {
      return [
        Text(
          meter.readings.isEmpty
              ? 'Escreve a primeira leitura para começar a contar.'.tr
              : 'Com a próxima leitura já se vê o gasto de cada mês.'.tr,
          style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ];
    }
    final all = _allMonths.contains(meter.id);
    final shown = meter.months.reversed.take(all ? 24 : 6).toList();
    final most = shown.map((m) => m.amount).reduce((a, b) => a > b ? a : b);
    final last = meter.months.lastWhere((m) => m.isWhole, orElse: () => meter.months.last);
    final before = meter.months
        .where((m) => m.isWhole && m.month == DateTime(last.month.year - 1, last.month.month))
        .firstOrNull;
    return [
      Text('Gasto por mês'.tr, style: theme.textTheme.titleMedium),
      for (final m in shown) _month(meter.kind, m, most),
      if (last.isWhole && before != null)
        Padding(
          padding: const EdgeInsets.only(top: KubicoSpace.s4),
          child: Text(
            'Há um ano, em ${monthName(before.month.month)}: ${formatConsumption(before.amount, meter.kind)}'.tr,
            style: theme.textTheme.bodyMedium,
          ),
        ),
      if (shown.any((m) => m.costCents != null))
        Padding(
          padding: const EdgeInsets.only(top: KubicoSpace.s4),
          child: Text(
            'O valor é uma estimativa: não conta taxas nem partes fixas da fatura.'.tr,
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
      if (meter.months.length > 6)
        TextButton(
          onPressed: () => setState(() => all ? _allMonths.remove(meter.id) : _allMonths.add(meter.id)),
          child: Text(all ? 'Ver menos'.tr : 'Ver mais meses'.tr),
        ),
    ];
  }

  Widget _month(MeterKind kind, MeterMonth m, double most) {
    final theme = Theme.of(context);
    final large = hasLargeText(context);
    final value = Text(
      [
        formatConsumption(m.amount, kind),
        if (m.costCents != null) PaymentAmounts.text(m.costCents, estimate: true),
      ].join(' · '),
      style: theme.textTheme.bodyMedium?.copyWith(fontFeatures: tabularFigures),
    );
    return Padding(
      padding: const EdgeInsets.only(top: KubicoSpace.s8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  [
                    '${capitalize(monthName(m.month.month))} ${m.month.year}',
                    if (!m.isWhole) '${m.days} dias'.tr,
                  ].join(' · '),
                  style: theme.textTheme.bodyMedium,
                ),
              ),
              if (!large) value,
            ],
          ),
          if (large) value,
          const SizedBox(height: KubicoSpace.s4),
          // Um mês a meio leva a barra mais clara: ainda não se compara com os outros.
          ExcludeSemantics(
            child: LinearProgressIndicator(
              value: most <= 0 ? 0 : m.amount / most,
              minHeight: 8,
              color: m.isWhole ? theme.colorScheme.primary : theme.colorScheme.primary.withValues(alpha: 0.5),
              backgroundColor: theme.colorScheme.surfaceContainerHighest,
            ),
          ),
        ],
      ),
    );
  }

  Widget _section(String title, List<Widget> children) => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    shape: const Border(),
    expandedAlignment: Alignment.centerLeft,
    expandedCrossAxisAlignment: CrossAxisAlignment.start,
    title: Text(title, style: Theme.of(context).textTheme.titleMedium),
    children: children,
  );

  Widget _reading(HouseholdDetails details, Meter meter, MeterReading r) {
    final who = details.member(r.createdByUserId)?.displayName;
    final mine = r.createdByUserId != null && r.createdByUserId == context.read<SessionController>().user?.id;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(r.values.join(' · ')),
      subtitle: Text([formatShortDate(r.date), ?who, if (r.isNewMeter) 'contador novo'.tr].join(' · ')),
      trailing: _access.canManage || (_access.canParticipate && mine)
          ? IconButton(
              tooltip: 'Apagar a leitura de ${formatShortDate(r.date)}'.tr,
              icon: const Icon(Icons.delete_outline_rounded),
              onPressed: () => _deleteReading(meter, r),
            )
          : null,
    );
  }
}

class _Fact extends StatelessWidget {
  const _Fact(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: KubicoSpace.s8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          // Para copiar a referência ao comunicar.
          SelectableText(value, style: theme.textTheme.bodyLarge),
        ],
      ),
    );
  }
}

/// Os nomes dos números, pela ordem em que se escrevem.
List<String> _registerNames(int registers) => switch (registers) {
  1 => ['Leitura'.tr],
  2 => ['Vazio'.tr, 'Fora de vazio'.tr],
  _ => ['Vazio'.tr, 'Ponta'.tr, 'Cheias'.tr],
};

/// Escrever os números de um dia. Fecha com true depois de gravar; o que o servidor recusar mostra-se aqui, com os
/// números ainda à vista para os corrigir.
class _ReadingSheet extends StatefulWidget {
  const _ReadingSheet({required this.meter, required this.today, required this.onSave});

  final Meter meter;
  final DateTime today;
  final Future<void> Function(MeterReading reading) onSave;

  @override
  State<_ReadingSheet> createState() => _ReadingSheetState();
}

class _ReadingSheetState extends State<_ReadingSheet> {
  final _id = newItemId();
  late final _fields = [for (var i = 0; i < widget.meter.registers; i++) TextEditingController()];
  late DateTime _date = widget.today;
  bool _newMeter = false;

  /// Só se pergunta se o contador foi trocado quando os números descem.
  bool _askNewMeter = false;
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    for (final f in _fields) {
      f.dispose();
    }
    super.dispose();
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(widget.today.year - 10),
      lastDate: widget.today,
    );
    if (picked != null) setState(() => _date = picked);
  }

  Future<void> _save() async {
    final values = [for (final f in _fields) int.tryParse(f.text.trim())];
    if (values.any((v) => v == null)) {
      setState(() => _error = 'Escreve os números do contador, só a parte inteira.'.tr);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onSave(MeterReading(id: _id, date: _date, values: [...values.nonNulls], isNewMeter: _newMeter));
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = errorText(e);
        if (e is ApiException && e.code == 'reading-lower') _askNewMeter = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final last = widget.meter.readings.firstOrNull;
    final numbers = last?.values.join(' · ');
    final names = _registerNames(widget.meter.registers);
    return _SheetBody(
      title: 'Leitura de «${widget.meter.name}»'.tr,
      error: _error,
      onSave: _saving ? null : _save,
      children: [
        Text(
          last == null
              ? 'Escreve só a parte inteira: os números a vermelho ou depois da vírgula não contam.'.tr
              : 'A última, de ${formatShortDate(last.date)}: $numbers'.tr,
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        for (final (i, field) in _fields.indexed) ...[
          const SizedBox(height: KubicoSpace.s12),
          TextField(
            key: ValueKey('reading-$i'),
            controller: field,
            autofocus: i == 0,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(9)],
            decoration: InputDecoration(labelText: names[i], suffixText: widget.meter.kind.unit),
          ),
        ],
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.event_rounded),
          title: Text(
            DateUtils.isSameDay(_date, widget.today) ? 'Lida hoje'.tr : 'Lida a ${formatShortDate(_date)}'.tr,
          ),
          trailing: const Icon(Icons.edit_rounded),
          onTap: _pickDate,
        ),
        if (_askNewMeter)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('O contador foi trocado por um novo'.tr),
            value: _newMeter,
            onChanged: (v) => setState(() => _newMeter = v),
          ),
      ],
    );
  }
}

/// Os dados de um contador. Fecha com true depois de gravar e com false para o tirar.
class _MeterSheet extends StatefulWidget {
  const _MeterSheet({required this.meter, required this.today, required this.onSave});

  final Meter? meter;
  final DateTime today;
  final Future<void> Function(Meter draft) onSave;

  @override
  State<_MeterSheet> createState() => _MeterSheetState();
}

class _MeterSheetState extends State<_MeterSheet> {
  late final _id = widget.meter?.id ?? newItemId();
  late MeterKind _kind = widget.meter?.kind ?? MeterKind.electricity;
  late int _registers = widget.meter?.registers ?? 1;
  late DateTime? _nextDue = widget.meter?.nextDue;
  late int _every = widget.meter?.everyMonths ?? 1;
  late final _name = TextEditingController(text: widget.meter?.name ?? '');
  late final _price = TextEditingController(
    text: widget.meter?.unitPrice == null ? '' : formatUnitPrice(widget.meter!.unitPrice!),
  );
  late final _reference = TextEditingController(text: widget.meter?.reference ?? '');
  late final _phone = TextEditingController(text: widget.meter?.phone ?? '');
  late final _notes = TextEditingController(text: widget.meter?.notes ?? '');
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    for (final c in [_name, _price, _reference, _phone, _notes]) {
      c.dispose();
    }
    super.dispose();
  }

  static String? _textOf(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();

  Future<void> _pickDue() async {
    final now = widget.today;
    final first = DateTime(now.year, now.month - 1, now.day + 3);
    final due = _nextDue;
    final picked = await showDatePicker(
      context: context,
      initialDate: due != null && !due.isBefore(first) ? due : now,
      firstDate: first,
      lastDate: DateTime(now.year + 1, now.month, now.day),
    );
    if (picked != null) setState(() => _nextDue = picked);
  }

  Future<void> _save() async {
    final price = _textOf(_price);
    if (price != null && parseUnitPrice(price) == null) {
      setState(() => _error = 'Escreve o preço como na fatura, por exemplo 0,1585.'.tr);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onSave(
        Meter(
          id: _id,
          // Sem nome, fica o do tipo: quase todas as casas só têm um de cada.
          name: _textOf(_name) ?? _kind.label,
          kind: _kind,
          registers: _kind == MeterKind.electricity ? _registers : 1,
          unitPrice: price == null ? null : parseUnitPrice(price),
          reference: _textOf(_reference),
          phone: _textOf(_phone),
          notes: _textOf(_notes),
          nextDue: _nextDue,
          everyMonths: _every,
        ),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = errorText(e);
      });
    }
  }

  Future<void> _delete() async {
    final sure = await confirmAction(
      context,
      'Tirar «${widget.meter!.name}»?'.tr,
      'As leituras também se apagam. Isto não se pode desfazer.'.tr,
      'Tirar'.tr,
    );
    if (sure && mounted) Navigator.pop(context, false);
  }

  Widget _choices<T>(List<(T, String, IconData?)> options, T selected, ValueChanged<T> onSelected) => Wrap(
    spacing: KubicoSpace.s8,
    runSpacing: KubicoSpace.s8,
    children: [
      for (final (value, label, icon) in options)
        ChoiceChip(
          avatar: icon == null ? null : Icon(icon),
          label: Text(label),
          selected: value == selected,
          showCheckmark: false,
          onSelected: (_) => setState(() => onSelected(value)),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final due = _nextDue;
    return _SheetBody(
      title: widget.meter == null ? 'Juntar contador'.tr : 'Mudar «${widget.meter!.name}»'.tr,
      error: _error,
      onSave: _saving ? null : _save,
      onDelete: widget.meter == null ? null : _delete,
      children: [
        _choices([for (final k in MeterKind.values) (k, k.label, meterIcon(k))], _kind, (k) => _kind = k),
        const SizedBox(height: KubicoSpace.s12),
        TextField(
          controller: _name,
          maxLength: 60,
          buildCounter: quietCounter,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(labelText: 'Nome (opcional)'.tr, hintText: _kind.label),
        ),
        if (_kind == MeterKind.electricity) ...[
          const SizedBox(height: KubicoSpace.s12),
          Text('Tarifa'.tr, style: theme.textTheme.titleSmall),
          const SizedBox(height: KubicoSpace.s8),
          _choices(
            [(1, 'Simples'.tr, null), (2, 'Bi-horária'.tr, null), (3, 'Tri-horária'.tr, null)],
            _registers,
            (r) => _registers = r,
          ),
        ],
        const SizedBox(height: KubicoSpace.s8),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.notifications_rounded),
          title: Text(due == null ? 'Lembrar a data da leitura'.tr : 'Próxima leitura a ${formatShortDate(due)}'.tr),
          subtitle: due == null ? Text('A data vem na fatura.'.tr) : null,
          trailing: due == null
              ? null
              : IconButton(
                  tooltip: 'Tirar a data'.tr,
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => setState(() => _nextDue = null),
                ),
          onTap: _pickDue,
        ),
        if (due != null)
          _choices(
            [
              (1, 'Todos os meses'.tr, null),
              for (final n in {2, 3, 6, if (_every > 1) _every}) (n, 'De $n em $n meses'.tr, null),
            ],
            _every,
            (n) => _every = n,
          ),
        const SizedBox(height: KubicoSpace.s12),
        TextField(
          controller: _price,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            labelText: 'Preço por ${_kind.unit} (opcional)'.tr,
            helperText: 'Para estimar quanto custa cada mês.'.tr,
            helperMaxLines: 3,
            suffixText: '€',
          ),
        ),
        const SizedBox(height: KubicoSpace.s12),
        TextField(
          controller: _reference,
          maxLength: 60,
          buildCounter: quietCounter,
          decoration: InputDecoration(labelText: 'Referência (CPE, CUI ou cliente)'.tr),
        ),
        const SizedBox(height: KubicoSpace.s12),
        TextField(
          controller: _phone,
          maxLength: 40,
          buildCounter: quietCounter,
          keyboardType: TextInputType.phone,
          decoration: InputDecoration(labelText: 'Telefone para comunicar'.tr),
        ),
        const SizedBox(height: KubicoSpace.s12),
        TextField(
          controller: _notes,
          maxLength: 500,
          buildCounter: quietCounter,
          minLines: 1,
          maxLines: 4,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(labelText: 'Notas'.tr),
        ),
      ],
    );
  }
}

class _SheetBody extends StatelessWidget {
  const _SheetBody({required this.title, required this.children, required this.onSave, this.error, this.onDelete});

  final String title;
  final List<Widget> children;

  /// Null enquanto grava.
  final VoidCallback? onSave;
  final String? error;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: theme.textTheme.titleLarge),
            const SizedBox(height: KubicoSpace.s12),
            ...children,
            if (error case final text?)
              Padding(
                padding: const EdgeInsets.only(top: KubicoSpace.s8),
                child: Semantics(
                  liveRegion: true,
                  child: Text(text, style: TextStyle(color: theme.colorScheme.error)),
                ),
              ),
            const SizedBox(height: KubicoSpace.s12),
            FilledButton(onPressed: onSave, child: Text('Guardar'.tr)),
            if (onDelete != null)
              TextButton(
                onPressed: onDelete,
                style: TextButton.styleFrom(foregroundColor: theme.colorScheme.error),
                child: Text('Tirar o contador'.tr),
              ),
          ],
        ),
      ),
    );
  }
}
