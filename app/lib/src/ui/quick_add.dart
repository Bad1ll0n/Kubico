import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../l10n/strings.dart';
import '../session/session_controller.dart';
import '../shopping/item_text.dart';
import '../shopping/shopping_repository.dart';
import 'assistant_screen.dart' deferred as assistant;
import 'calendar_event_editor.dart';
import 'calendar_view.dart' show describeRecurrence;
import 'chore_editor.dart';
import 'dates_pt.dart';
import 'deferred.dart';
import 'design/components.dart';
import 'expenses_view.dart';
import 'payments_view.dart';
import 'polls_screen.dart' deferred as polls;
import 'quick_text.dart';
import 'theme.dart';

/// O que se pode juntar a partir do Hoje, pelas permissões de cada um.
enum QuickAdd { event, chore, item, expense, payment, poll, assistant }

List<QuickAdd> quickAddsFor(HouseholdSummary household) => [
  if (household.accessTo(HouseholdModule.calendar).canParticipate) QuickAdd.event,
  if (household.accessTo(HouseholdModule.chores).canManage) QuickAdd.chore,
  if (household.accessTo(HouseholdModule.shopping).canParticipate) QuickAdd.item,
  if (household.accessTo(HouseholdModule.expenses).canParticipate) QuickAdd.expense,
  // Os pagamentos nunca são das crianças, mesmo que a casa lhes abra as Despesas.
  if (household.role != HouseholdRole.child && household.accessTo(HouseholdModule.expenses).canParticipate)
    QuickAdd.payment,
  // As votações são de toda a gente da casa.
  QuickAdd.poll,
  // Nada sobre as crianças vai para o modelo, e elas não o usam.
  if (household.role != HouseholdRole.child) QuickAdd.assistant,
];

