import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../l10n/strings.dart';
import '../realtime/household_realtime.dart';
import '../realtime/live_loader.dart';
import '../session/session_controller.dart';
import '../shopping/shopping_repository.dart' show newItemId;
import 'chore_history_screen.dart' show PickedPhoto, pickChorePhoto;
import 'dates_pt.dart';
import 'design/components.dart';
import 'theme.dart';

class _WallData {
  _WallData(this.details, this.page);

  final HouseholdDetails details;
  final WallPage page;
}

/// O mural da família: mensagens, fotografias e avisos fixados, com reações. É de todos os membros da casa; os
/// adultos fixam avisos e apagam o que for preciso.
class WallScreen extends StatefulWidget {
  const WallScreen({super.key, required this.household});

  final HouseholdSummary household;

  @override
  State<WallScreen> createState() => _WallScreenState();
}

class _WallScreenState extends State<WallScreen> {
  late final LiveLoader<_WallData> _loader = LiveLoader(
    realtime: context.read<HouseholdRealtime>(),
    when: (event) => event is WallChanged || event is MembersChanged,
    fetch: () async {
      final api = context.read<ApiClient>();
      final (details, page) = await (api.getHousehold(widget.household.id), api.getWall(widget.household.id)).wait;
      // As mensagens mais antigas já vistas continuam à vista depois de uma recarga.
      _older = [];
      _hasMoreOlder = page.hasMore;
      return _WallData(details, page);
    },
  );

  final _text = TextEditingController();
  PickedPhoto? _photo;
  var _pinned = false;
  var _sending = false;
  var _loadingOlder = false;
  var _older = <WallPost>[];
  var _hasMoreOlder = false;

  ApiClient get _api => context.read<ApiClient>();

  String get _householdId => widget.household.id;

  bool get _canManage => widget.household.role.canManageContent;

