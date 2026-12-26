import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../l10n/strings.dart';
import 'dates_pt.dart';
import 'design/components.dart';
import 'theme.dart';

/// Procurar em tudo o que é da casa (fase 7). Tocar num resultado fecha o ecrã e devolve-o: quem o abriu leva a pessoa
/// à área dele. O servidor só devolve o que ela veria ao abrir cada área.
class SearchScreen extends StatefulWidget {
  const SearchScreen({required this.household, super.key});

  final HouseholdSummary household;

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _query = TextEditingController();
  Timer? _wait;
  var _request = 0;
  var _searching = false;
  ({String query, List<SearchHit> hits, bool hasMore})? _found;
  Object? _error;

  @override
  void dispose() {
    _wait?.cancel();
    _query.dispose();
    super.dispose();
  }

  void _changed(String _) {
    _wait?.cancel();
    _wait = Timer(const Duration(milliseconds: 300), _search);
    setState(() {});
  }

  Future<void> _search() async {
    _wait?.cancel();
    final query = _query.text.trim();
    final request = ++_request;
    if (query.length < 2) {
      setState(() {
        _found = null;
        _error = null;
        _searching = false;
      });
      return;
    }
    setState(() => _searching = true);
    try {
      final result = await context.read<ApiClient>().search(widget.household.id, query);
      // Só conta a resposta ao que está escrito agora.
      if (!mounted || request != _request) return;
      setState(() {
        _found = (query: query, hits: result.hits, hasMore: result.hasMore);
        _error = null;
        _searching = false;
      });
    } catch (e) {
      if (!mounted || request != _request) return;
      setState(() {
        _error = e;
        _searching = false;
      });
    }
  }

  static (IconData, KubicoArea) _look(SearchKind kind) => switch (kind) {
    SearchKind.event => (Icons.event_rounded, KubicoArea.calendar),
    SearchKind.chore => (Icons.check_circle_rounded, KubicoArea.chores),
    SearchKind.item => (Icons.shopping_cart_rounded, KubicoArea.shopping),
    SearchKind.recipe => (Icons.restaurant_rounded, KubicoArea.shopping),
    SearchKind.expense => (Icons.receipt_long_rounded, KubicoArea.money),
    SearchKind.payment => (Icons.event_repeat_rounded, KubicoArea.money),
    SearchKind.appliance => (Icons.kitchen_rounded, KubicoArea.today),
    SearchKind.document => (Icons.folder_rounded, KubicoArea.today),
    SearchKind.contact => (Icons.contact_phone_rounded, KubicoArea.today),
    SearchKind.note => (Icons.sticky_note_2_rounded, KubicoArea.today),
    SearchKind.pet => (Icons.pets_rounded, KubicoArea.today),
    SearchKind.school => (Icons.school_rounded, KubicoArea.today),
    SearchKind.wall => (Icons.forum_rounded, KubicoArea.today),
    SearchKind.memory => (Icons.photo_album_rounded, KubicoArea.today),
    SearchKind.meter => (Icons.speed_rounded, KubicoArea.money),
    SearchKind.pantry => (Icons.kitchen_rounded, KubicoArea.shopping),
    SearchKind.outside => (Icons.event_repeat_rounded, KubicoArea.calendar),
  };

  static String _detail(SearchHit hit) {
    final date = hit.date;
    final day = date == null
        ? null
        : date.year == clock.now().year
        ? formatLongDate(date)
        : formatFullDate(date);
    return [
      ?switch (hit.kind) {
        SearchKind.payment when day != null => 'Próximo: $day'.tr,
        SearchKind.document when day != null => 'Validade: $day'.tr,
        _ => day,
      },
      ?hit.time,
      if (hit.amountCents case final cents?) formatEuros(cents),
      ?hit.detail,
      if (hit.isDone && hit.kind == SearchKind.chore) 'Feita'.tr,
      if (hit.isDone && hit.kind == SearchKind.item) 'No carrinho'.tr,
    ].join(' · ');
  }

  Widget _results(List<SearchHit> hits, {required bool hasMore}) {
    final colors = Theme.of(context).colorScheme;
    return ListView(
      padding: readablePadding(context),
      children: [
        for (final (i, hit) in hits.indexed) ...[
          if (i == 0 || hits[i - 1].kind != hit.kind) SectionHeader(hit.kind.label),
          () {
            final (icon, area) = _look(hit.kind);
            final detail = _detail(hit);
            return ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(icon, color: hit.isDone ? colors.onSurfaceVariant : context.kubico.area(area).color),
              title: Text(hit.title, maxLines: 3, overflow: TextOverflow.ellipsis),
              subtitle: detail.isEmpty ? null : Text(detail),
              onTap: () => Navigator.pop(context, hit),
            );
          }(),
        ],
        if (hasMore)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Text(
              'Há mais do que cabe aqui. Escreve mais uma palavra para encontrar mais depressa.'.tr,
              style: TextStyle(color: colors.onSurfaceVariant),
            ),
          ),
        const SizedBox(height: 24),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final found = _found;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        // A caixa cresce com a letra.
        toolbarHeight: 44 + MediaQuery.textScalerOf(context).scale(24),
        title: Padding(
          padding: const EdgeInsets.only(right: 12),
          child: TextField(
            controller: _query,
            autofocus: true,
            inputFormatters: [LengthLimitingTextInputFormatter(100)],
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: 'Procurar em tudo'.tr,
              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              suffixIcon: _query.text.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.close_rounded),
                      tooltip: 'Limpar'.tr,
                      onPressed: () {
                        _query.clear();
                        _search();
                      },
                    ),
            ),
            onChanged: _changed,
            onSubmitted: (_) => _search(),
          ),
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(2),
          child: _searching ? const LinearProgressIndicator(minHeight: 2) : const SizedBox(height: 2),
        ),
      ),
      body: switch ((_error, found)) {
        (final error?, _) => StateView.error(message: errorText(error), offline: isOffline(error), onRetry: _search),
        (_, null) => StateView(
          icon: Icons.search_rounded,
          title: 'O que procuras?'.tr,
          message:
              'Uma palavra chega: o nome de um evento, de uma tarefa, de uma receita, de um contacto, de uma despesa '
                      'ou de alguém da casa.'
                  .tr,
        ),
        (_, final f?) when f.hits.isEmpty => StateView(
          icon: Icons.search_off_rounded,
          title: 'Não encontrei «${f.query}»'.tr,
          message: 'Experimenta outra palavra. A saúde e os números dos documentos não se procuram aqui.'.tr,
        ),
        (_, final f?) => _results(f.hits, hasMore: f.hasMore),
      },
    );
  }
}
