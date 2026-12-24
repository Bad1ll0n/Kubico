import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../l10n/strings.dart';

/// Pergunta com que emoji reagir a uma mensagem ou a uma memória: o escolhido, vazio para tirar a reação, ou null se
/// a pessoa desistiu.
Future<String?> chooseReaction(BuildContext context, String? mine) => showModalBottomSheet<String>(
  context: context,
  showDragHandle: true,
  builder: (context) => SafeArea(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Wrap(
        alignment: WrapAlignment.center,
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final emoji in WallReaction.allowed)
            Semantics(
              button: true,
              selected: emoji == mine,
              label: 'Reagir com $emoji'.tr,
              child: ChoiceChip(
                label: Text(emoji, style: const TextStyle(fontSize: 24)),
                selected: emoji == mine,
                onSelected: (_) => Navigator.pop(context, emoji),
              ),
            ),
          if (mine != null) TextButton(onPressed: () => Navigator.pop(context, ''), child: Text('Tirar a reação'.tr)),
        ],
      ),
    ),
  ),
);

/// As reações de uma mensagem ou de uma memória, com quantas pessoas reagiram e o botão para reagir.
class ReactionsRow extends StatelessWidget {
  const ReactionsRow({required this.post, required this.me, required this.onReact, super.key});

  final WallPost post;
  final String? me;
  final VoidCallback onReact;

  @override
  Widget build(BuildContext context) {
    final mine = post.reactionOf(me);
    final counts = <String, int>{};
    for (final r in post.reactions) {
      counts[r.emoji] = (counts[r.emoji] ?? 0) + 1;
    }
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final MapEntry(key: emoji, value: count) in counts.entries)
          Semantics(
            label: count == 1 ? '1 reação $emoji'.tr : '$count reações $emoji'.tr,
            child: ExcludeSemantics(
              child: FilterChip(
                label: Text('$emoji $count'),
                selected: emoji == mine,
                showCheckmark: false,
                visualDensity: VisualDensity.compact,
                onSelected: (_) => onReact(),
              ),
            ),
          ),
        TextButton.icon(
          onPressed: onReact,
          icon: const Icon(Icons.add_reaction_rounded, size: 20),
          label: Text(mine == null ? 'Reagir'.tr : 'Mudar a reação'.tr),
        ),
      ],
    );
  }
}

/// A fotografia de uma mensagem ou memória, lida do servidor com a sessão (as últimas vistas ficam na memória).
class WallPhotoImage extends StatefulWidget {
  const WallPhotoImage({
    super.key,
    required this.householdId,
    required this.postId,
    this.width,
    this.height,
    this.label,
  });

  final String householdId;
  final String postId;

  /// A largura a que se mostra; null ocupa toda a que houver.
  final double? width;

  /// A altura a que se corta; null mostra-a inteira.
  final double? height;

  /// O que o leitor de ecrã diz (por omissão, "Fotografia").
  final String? label;

  static final _cache = <String, Uint8List>{};

  @override
  State<WallPhotoImage> createState() => _WallPhotoImageState();
}

class _WallPhotoImageState extends State<WallPhotoImage> {
  late final Future<Uint8List> _bytes = _load();

  Future<Uint8List> _load() async {
    final cache = WallPhotoImage._cache;
    final cached = cache.remove(widget.postId);
    final bytes = cached ?? await context.read<ApiClient>().getWallPhoto(widget.householdId, widget.postId);
    cache[widget.postId] = bytes;
    if (cache.length > 30) cache.remove(cache.keys.first);
    return bytes;
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _bytes,
    builder: (context, snapshot) => switch (snapshot) {
      // No máximo o tamanho a que se vê (uma foto deitada cortada num quadrado precisa do dobro da largura): uma
      // foto enorme não chega a ser descodificada inteira.
      AsyncSnapshot(:final data?) => Image.memory(
        data,
        fit: BoxFit.cover,
        width: widget.width ?? double.infinity,
        height: widget.height,
        cacheWidth:
            ((widget.width == null ? MediaQuery.sizeOf(context).width : widget.width! * 2) *
                    MediaQuery.devicePixelRatioOf(context))
                .round(),
        semanticLabel: widget.label ?? 'Fotografia'.tr,
        errorBuilder: (_, _, _) => _broken,
      ),
      AsyncSnapshot(hasError: true) => _broken,
      _ => SizedBox(
        width: widget.width,
        height: widget.height ?? 160,
        child: const Center(child: CircularProgressIndicator(strokeWidth: 2)),
      ),
    },
  );

  Widget get _broken => SizedBox(
    width: widget.width,
    height: widget.height ?? 120,
    child: const Center(child: Icon(Icons.broken_image_rounded)),
  );
}

/// Há quanto tempo foi, para o "Neste dia": "Há um mês", "Há 6 meses", "Há um ano" ou "Há 3 anos".
String describeMemoryAge(DateTime day, DateTime today) {
  final months = (today.year - day.year) * 12 + today.month - day.month;
  final years = months ~/ 12;
  if (years == 1) return 'Há um ano'.tr;
  if (years > 1) return 'Há $years anos'.tr;
  return months == 1 ? 'Há um mês'.tr : 'Há $months meses'.tr;
}