/// O botão "Juntar" do Hoje: um evento, uma tarefa, um artigo, uma despesa, um pagamento, ou escrever e fotografar (o assistente).
/// Com uma só hipótese, abre-a logo. [onDone] corre depois de algo ficar guardado.
Future<void> showQuickAdd(
  BuildContext context, {
  required HouseholdSummary household,
  required HouseholdDetails details,
  required VoidCallback onDone,
}) async {
  final options = quickAddsFor(household);
  final (chosen, written) = options.length == 1
      ? (options.single, null)
      : await showModalBottomSheet<(QuickAdd, QuickText?)>(
              context: context,
              showDragHandle: true,
              isScrollControlled: true,
              builder: (_) => _QuickAddSheet(options: options, details: details),
            ) ??
            (null, null);
  if (chosen == null || !context.mounted) return;

  final api = context.read<ApiClient>();
  final me = context.read<SessionController>().user?.id;
  void done(String message) {
    onDone();
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  try {
    switch (chosen) {
      case QuickAdd.event:
        final canManageCalendar = household.accessTo(HouseholdModule.calendar).canManage;
        final result = await showCalendarEventEditor(
          context,
          householdId: household.id,
          members: details.members,
          day: details.todayAt(clock.now()),
          // As crianças só marcam as suas coisas.
          participants: written != null && written.people.isNotEmpty && canManageCalendar ? written.people : [?me],
          draft: written == null ? null : _eventDraft(written),
          me: me,
          canManage: canManageCalendar,
        );
        if (result is! CalendarEventSaved) return;
        final saved = await api.createEvent(household.id, result.draft);
        done('«${saved.title}» ficou no calendário.'.tr);
      case QuickAdd.chore:
        final result = await showChoreEditor(
          context,
          members: details.members,
          draft: written == null ? null : _choreDraft(written),
        );
        if (result is! ChoreSaved) return;
        final saved = await api.createChore(household.id, result.draft);
        done('«${saved.title}» ficou nas tarefas.'.tr);
      case QuickAdd.item:
        final shopping = context.read<ShoppingRepository>();
        final lists = await shopping.lists(household.id);
        if (!context.mounted) return;
        if (lists.isEmpty) {
          done('Ainda não há listas: cria a primeira nas Compras.'.tr);
          return;
        }
        // Já se escreveu e só há uma lista: não falta perguntar nada.
        final item = written != null && lists.length == 1
            ? (lists.single, written.itemsText)
            : await showDialog<(ShoppingList, String)>(
                context: context,
                builder: (_) => _ItemDialog(lists: lists, text: written?.itemsText ?? ''),
              );
        if (item == null) return;
        final (list, text) = item;
        final items = parseTypedItems(text);
        for (final (name, quantity) in items) {
          shopping.addItem(household.id, list.id, name: name, quantity: quantity);
        }
        done(
          items.length == 1
              ? '«${items.single.$1}» ficou na lista «${list.name}».'.tr
              : '${items.length} artigos ficaram na lista «${list.name}».'.tr,
        );
      case QuickAdd.expense:
        if (await showExpenseEditor(
          context,
          householdId: household.id,
          details: details,
          initial: written == null ? null : _expenseDraft(written, details, me),
        )) {
          done('Despesa guardada.'.tr);
        }
      case QuickAdd.payment:
        if (await openPaymentEditor(context, household: household, details: details)) {
          done('Pagamento guardado.'.tr);
        }
      case QuickAdd.poll:
        final asked = await pushDeferred<bool>(
          context,
          polls.loadLibrary,
          () => polls.NewPollScreen(household: household),
          fullscreenDialog: true,
        );
        if (asked == true) done('A família já pode votar.'.tr);
      case QuickAdd.assistant:
        await pushDeferred<void>(context, assistant.loadLibrary, () => assistant.AssistantScreen(household: household));
        onDone();
    }
  } catch (e) {
    if (context.mounted) showError(context, e);
  }
}

CalendarEventDraft _eventDraft(QuickText text) {
  final now = clock.now();
  final day = text.date ?? DateTime(now.year, now.month, now.day);
  DateTime at(int minutes) => DateTime(day.year, day.month, day.day, 0, minutes);
  final start = text.start;
  // Sem dia nem horas, começa à próxima hora certa, como num evento novo.
  final allDay = start == null && text.date != null;
  final from = start == null ? (allDay ? day : at((now.hour + 1) * 60)) : at(start);
  return CalendarEventDraft(
    title: text.title,
    isAllDay: allDay,
    start: from,
    end: allDay
        ? day
        : text.end == null
        ? from.add(const Duration(hours: 1))
        : at(text.end!),
    recurrence: text.recurrence?.toRule(),
  );
}

ChoreDraft _choreDraft(QuickText text) => ChoreDraft(
  title: text.title,
  dueDate: text.date,
  recurrence: switch (text.recurrence?.frequency) {
    RecurrenceFrequency.daily => ChoreRecurrence.daily,
    RecurrenceFrequency.weekly => ChoreRecurrence.weekly,
    RecurrenceFrequency.monthly => ChoreRecurrence.monthly,
    // As tarefas não se repetem ao ano: fica a data.
    RecurrenceFrequency.yearly || null => ChoreRecurrence.none,
  },
  assigneeUserId: text.people.firstOrNull,
  remindAt: switch (text.start) {
    final minutes? => (hour: minutes ~/ 60, minute: minutes % 60),
    null => null,
  },
);

ExpenseDraft? _expenseDraft(QuickText text, HouseholdDetails details, String? me) {
  final cents = text.amountCents;
  if (cents == null || cents <= 0 || me == null) return null;
  final adults = [
    for (final m in details.members)
      if (!m.isChildProfile) m.userId,
  ];
  final said = text.people.where(adults.contains).toList();
  return ExpenseDraft(
    description: text.title,
    amountCents: cents,
    paidByUserId: said.length == 1 ? said.single : me,
    date: details.todayAt(clock.now()),
    splitWith: [
      for (final m in details.members)
        if (m.splitsExpenses(me)) m.userId,
    ],
  );
}

/// O que faz sentido para o que se escreveu, com o mais provável primeiro.
List<QuickAdd> quickAddsForText(QuickText text, List<QuickAdd> options) {
  final likely = [
    if (text.amountCents != null) QuickAdd.expense,
    if (text.saysBuy) QuickAdd.item,
    if (text.start != null && !text.startsWithVerb) QuickAdd.event,
    if (text.recurrence != null || text.startsWithVerb) QuickAdd.chore,
    if (text.hasWhen) ...[QuickAdd.event, QuickAdd.chore] else ...[QuickAdd.item, QuickAdd.chore, QuickAdd.event],
  ];
  return [...likely.toSet().where(options.contains)];
}

/// As hipóteses do "Juntar", com uma caixa para escrever de uma vez: enquanto se escreve, cada hipótese mostra o que
/// vai abrir já preenchido.
class _QuickAddSheet extends StatefulWidget {
  const _QuickAddSheet({required this.options, required this.details});

  final List<QuickAdd> options;
  final HouseholdDetails details;

  @override
  State<_QuickAddSheet> createState() => _QuickAddSheetState();
}

class _QuickAddSheetState extends State<_QuickAddSheet> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  static (IconData, KubicoArea, String) _look(QuickAdd option) => switch (option) {
    QuickAdd.event => (Icons.event_rounded, KubicoArea.calendar, 'Evento'.tr),
    QuickAdd.chore => (Icons.check_circle_rounded, KubicoArea.chores, 'Tarefa'.tr),
    QuickAdd.item => (Icons.shopping_cart_rounded, KubicoArea.shopping, 'Artigo para comprar'.tr),
    QuickAdd.expense => (Icons.receipt_long_rounded, KubicoArea.money, 'Despesa'.tr),
    QuickAdd.payment => (Icons.event_repeat_rounded, KubicoArea.money, 'Pagamento que se repete'.tr),
    QuickAdd.poll => (Icons.how_to_vote_rounded, KubicoArea.today, 'Votação'.tr),
    QuickAdd.assistant => (Icons.auto_awesome_rounded, KubicoArea.today, 'Escrever ou fotografar'.tr),
  };

  String _preview(QuickAdd option, QuickText text) {
    final when = [
      if (text.date case final date?) formatLongDate(date),
      if (text.start case final start?)
        text.end == null || option == QuickAdd.chore ? _clock(start) : '${_clock(start)}–${_clock(text.end!)}',
      if (text.recurrence case final r?) describeRecurrence(r),
    ];
    final names = [for (final id in text.people) ?widget.details.member(id)?.displayName];
    return switch (option) {
      QuickAdd.item => [
        for (final (name, quantity) in parseTypedItems(text.itemsText)) quantity == null ? name : '$quantity $name',
      ].join(' · '),
      QuickAdd.expense => [text.title, formatEuros(text.amountCents ?? 0)].join(' · '),
      QuickAdd.chore => [text.title, ...when, ...names.take(1)].join(' · '),
      _ => [text.title, ...when, ...names].join(' · '),
    };
  }

  static String _clock(int minutes) => formatTime(DateTime(2000, 1, 1, 0, minutes));

  @override
  Widget build(BuildContext context) {
    final now = clock.now();
    final written = _text.text.trim();
    final text = written.length < 2
        ? null
        : QuickText.parse(written, now: now, today: widget.details.todayAt(now), members: widget.details.members);
    final options = text == null ? widget.options : quickAddsForText(text, widget.options);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: TextField(
                controller: _text,
                maxLength: 200,
                buildCounter: quietCounter,
                textCapitalization: TextCapitalization.sentences,
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(
                  labelText: 'Escreve de uma vez'.tr,
                  helperText: 'Por exemplo: dentista Rita terça 15h'.tr,
                  helperMaxLines: 2,
                ),
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) {
                  if (text != null && options.isNotEmpty) Navigator.pop(context, (options.first, text));
                },
              ),
            ),
            for (final option in options)
              () {
                final (icon, area, label) = _look(option);
                return ListTile(
                  leading: Icon(icon, color: context.kubico.area(area).color),
                  title: Text(label),
                  subtitle: text != null
                      ? Text(_preview(option, text))
                      : option == QuickAdd.assistant
                      ? Text('O assistente propõe o que fazer e tu escolhes.'.tr)
                      : null,
                  onTap: () => Navigator.pop(context, (option, text)),
                );
              }(),
          ],
        ),
      ),
    );
  }
}