  @override
  void dispose() {
    _loader.dispose();
    _text.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _text.text.trim();
    if (text.isEmpty && _photo == null) return;
    setState(() => _sending = true);
    try {
      await _api.postToWall(
        _householdId,
        id: newItemId(),
        text: text.isEmpty ? null : text,
        pinned: _pinned,
        photo: _photo,
      );
      _text.clear();
      setState(() {
        _photo = null;
        _pinned = false;
      });
      await _loader.load();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _pickPhoto() async {
    final photo = await pickChorePhoto(context, prompt: 'Uma fotografia para a família.'.tr);
    if (photo != null) setState(() => _photo = photo);
  }

  Future<void> _loadOlder(List<WallPost> shown) async {
    if (shown.isEmpty) return;
    setState(() => _loadingOlder = true);
    try {
      final page = await _api.getWall(_householdId, before: shown.last.createdAt);
      setState(() {
        _older = [..._older, ...page.posts];
        _hasMoreOlder = page.hasMore;
      });
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _loadingOlder = false);
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
      await _loader.load();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _delete(WallPost post) async {
    final ok = await confirmAction(
      context,
      'Apagar esta mensagem?'.tr,
      'Sai do mural para toda a casa, com a fotografia e as reações. Não se pode desfazer.'.tr,
      'Apagar'.tr,
    );
    if (ok) await _run(() => _api.deleteWallPost(_householdId, post.id));
  }

  Future<void> _react(WallPost post, String? mine) async {
    final chosen = await showModalBottomSheet<String>(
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
              if (mine != null)
                TextButton(onPressed: () => Navigator.pop(context, ''), child: Text('Tirar a reação'.tr)),
            ],
          ),
        ),
      ),
    );
    if (chosen == null) return;
    await _run(() => _api.reactToWallPost(_householdId, post.id, chosen.isEmpty ? null : chosen));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('Mural da família'.tr)),
    body: Column(
      children: [
        Expanded(
          child: LiveLoaderView(loader: _loader, builder: _content),
        ),
        _composer(context),
      ],
    ),
  );

  Widget _content(BuildContext context, _WallData data) {
    final me = context.watch<SessionController>().user?.id;
    final posts = [...data.page.posts, ..._older];
    final hasMore = _older.isEmpty ? data.page.hasMore : _hasMoreOlder;
    if (data.page.pinned.isEmpty && posts.isEmpty) {
      return StateView(
        icon: Icons.forum_rounded,
        illustration: KubicoIllustration.house,
        title: 'O mural ainda está vazio'.tr,
        message: 'Escreve a primeira mensagem para a família: um recado, uma boa notícia ou uma fotografia.'.tr,
      );
    }
    final items = [...data.page.pinned, ...posts];
    return RefreshIndicator(
      onRefresh: _loader.load,
      child: ListView.builder(
        padding: readablePadding(context, bottom: 16),
        itemCount: items.length + (hasMore ? 1 : 0),
        itemBuilder: (context, i) {
          if (i == items.length) {
            return Center(
              child: TextButton.icon(
                onPressed: _loadingOlder ? null : () => _loadOlder(posts),
                icon: const Icon(Icons.expand_more_rounded),
                label: Text('Ver mensagens mais antigas'.tr),
              ),
            );
          }
          final post = items[i];
          return _PostCard(
            key: ValueKey(post.id),
            post: post,
            householdId: _householdId,
            details: data.details,
            me: me,
            canManage: _canManage,
            onReact: () => _react(post, post.reactionOf(me)),
            onDelete: () => _delete(post),
            onPin: (pinned) => _run(() => _api.pinWallPost(_householdId, post.id, pinned: pinned)),
          );
        },
      ),
    );
  }

  Widget _composer(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainer,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_photo case final photo?)
                Padding(
                  padding: const EdgeInsets.only(left: 8, bottom: 8),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(KubicoRadius.field),
                        child: Image.memory(photo.bytes, width: 56, height: 56, fit: BoxFit.cover, cacheWidth: 112),
                      ),
                      const SizedBox(width: 8),
                      Expanded(child: Text(photo.name, overflow: TextOverflow.ellipsis)),
                      IconButton(
                        tooltip: 'Tirar a fotografia'.tr,
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () => setState(() => _photo = null),
                      ),
                    ],
                  ),
                ),
              if (_canManage)
                CheckboxListTile(
                  dense: true,
                  value: _pinned,
                  onChanged: (v) => setState(() => _pinned = v ?? false),
                  title: Text('Fixar como aviso (toda a casa recebe)'.tr),
                  controlAffinity: ListTileControlAffinity.leading,
                ),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  IconButton(
                    tooltip: 'Juntar uma fotografia'.tr,
                    icon: const Icon(Icons.add_photo_alternate_rounded),
                    onPressed: _sending ? null : _pickPhoto,
                  ),
                  Expanded(
                    child: TextField(
                      controller: _text,
                      minLines: 1,
                      maxLines: 5,
                      maxLength: 1000,
                      buildCounter: (_, {required currentLength, required isFocused, maxLength}) => null,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: InputDecoration(labelText: 'Escreve para a família'.tr),
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton.filled(
                    tooltip: 'Publicar'.tr,
                    icon: _sending
                        ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.send_rounded),
                    onPressed: _sending ? null : _send,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PostCard extends StatelessWidget {
  const _PostCard({
    required this.post,
    required this.householdId,
    required this.details,
    required this.me,
    required this.canManage,
    required this.onReact,
    required this.onDelete,
    required this.onPin,
    super.key,
  });

  final WallPost post;
  final String householdId;
  final HouseholdDetails details;
  final String? me;
  final bool canManage;
  final VoidCallback onReact;
  final VoidCallback onDelete;
  final ValueChanged<bool> onPin;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final author = details.member(post.authorUserId);
    final name = author?.displayName ?? 'Antigo membro'.tr;
    final when = post.createdAt.toLocal();
    final mine = post.reactionOf(me);
    final counts = <String, int>{};
    for (final r in post.reactions) {
      counts[r.emoji] = (counts[r.emoji] ?? 0) + 1;
    }
    final canDelete = canManage || post.authorUserId == me;

    return Card(
      color: post.isPinned ? context.kubico.infoContainer : null,
      margin: const EdgeInsets.only(bottom: KubicoSpace.s12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(KubicoSpace.s12, KubicoSpace.s8, KubicoSpace.s4, KubicoSpace.s12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                MemberAvatar(
                  name: name,
                  color: author?.color ?? '',
                  emoji: author?.avatar,
                  photo: author?.photo,
                  size: 36,
                ),
                const SizedBox(width: KubicoSpace.s12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(name, style: theme.textTheme.titleSmall),
                      Text(
                        '${formatDayMonthShort(when)}, ${formatTime(when)}',
                        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                if (post.isPinned)
                  Chip(
                    avatar: Icon(Icons.push_pin_rounded, size: 16, color: context.kubico.onInfoContainer),
                    label: Text('Aviso'.tr),
                    visualDensity: VisualDensity.compact,
                  ),
                if (canDelete || canManage)
                  PopupMenuButton<String>(
                    tooltip: 'Mais opções'.tr,
                    icon: const Icon(Icons.more_horiz_rounded),
                    onSelected: (choice) => switch (choice) {
                      'pin' => onPin(true),
                      'unpin' => onPin(false),
                      _ => onDelete(),
                    },
                    itemBuilder: (_) => [
                      if (canManage && !post.isPinned) PopupMenuItem(value: 'pin', child: Text('Fixar como aviso'.tr)),
                      if (canManage && post.isPinned) PopupMenuItem(value: 'unpin', child: Text('Deixar de fixar'.tr)),
                      if (canDelete) PopupMenuItem(value: 'delete', child: Text('Apagar'.tr)),
                    ],
                  ),
              ],
            ),
            if (post.text case final text?)
              Padding(
                padding: const EdgeInsets.only(top: KubicoSpace.s8, right: KubicoSpace.s8),
                child: Text(text, style: theme.textTheme.bodyLarge),
              ),
            if (post.hasPhoto)
              Padding(
                padding: const EdgeInsets.only(top: KubicoSpace.s8, right: KubicoSpace.s8),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(KubicoRadius.field),
                  child: WallPhotoImage(householdId: householdId, postId: post.id),
                ),
              ),
            const SizedBox(height: KubicoSpace.s8),
            Wrap(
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
            ),
          ],
        ),
      ),
    );
  }
}

/// A fotografia de uma mensagem, lida do servidor com a sessão (as últimas vistas ficam na memória).
class WallPhotoImage extends StatefulWidget {
  const WallPhotoImage({super.key, required this.householdId, required this.postId});

  final String householdId;
  final String postId;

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
      // No máximo a largura do ecrã: uma foto enorme não chega a ser descodificada inteira.
      AsyncSnapshot(:final data?) => Image.memory(
        data,
        fit: BoxFit.cover,
        width: double.infinity,
        cacheWidth: (MediaQuery.sizeOf(context).width * MediaQuery.devicePixelRatioOf(context)).round(),
        semanticLabel: 'Fotografia'.tr,
      ),
      AsyncSnapshot(hasError: true) => const SizedBox(
        height: 120,
        child: Center(child: Icon(Icons.broken_image_rounded)),
      ),
      _ => const SizedBox(height: 160, child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
    },
  );
}
