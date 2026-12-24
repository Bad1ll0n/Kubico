import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../l10n/strings.dart';
import '../session/session_controller.dart';
import '../shopping/shopping_repository.dart';
import 'assistant_screen.dart' deferred as assistant;
import 'calendar_event_editor.dart';
import 'chore_editor.dart';
import 'deferred.dart';
import 'expenses_view.dart';
import 'payments_view.dart';
import 'polls_screen.dart' deferred as polls;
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
  final chosen = options.length == 1
      ? options.single
      : await showModalBottomSheet<QuickAdd>(
          context: context,
          showDragHandle: true,
          isScrollControlled: true,
          builder: (context) => SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final option in options)
                  () {
                    final (icon, area, label) = switch (option) {
                      QuickAdd.event => (Icons.event_rounded, KubicoArea.calendar, 'Evento'.tr),
                      QuickAdd.chore => (Icons.check_circle_rounded, KubicoArea.chores, 'Tarefa'.tr),
                      QuickAdd.item => (Icons.shopping_cart_rounded, KubicoArea.shopping, 'Artigo para comprar'.tr),
                      QuickAdd.expense => (Icons.receipt_long_rounded, KubicoArea.money, 'Despesa'.tr),
                      QuickAdd.payment => (Icons.event_repeat_rounded, KubicoArea.money, 'Pagamento que se repete'.tr),
                      QuickAdd.poll => (Icons.how_to_vote_rounded, KubicoArea.today, 'Votação'.tr),
                      QuickAdd.assistant => (Icons.auto_awesome_rounded, KubicoArea.today, 'Escrever ou fotografar'.tr),
                    };
                    return ListTile(
                      leading: Icon(icon, color: context.kubico.area(area).color),
                      title: Text(label),
                      subtitle: option == QuickAdd.assistant
                          ? Text('O assistente propõe o que fazer e tu escolhes.'.tr)
                          : null,
                      onTap: () => Navigator.pop(context, option),
                    );
                  }(),
              ],
            ),
          ),
        );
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
        final result = await showCalendarEventEditor(
          context,
          householdId: household.id,
          members: details.members,
          day: details.todayAt(clock.now()),
          participants: [?me],
          me: me,
          canManage: household.accessTo(HouseholdModule.calendar).canManage,
        );
        if (result is! CalendarEventSaved) return;
        final saved = await api.createEvent(household.id, result.draft);
        done('«${saved.title}» ficou no calendário.'.tr);
      case QuickAdd.chore:
        final result = await showChoreEditor(context, members: details.members);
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
        final item = await showDialog<(ShoppingList, String)>(
          context: context,
          builder: (_) => _ItemDialog(lists: lists),
        );
        if (item == null) return;
        shopping.addItem(household.id, item.$1.id, name: item.$2);
        done('«${item.$2}» ficou na lista «${item.$1.name}».'.tr);
      case QuickAdd.expense:
        if (await showExpenseEditor(context, householdId: household.id, details: details)) {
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

/// Um artigo: o nome e, com mais de uma lista, em qual fica.
class _ItemDialog extends StatefulWidget {
  const _ItemDialog({required this.lists});

  final List<ShoppingList> lists;

  @override
  State<_ItemDialog> createState() => _ItemDialogState();
}

class _ItemDialogState extends State<_ItemDialog> {
  final _name = TextEditingController();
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
