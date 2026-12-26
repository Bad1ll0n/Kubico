import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show CustomSemanticsAction;
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../l10n/strings.dart';
import '../realtime/household_realtime.dart';
import '../shopping/shopping_repository.dart';
import 'deferred.dart';
import 'design/components.dart';
import 'design/house.dart';
import 'list_templates_screen.dart' deferred as templates;
import 'room_status.dart';
import 'theme.dart';

class ShoppingListsView extends StatefulWidget {
  const ShoppingListsView({
    super.key,
    required this.household,
    required this.onOpen,
    required this.onDeleted,
    this.selectedListId,
  });

  final HouseholdSummary household;
  final String? selectedListId;
  final ValueChanged<ShoppingList> onOpen;
  final ValueChanged<String> onDeleted;

  @override
  State<ShoppingListsView> createState() => _ShoppingListsViewState();
}

class _ShoppingListsViewState extends State<ShoppingListsView> {
  List<ShoppingList>? _lists;
  Object? _error;
  final _subscriptions = <StreamSubscription<Object?>>[];

  ApiClient get _api => context.read<ApiClient>();

  @override
  void initState() {
    super.initState();
    final realtime = context.read<HouseholdRealtime>();
    _subscriptions
      ..add(realtime.events.listen(_onEvent))
      ..add(realtime.reconnected.listen((_) => _load()));
    _load();
  }

