import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../l10n/strings.dart';
import '../shopping/shopping_repository.dart' show newItemId;
import 'design/components.dart';
import 'theme.dart';

/// Escolher uma lista-modelo: as que a casa guardou e as prontas. Devolve a lista criada.
class ListTemplatesScreen extends StatefulWidget {
  const ListTemplatesScreen({required this.householdId, super.key});

  final String householdId;

  @override
  State<ListTemplatesScreen> createState() => _ListTemplatesScreenState();
}

class _ListTemplatesScreenState extends State<ListTemplatesScreen> {
  ListTemplates? _templates;
  Object? _error;

  ApiClient get _api => context.read<ApiClient>();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final templates = await _api.getListTemplates(widget.householdId);
      if (mounted) {
        setState(() {
          _templates = templates;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _use(ListTemplate template) async {
    final navigator = Navigator.of(context);
    final list = await navigator.push<ShoppingList>(
      MaterialPageRoute(
        builder: (_) => UseTemplateScreen(householdId: widget.householdId, template: template),
      ),
    );
    if (list != null && mounted) navigator.pop(list);
  }

  Future<void> _delete(ListTemplate template) async {
    final confirmed = await confirmAction(
      context,
      'Apagar «${template.name}»?'.tr,
      'O modelo deixa de aparecer a toda a casa. As listas já criadas ficam como estão.'.tr,
      'Apagar'.tr,
    );
    if (!confirmed || !mounted) return;
    try {
      await _api.deleteListTemplate(widget.householdId, template.id!);
    } catch (e) {
      if (mounted) showError(context, e);
    }
    if (mounted) await _load();
  }

  Widget _card(ListTemplate template) => Card(
    child: ListTile(
      leading: Icon(template.id == null ? Icons.auto_awesome_rounded : Icons.bookmark_rounded),
      title: Text(template.name),
      subtitle: Text(
        template.items.map((i) => i.name).join(', '),
        maxLines: hasLargeText(context) ? 4 : 2,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: template.id == null
          ? null
          : IconButton(
              tooltip: 'Apagar modelo'.tr,
              icon: const Icon(Icons.delete_outline_rounded),
              onPressed: () => _delete(template),
            ),
      onTap: () => _use(template),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final templates = _templates;
    return Scaffold(
      appBar: AppBar(title: Text('Listas-modelo'.tr)),
      body: templates == null
          ? _error == null
                ? const Center(child: CircularProgressIndicator())
                : StateView.error(message: errorText(_error!), offline: isOffline(_error!), onRetry: _load)
          : ListView(
              padding: readablePadding(context, bottom: 32),
              children: [
                SectionHeader('Da nossa casa'.tr),
                if (templates.mine.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Text(
                      'Ainda não guardaram nenhum. Abre uma lista e escolhe «Guardar como modelo» nas opções.'.tr,
                      style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
                    ),
                  ),
                for (final t in templates.mine) _card(t),
                SectionHeader('Prontas a usar'.tr),
                for (final t in templates.ready) _card(t),
              ],
            ),
    );
  }
}

/// O nome da lista nova e o que entra nela (tudo escolhido à partida). Devolve a lista criada.
class UseTemplateScreen extends StatefulWidget {
  const UseTemplateScreen({required this.householdId, required this.template, super.key});

  final String householdId;
  final ListTemplate template;

  @override
  State<UseTemplateScreen> createState() => _UseTemplateScreenState();
}

class _UseTemplateScreenState extends State<UseTemplateScreen> {
  late final _name = TextEditingController(text: widget.template.name);
  late final _chosen = {for (var i = 0; i < widget.template.items.length; i++) i};

  /// O mesmo em todas as tentativas: repetir depois de uma falha de rede não cria outra lista.
  final _id = newItemId();
  bool _saving = false;
  String? _nameError;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _nameError = 'Escreve o nome da lista.'.tr);
      return;
    }
    setState(() {
      _saving = true;
      _nameError = null;
    });
    final navigator = Navigator.of(context);
    try {
      final list = await context.read<ApiClient>().createList(
        widget.householdId,
        name,
        id: _id,
        items: [
          for (final (i, item) in widget.template.items.indexed)
            if (_chosen.contains(i)) item,
        ],
      );
      if (mounted) navigator.pop(list);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.template.items;
    final all = _chosen.length == items.length;
    return Scaffold(
      appBar: AppBar(title: Text('Nova lista'.tr)),
      body: ListView(
        padding: readablePadding(context, top: 16, bottom: 32),
        children: [
          TextField(
            controller: _name,
            maxLength: 100,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(labelText: 'Nome da lista'.tr, errorText: _nameError, counterText: ''),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton(
              onPressed: () => setState(() {
                _chosen.clear();
                if (!all) _chosen.addAll(List.generate(items.length, (i) => i));
              }),
              child: Text(all ? 'Tirar tudo'.tr : 'Escolher tudo'.tr),
            ),
          ),
          for (final (i, item) in items.indexed)
            CheckboxListTile(
              value: _chosen.contains(i),
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(item.quantity == null ? item.name : '${item.name} · ${item.quantity}'),
              onChanged: (value) => setState(() => value! ? _chosen.add(i) : _chosen.remove(i)),
            ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: readablePadding(context, bottom: 12),
          child: FilledButton(
            onPressed: _saving ? null : _create,
            child: Text(switch (_chosen.length) {
              0 => 'Criar lista vazia'.tr,
              1 => 'Criar com 1 artigo'.tr,
              final n => 'Criar com $n artigos'.tr,
            }),
          ),
        ),
      ),
    );
  }
}
