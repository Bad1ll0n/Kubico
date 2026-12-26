import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../l10n/strings.dart';
import '../realtime/household_realtime.dart';
import '../realtime/live_loader.dart';
import '../shopping/item_text.dart';
import '../shopping/shopping_repository.dart' show newItemId;
import 'dates_pt.dart';
import 'design/components.dart';
import 'pantry_words.dart';
import 'pick_list.dart';
import 'theme.dart';

/// O que acaba o prazo nestes dias está no topo ("Gastar primeiro"), como as ideias do servidor.
const _useSoonDays = 5;

IconData _placeIcon(PantryPlace place) => switch (place) {
  PantryPlace.fridge => Icons.kitchen_rounded,
  PantryPlace.freezer => Icons.ac_unit_rounded,
  PantryPlace.cupboard => Icons.shelves,
};

final _freezer = RegExp('congelad|gelado|frozen|ice cream');
final _fridge = RegExp(
  'latic|carne|peixe|talho|iogurte|queijo|manteiga|natas|fiambre|frango|salada|alface|'
  'dairy|meat|fish|yog|cheese|butter|cream|chicken|lettuce',
);
final _notFood = RegExp('higiene|limpeza|casa|animais|bebé|hygiene|cleaning|household|pets|baby');

/// Onde se costuma guardar isto, pela secção ou pelo nome: um palpite, que se muda com um toque.
PantryPlace guessPlace(String name, String? category) {
  final text = '${category ?? ''} $name'.toLowerCase().replaceAll('í', 'i');
  return _freezer.hasMatch(text)
      ? PantryPlace.freezer
      : _fridge.hasMatch(text)
      ? PantryPlace.fridge
      : PantryPlace.cupboard;
}

Future<DateTime?> _pickExpiry(BuildContext context, DateTime? current, DateTime today) => showDatePicker(
  context: context,
  initialDate: current ?? today,
  firstDate: DateTime(today.year - 2),
  lastDate: DateTime(today.year + 15),
  helpText: 'Validade'.tr,
);

/// A despensa: o que há em casa, o que se tem de gastar primeiro, o que se pode cozinhar com isso e o que está a acabar.
/// Segue as permissões das Refeições.
class PantryScreen extends StatefulWidget {
  const PantryScreen({super.key, required this.household});

  final HouseholdSummary household;

  @override
  State<PantryScreen> createState() => _PantryScreenState();
}

class _PantryScreenState extends State<PantryScreen> {
  late final LiveLoader<(HouseholdDetails, Pantry)> _loader = LiveLoader(
    realtime: context.read<HouseholdRealtime>(),
    when: (event) => event is PantryChanged || event is MealsChanged,
    fetch: () => (_api.getHousehold(_id), _api.getPantry(_id)).wait,
  );
  final _input = TextEditingController();

  ApiClient get _api => context.read<ApiClient>();

  String get _id => widget.household.id;

  bool get _canUse => widget.household.accessTo(HouseholdModule.meals).canParticipate;

  bool get _canShop => widget.household.accessTo(HouseholdModule.shopping).canParticipate;

  @override
  void dispose() {
    _loader.dispose();
    _input.dispose();
    super.dispose();
  }

  Future<bool> _run(Future<void> Function() action) async {
    var done = true;
    try {
      await action();
    } catch (e) {
      done = false;
      if (mounted) showError(context, e);
    }
    if (mounted) await _loader.load();
    return done && mounted;
  }