  @override
  void dispose() {
    for (final s in _subscriptions) {
      s.cancel();
    }
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final lists = await context.read<ShoppingRepository>().lists(widget.household.id);
      if (mounted) {
        setState(() {
          _lists = lists;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  void _onEvent(HouseholdEvent event) {
    switch (event) {
      case ShoppingListUpserted(:final list) when list.householdId == widget.household.id:
        setState(() {
          _lists = [..._lists ?? <ShoppingList>[]].where((l) => l.id != list.id).toList()
            ..add(list)
            ..sort(ShoppingList.compare);
        });
      case ShoppingListsReordered(:final listIds):
        setState(() => _lists = _ordered(_lists, listIds));
      case ShoppingListDeleted(:final listId):
        setState(() => _lists = _lists?.where((l) => l.id != listId).toList());
        widget.onDeleted(listId);
      // As contagens chegam no ShoppingListUpserted que o servidor envia a seguir a cada alteração aos artigos: não
      // é preciso voltar a pedir as listas (antes era um GET /lists por artigo, em cada aparelho).
      default:
        break;
    }
  }

  /// As listas com as posições de [ids] (as outras ficam com a sua).
  static List<ShoppingList>? _ordered(List<ShoppingList>? lists, List<String> ids) => lists == null
      ? null
      : ([for (final l in lists) ids.contains(l.id) ? l.withPosition(ids.indexOf(l.id)) : l]
          ..sort(ShoppingList.compare));

  /// Arrastar uma lista (quem gere as Compras): aparece logo e vai para o servidor; se falhar, volta a ler.
  Future<void> _reorder(int oldIndex, int newIndex) async {
    final lists = [...?_lists];
    final moved = lists.removeAt(oldIndex);
    lists.insert(newIndex, moved);
    final ids = [for (final l in lists) l.id];
    setState(() => _lists = _ordered(lists, ids));
    try {
      await _api.reorderLists(widget.household.id, ids);
    } catch (e) {
      if (mounted) showError(context, e);
      await _load();
    }
  }

  Future<void> _createList() async {
    var useTemplate = false;
    final name = await askListName(context, onTemplate: () => useTemplate = true);
    if (!mounted) return;
    if (useTemplate) return _createFromTemplate();
    if (name == null || name.isEmpty) return;
    try {
      final list = await _api.createList(widget.household.id, name);
      _onEvent(ShoppingListUpserted(list));
      widget.onOpen(list);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  /// De um modelo: a lista já vem criada do ecrã deles.
  Future<void> _createFromTemplate() async {
    final list = await pushDeferred<ShoppingList>(
      context,
      templates.loadLibrary,
      () => templates.ListTemplatesScreen(householdId: widget.household.id),
    );
    if (list == null || !mounted) return;
    _onEvent(ShoppingListUpserted(list));
    widget.onOpen(list);
  }

  Future<void> _deleteList(ShoppingList list) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Apagar «${list.name}»?'.tr),
        content: Text('Os artigos desta lista também são apagados para toda a casa.'.tr),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text('Cancelar'.tr)),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text('Apagar'.tr)),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _api.deleteList(widget.household.id, list.id);
      _onEvent(ShoppingListDeleted(list.id));
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canManage = widget.household.accessTo(HouseholdModule.shopping).canManage;
    final lists = _lists;
    if (lists != null) {
      RoomStatus.report(context, widget.household.id, HouseRoomKind.shopping, RoomStatus.shopping(lists));
    }

    Widget body;
    if (lists == null && _error != null) {
      body = StateView.error(message: errorText(_error!), offline: isOffline(_error!), onRetry: _load);
    } else if (lists == null) {
      body = const Center(child: CircularProgressIndicator());
    } else if (lists.isEmpty) {
      body = StateView(
        icon: Icons.checklist_rtl_rounded,
        illustration: KubicoIllustration.basket,
        color: context.kubico.area(KubicoArea.shopping).color,
        title: 'Ainda não há listas'.tr,
        message: canManage
            ? 'Cria a primeira lista de compras: o que lá puseres aparece logo a toda a casa.'.tr
            : 'Quando alguém criar uma lista, aparece aqui.'.tr,
      );
    } else {
      body = RefreshIndicator(
        onRefresh: _load,
        // Quem gere as Compras arrasta as listas (carregar sem largar); o leitor de ecrã tem "mover para cima/baixo".
        child: ReorderableListView.builder(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
          itemCount: lists.length,
          buildDefaultDragHandles: false,
          onReorderItem: _reorder,
          itemBuilder: (context, index) {
            final list = lists[index];
            final card = Card(
              key: ValueKey(list.id),
              child: ListTile(
                selected: list.id == widget.selectedListId,
                // O cesto acende enquanto há o que comprar.
                leading: AreaSymbol(KubicoArea.shopping, selected: list.pendingCount > 0, size: 30),
                title: Text(list.name),
                subtitle: Text(
                  list.itemCount == 0
                      ? 'Ainda sem artigos'.tr
                      : list.pendingCount == 0
                      ? 'Tudo comprado'.tr
                      : '${list.pendingCount} por comprar'.tr,
                ),
                trailing: canManage
                    ? IconButton(
                        tooltip: 'Apagar lista'.tr,
                        icon: const Icon(Icons.delete_outline_rounded),
                        onPressed: () => _deleteList(list),
                      )
                    : null,
                onTap: () => widget.onOpen(list),
              ),
            );
            if (!canManage) return card;
            return ReorderableDelayedDragStartListener(
              key: ValueKey(list.id),
              index: index,
              child: Semantics(
                customSemanticsActions: {
                  if (index > 0) CustomSemanticsAction(label: 'Mover para cima'.tr): () => _reorder(index, index - 1),
                  if (index < lists.length - 1)
                    CustomSemanticsAction(label: 'Mover para baixo'.tr): () => _reorder(index, index + 1),
                },
                child: card,
              ),
            );
          },
        ),
      );
    }

    return Scaffold(
      body: body,
      floatingActionButton: canManage
          ? FloatingActionButton.extended(
              onPressed: _createList,
              icon: const Icon(Icons.add_rounded),
              label: Text('Nova lista'.tr),
            )
          : null,
    );
  }
}

/// Pergunta o nome de uma lista. Com [onTemplate], oferece também partir de um modelo.
Future<String?> askListName(
  BuildContext context, {
  String? title,
  String? action,
  String initial = '',
  VoidCallback? onTemplate,
}) => showDialog<String>(
  context: context,
  builder: (_) => _ListNameDialog(
    title: title ?? 'Nova lista'.tr,
    action: action ?? 'Criar'.tr,
    initial: initial,
    onTemplate: onTemplate,
  ),
);

/// O campo pertence à janela: só se liberta depois de ela acabar de fechar.
class _ListNameDialog extends StatefulWidget {
  const _ListNameDialog({required this.title, required this.action, required this.initial, this.onTemplate});

  final String title;
  final String action;
  final String initial;
  final VoidCallback? onTemplate;

  @override
  State<_ListNameDialog> createState() => _ListNameDialogState();
}

class _ListNameDialogState extends State<_ListNameDialog> {
  late final _name = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _submit() => Navigator.pop(context, _name.text.trim());

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(widget.title),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _name,
          autofocus: true,
          maxLength: 100,
          decoration: InputDecoration(hintText: 'Ex.: Supermercado'.tr, counterText: ''),
          textCapitalization: TextCapitalization.sentences,
          onSubmitted: (_) => _submit(),
        ),
        if (widget.onTemplate case final onTemplate?) ...[
          const SizedBox(height: 12),
          TextButton.icon(
            icon: const Icon(Icons.auto_awesome_rounded),
            label: Text('Usar um modelo'.tr),
            onPressed: () {
              onTemplate();
              Navigator.pop(context);
            },
          ),
        ],
      ],
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: Text('Cancelar'.tr)),
      FilledButton(onPressed: _submit, child: Text(widget.action)),
    ],
  );
}