/// Um artigo (ou vários, separados por vírgulas) e, com mais de uma lista, em qual fica.
class _ItemDialog extends StatefulWidget {
  const _ItemDialog({required this.lists, this.text = ''});

  final String text;

  final List<ShoppingList> lists;

  @override
  State<_ItemDialog> createState() => _ItemDialogState();
}

class _ItemDialogState extends State<_ItemDialog> {
  late final _name = TextEditingController(text: widget.text);
  late ShoppingList _list = widget.lists.first;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() {
    final name = _name.text.trim();
    if (name.isNotEmpty) Navigator.pop(context, (_list, name));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('Artigo para comprar'.tr),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _name,
            autofocus: true,
            maxLength: 200,
            decoration: InputDecoration(labelText: 'O que falta?'.tr, counterText: ''),
            textCapitalization: TextCapitalization.sentences,
            onSubmitted: (_) => _save(),
          ),
          if (widget.lists.length > 1) ...[
            const SizedBox(height: 12),
            DropdownButtonFormField<ShoppingList>(
              initialValue: _list,
              isExpanded: true,
              decoration: InputDecoration(labelText: 'Lista'.tr),
              items: [for (final l in widget.lists) DropdownMenuItem(value: l, child: Text(l.name))],
              onChanged: (l) => setState(() => _list = l ?? _list),
            ),
          ],
        ],
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: Text('Cancelar'.tr)),
      FilledButton(onPressed: _save, child: Text('Juntar'.tr)),
    ],
  );
}