  void _tell(String text, {VoidCallback? undo}) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(text),
        persist: false,
        duration: const Duration(seconds: 6),
        action: undo == null ? null : SnackBarAction(label: 'Desfazer'.tr, onPressed: undo),
      ),
    );

  Future<void> _add() async {
    final items = [
      for (final (name, quantity) in parseTypedItems(_input.text))
        PantryItem(id: newItemId(), name: name, quantity: quantity, place: guessPlace(name, null)),
    ];
    if (items.isEmpty) return;
    if (await _run(() => _api.addToPantry(_id, items))) _input.clear();
  }

  Future<void> _edit(PantryItem item, DateTime today) async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _ItemSheet(item: item, today: today, onSave: (changed) => _api.savePantryItem(_id, changed)),
    );
    if (saved != null && mounted) await _loader.load();
  }

  Future<void> _finish(PantryItem item, {bool buy = false}) async {
    ShoppingList? list;
    if (buy) {
      list = await pickShoppingList(context, _id);
      if (list == null || !mounted) return;
    }
    final done = await _run(() async {
      if (list != null) await _api.pantryToList(_id, list.id, [item.id]);
      await _api.deletePantryItem(_id, item.id);
    });
    if (!done) return;
    _tell(
      list == null ? '«${item.name}» saiu da despensa.'.tr : '«${item.name}» está na lista «${list.name}».'.tr,
      undo: () {
        if (mounted) _run(() => _api.addToPantry(_id, [item]));
      },
    );
  }

  Future<void> _buyLow(List<PantryItem> low) async {
    final list = await pickShoppingList(context, _id);
    if (list == null || !mounted) return;
    var names = const <String>[];
    if (!await _run(() async => names = await _api.pantryToList(_id, list.id, [for (final i in low) i.id]))) return;
    final added = names.join(', ');
    _tell(names.isEmpty ? 'Já está tudo na lista «${list.name}».'.tr : 'Foram para a lista «${list.name}»: $added.'.tr);
  }

  /// Escolher o dia para cozinhar a ideia: os próximos jantares, com o que já lá está.
  Future<void> _cook(RecipeIdea idea, DateTime today) async {
    final days = [for (var i = 0; i < _useSoonDays; i++) DateTime(today.year, today.month, today.day + i)];
    final Map<DateTime, String> planned;
    try {
      final (plan, recipes) = await (_api.getMealPlan(_id, days.first, days.last), _api.getRecipes(_id)).wait;
      final titles = {for (final r in recipes) r.id: r.title};
      planned = {
        for (final e in plan)
          if (e.slot == MealSlot.dinner && !e.isEmpty) DateUtils.dateOnly(e.date): titles[e.recipeId] ?? e.text ?? '',
      };
    } catch (e) {
      if (mounted) showError(context, e);
      return;
    }
    if (!mounted) return;
    final day = await showModalBottomSheet<DateTime>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text('Em que jantar fazes «${idea.title}»?'.tr, style: Theme.of(context).textTheme.titleLarge),
            ),
            for (final d in days)
              ListTile(
                title: Text(d == today ? 'Hoje'.tr : capitalize(formatLongDate(d))),
                subtitle: Text(switch (planned[d]) {
                  final meal? => 'Fica em vez de «$meal»'.tr,
                  null => 'Livre'.tr,
                }),
                onTap: () => Navigator.pop(context, d),
              ),
            const SizedBox(height: KubicoSpace.s16),
          ],
        ),
      ),
    );
    if (day == null || !mounted) return;
    if (await _run(() => _api.saveMeal(_id, day, MealSlot.dinner, recipeId: idea.recipeId))) {
      _tell('«${idea.title}» está no jantar de ${formatDayMonth(day)}.'.tr);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('Despensa'.tr)),
    body: LiveLoaderView(loader: _loader, builder: _content),
  );

  Widget _content(BuildContext context, (HouseholdDetails, Pantry) data) {
    final (details, pantry) = data;
    final today = details.todayAt(clock.now());
    final limit = DateTime(today.year, today.month, today.day + _useSoonDays);
    bool isSoon(PantryItem i) => switch (i.expiresOn) {
      final d? => !DateUtils.dateOnly(d).isAfter(limit),
      null => false,
    };
    final soon = [...pantry.items.where(isSoon)];
    final low = [...pantry.items.where((i) => i.isLow)];
    final color = context.kubico.area(KubicoArea.shopping).color;
    return ListView(
      padding: readablePadding(context, bottom: 24),
      children: [
        if (_canUse)
          TextField(
            controller: _input,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(
              labelText: 'O que há em casa?'.tr,
              hintText: 'arroz, 6 ovos, queijo'.tr,
              suffixIcon: IconButton(
                tooltip: 'Juntar à despensa'.tr,
                onPressed: _add,
                icon: const Icon(Icons.add_rounded),
              ),
            ),
            onSubmitted: (_) => _add(),
          ),
        if (pantry.items.isEmpty)
          StateView(
            icon: Icons.kitchen_rounded,
            color: color,
            title: 'A despensa está vazia'.tr,
            message: _canUse
                ? 'Escreve o que há em casa ou, depois das compras, toca em «Arrumar em casa» no carrinho.'.tr
                : 'Quando alguém puser cá alguma coisa, aparece aqui.'.tr,
            inList: true,
          ),
        if (soon.isNotEmpty) ...[
          SectionHeader('Gastar primeiro'.tr, icon: Icons.hourglass_bottom_rounded, color: color),
          for (final item in soon) _item(item, today),
        ],
        if (pantry.ideas.isNotEmpty) ...[
          SectionHeader('Cozinhar com isto'.tr, icon: Icons.restaurant_menu_rounded, color: color),
          for (final idea in pantry.ideas)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(idea.title),
              subtitle: Text(_describeIdea(idea)),
              trailing: _canUse ? const Icon(Icons.chevron_right_rounded) : null,
              onTap: _canUse ? () => _cook(idea, today) : null,
            ),
        ],
        if (_canShop && low.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: KubicoSpace.s16),
            child: FilledButton.tonalIcon(
              onPressed: () => _buyLow(low),
              icon: const Icon(Icons.add_shopping_cart_rounded),
              label: Text('Pôr na lista o que está a acabar (${low.length})'.tr),
            ),
          ),
        for (final place in PantryPlace.values)
          if ([...pantry.items.where((i) => i.place == place && !isSoon(i))] case final items
              when items.isNotEmpty) ...[
            SectionHeader(place.label, icon: _placeIcon(place), color: color),
            for (final item in items) _item(item, today),
          ],
      ],
    );
  }

  String _describeIdea(RecipeIdea idea) {
    final uses = idea.uses.join(', ');
    final missing = idea.missing.join(', ');
    return [
      'Gasta: $uses'.tr,
      if (idea.missing.isEmpty)
        'Não falta nada'.tr
      else if (idea.missing.length <= 3)
        'Falta: $missing'.tr
      else
        'Faltam ${idea.missing.length} ingredientes'.tr,
    ].join('\n');
  }

  Widget _item(PantryItem item, DateTime today) {
    final expires = item.expiresOn;
    // Perto do fim ou passado: cor de aviso, nunca vermelho.
    final urgent = expires != null && expires.isBefore(DateTime(today.year, today.month, today.day + 3));
    return ListTile(
      key: ValueKey('pantry-${item.id}'),
      contentPadding: EdgeInsets.zero,
      title: Text(item.quantity == null ? item.name : '${item.name} (${item.quantity})'),
      subtitle: !item.isLow && expires == null
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (expires != null)
                  Text(
                    describeExpiry(expires, today),
                    style: urgent ? TextStyle(color: context.kubico.warning, fontWeight: FontWeight.w600) : null,
                  ),
                if (item.isLow) Text('Está a acabar'.tr),
              ],
            ),
      onTap: _canUse ? () => _edit(item, today) : null,
      trailing: _canUse
          ? PopupMenuButton<VoidCallback>(
              tooltip: 'Opções de «${item.name}»'.tr,
              onSelected: (action) => action(),
              itemBuilder: (_) => [
                PopupMenuItem(value: () => _finish(item), child: Text('Acabou'.tr)),
                if (_canShop)
                  PopupMenuItem(value: () => _finish(item, buy: true), child: Text('Acabou, pôr na lista'.tr)),
                PopupMenuItem(
                  value: () => _run(() => _api.savePantryItem(_id, item.withLow(!item.isLow))),
                  child: Text(item.isLow ? 'Já não está a acabar'.tr : 'Está a acabar'.tr),
                ),
              ],
            )
          : null,
    );
  }
}

class _PlacePicker extends StatelessWidget {
  const _PlacePicker({required this.place, required this.onChanged});

  final PantryPlace place;
  final ValueChanged<PantryPlace> onChanged;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: KubicoSpace.s8,
    children: [
      for (final p in PantryPlace.values)
        ChoiceChip(label: Text(p.label), selected: p == place, onSelected: (_) => onChanged(p)),
    ],
  );
}

class _ExpiryChip extends StatelessWidget {
  const _ExpiryChip({required this.date, required this.today, required this.onChanged});

  final DateTime? date;
  final DateTime today;
  final ValueChanged<DateTime?> onChanged;

  @override
  Widget build(BuildContext context) => InputChip(
    avatar: const Icon(Icons.event_rounded, size: 18),
    label: Text(switch (date) {
      final d? => 'Validade: ${formatShortDate(d)}'.tr,
      null => 'Juntar validade'.tr,
    }),
    onPressed: () async {
      final picked = await _pickExpiry(context, date, today);
      if (picked != null) onChanged(picked);
    },
    onDeleted: date == null ? null : () => onChanged(null),
    deleteButtonTooltipMessage: 'Tirar a validade'.tr,
  );
}

class _ItemSheet extends StatefulWidget {
  const _ItemSheet({required this.item, required this.today, required this.onSave});

  final PantryItem item;
  final DateTime today;
  final Future<void> Function(PantryItem item) onSave;

  @override
  State<_ItemSheet> createState() => _ItemSheetState();
}

class _ItemSheetState extends State<_ItemSheet> {
  late final _name = TextEditingController(text: widget.item.name);
  late final _quantity = TextEditingController(text: widget.item.quantity);
  late var _place = widget.item.place;
  late var _expires = widget.item.expiresOn;
  late var _low = widget.item.isLow;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _quantity.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty) {
      setState(() => _error = 'Escreve o nome do artigo.'.tr);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onSave(
        PantryItem(
          id: widget.item.id,
          name: _name.text.trim(),
          quantity: _quantity.text.trim().isEmpty ? null : _quantity.text.trim(),
          category: widget.item.category,
          place: _place,
          expiresOn: _expires,
          isLow: _low,
        ),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = errorText(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: KubicoSpace.s12,
        children: [
          TextField(
            controller: _name,
            maxLength: 200,
            buildCounter: quietCounter,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(labelText: 'Nome'.tr),
          ),
          TextField(
            controller: _quantity,
            maxLength: 50,
            buildCounter: quietCounter,
            decoration: InputDecoration(labelText: 'Quantidade (opcional)'.tr),
          ),
          _PlacePicker(place: _place, onChanged: (p) => setState(() => _place = p)),
          Align(
            alignment: Alignment.centerLeft,
            child: _ExpiryChip(date: _expires, today: widget.today, onChanged: (d) => setState(() => _expires = d)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('Está a acabar'.tr),
            value: _low,
            onChanged: (v) => setState(() => _low = v),
          ),
          if (_error case final text?)
            Semantics(
              liveRegion: true,
              child: Text(text, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
          FilledButton(onPressed: _saving ? null : _save, child: Text('Guardar'.tr)),
        ],
      ),
    ),
  );
}

/// Depois das compras: o que está no carrinho passa para casa. Já vem tudo escolhido, com o sítio adivinhado; a validade
/// só se põe onde interessa. Devolve true quando guardou.
class PutAwayScreen extends StatefulWidget {
  const PutAwayScreen({super.key, required this.householdId, required this.items});

  final String householdId;
  final List<ShoppingItem> items;

  @override
  State<PutAwayScreen> createState() => _PutAwayScreenState();
}

class _PutAwayScreenState extends State<PutAwayScreen> {
  // Os detergentes e afins não são de comer: ficam por escolher.
  late final _chosen = {
    for (final i in widget.items)
      if (!_notFood.hasMatch((i.category ?? '').toLowerCase())) i.id,
  };
  late final _places = {for (final i in widget.items) i.id: guessPlace(i.name, i.category)};
  final _expires = <String, DateTime>{};
  bool _saving = false;

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      // O id do artigo da lista serve aqui: repetir o pedido não põe nada duas vezes.
      final items = [
        for (final i in widget.items)
          if (_chosen.contains(i.id))
            PantryItem(
              id: i.id,
              name: i.name,
              quantity: i.quantity,
              category: i.category,
              place: _places[i.id]!,
              expiresOn: _expires[i.id],
            ),
      ];
      final api = context.read<ApiClient>();
      for (var at = 0; at < items.length; at += 100) {
        await api.addToPantry(widget.householdId, items.skip(at).take(100).toList());
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final today = DateUtils.dateOnly(clock.now());
    return Scaffold(
      appBar: AppBar(title: Text('Arrumar em casa'.tr)),
      body: ListView.builder(
        padding: readablePadding(context, bottom: 24),
        itemCount: widget.items.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) {
            return Padding(
              padding: const EdgeInsets.only(bottom: KubicoSpace.s8),
              child: Text(
                'O que escolheres fica na despensa e o carrinho limpa-se. Põe a validade só no que se estraga.'.tr,
              ),
            );
          }
          final item = widget.items[index - 1];
          final chosen = _chosen.contains(item.id);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(item.name),
                subtitle: item.quantity == null ? null : Text(item.quantity!),
                value: chosen,
                onChanged: (v) => setState(() => v! ? _chosen.add(item.id) : _chosen.remove(item.id)),
              ),
              if (chosen)
                Padding(
                  padding: const EdgeInsets.only(bottom: KubicoSpace.s12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _PlacePicker(place: _places[item.id]!, onChanged: (p) => setState(() => _places[item.id] = p)),
                      _ExpiryChip(
                        date: _expires[item.id],
                        today: today,
                        onChanged: (d) => setState(() => d == null ? _expires.remove(item.id) : _expires[item.id] = d),
                      ),
                    ],
                  ),
                ),
            ],
          );
        },
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(KubicoSpace.s16),
          child: FilledButton(
            onPressed: _saving || _chosen.isEmpty ? null : _save,
            child: Text('Arrumar e limpar o carrinho'.tr),
          ),
        ),
      ),
    );
  }
}
