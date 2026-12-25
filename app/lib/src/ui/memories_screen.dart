import 'package:clock/clock.dart';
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
import 'wall_parts.dart';

class _Album {
  _Album(this.details, this.page);

  final HouseholdDetails details;
  final MemoryPage page;
}

/// O álbum da família: as fotografias do mural e as memórias antigas que cada um junta com a sua data, das mais
/// recentes para trás, mês a mês. É de todos os membros da casa.
class MemoriesScreen extends StatefulWidget {
  const MemoriesScreen({super.key, required this.household});

  final HouseholdSummary household;

  @override
  State<MemoriesScreen> createState() => _MemoriesScreenState();
}

class _MemoriesScreenState extends State<MemoriesScreen> {
  /// Quantas estão à vista: uma recarga volta a pedir as mesmas páginas.
  var _pages = 1;
  var _loadingMore = false;

  late final LiveLoader<_Album> _loader = LiveLoader(
    realtime: context.read<HouseholdRealtime>(),
    when: (event) => event is WallChanged || event is MembersChanged,
    fetch: () async {
      final api = context.read<ApiClient>();
      final details = await api.getHousehold(widget.household.id);
      final memories = <WallPost>[];
      var hasMore = true;
      for (var i = 0; i < _pages && hasMore; i++) {
        final page = await api.getMemories(widget.household.id, skip: memories.length);
        memories.addAll(page.memories);
        hasMore = page.hasMore;
      }
      return _Album(details, MemoryPage(memories: memories, hasMore: hasMore));
    },
  );

  @override
  void dispose() {
    _loader.dispose();
    super.dispose();
  }

  Future<void> _loadMore() async {
    setState(() {
      _pages++;
      _loadingMore = true;
    });
    await _loader.load();
    if (mounted) setState(() => _loadingMore = false);
  }

  Future<void> _add() async {
    await Navigator.of(context)
        .push<void>(MaterialPageRoute(builder: (_) => NewMemoryScreen(household: widget.household)));
    if (mounted) await _loader.load();
  }

  Future<void> _open(WallPost memory, HouseholdDetails details) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => MemoryScreen(household: widget.household, memory: memory, details: details),
      ),
    );
    if (changed == true && mounted) await _loader.load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('Memórias'.tr)),
    floatingActionButton: FloatingActionButton.extended(
      onPressed: _add,
      icon: const Icon(Icons.add_photo_alternate_rounded),
      label: Text('Juntar memória'.tr),
    ),
    body: LiveLoaderView(loader: _loader, builder: _content),
  );

  Widget _content(BuildContext context, _Album album) {
    if (album.page.memories.isEmpty) {
      return StateView(
        icon: Icons.photo_album_rounded,
        illustration: KubicoIllustration.house,
        title: 'O álbum da família começa aqui'.tr,
        message:
            'Junta fotografias antigas com o dia em que aconteceram. As do mural entram sozinhas, e no Hoje voltam a '
                    'aparecer um mês, seis meses e cada ano depois.'
                .tr,
      );
    }
    final months = <DateTime, List<WallPost>>{};
    for (final m in album.page.memories) {
      final day = m.memoryDate ?? m.createdAt.toLocal();
      (months[DateTime(day.year, day.month)] ??= []).add(m);
    }
    final padding = readablePadding(context, bottom: 0);
    return RefreshIndicator(
      onRefresh: _loader.load,
      child: CustomScrollView(
        slivers: [
          for (final MapEntry(key: month, value: memories) in months.entries) ...[
            SliverPadding(
              padding: EdgeInsets.only(left: padding.left, right: padding.right),
              sliver: SliverToBoxAdapter(child: SectionHeader(formatMonthYear(month))),
            ),
            SliverPadding(
              padding: EdgeInsets.only(left: padding.left, right: padding.right, bottom: KubicoSpace.s8),
              sliver: SliverGrid.builder(
                gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: hasLargeText(context) ? 360 : 180,
                  mainAxisSpacing: KubicoSpace.s8,
                  crossAxisSpacing: KubicoSpace.s8,
                ),
                itemCount: memories.length,
                itemBuilder: (context, i) => _Tile(
                  key: ValueKey(memories[i].id),
                  memory: memories[i],
                  householdId: widget.household.id,
                  onTap: () => _open(memories[i], album.details),
                ),
              ),
            ),
          ],
          SliverToBoxAdapter(
            child: Padding(
              // Espaço para o botão "Juntar memória" não tapar as últimas.
              padding: const EdgeInsets.only(bottom: 96),
              child: album.page.hasMore
                  ? Center(
                      child: TextButton.icon(
                        onPressed: _loadingMore ? null : _loadMore,
                        icon: const Icon(Icons.expand_more_rounded),
                        label: Text('Ver memórias mais antigas'.tr),
                      ),
                    )
                  : null,
            ),
          ),
        ],
      ),
    );
  }
}

/// Uma memória no álbum: a fotografia (ou o texto), com o dia.
class _Tile extends StatelessWidget {
  const _Tile({required this.memory, required this.householdId, required this.onTap, super.key});

  final WallPost memory;
  final String householdId;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final day = memory.memoryDate ?? memory.createdAt.toLocal();
    final text = memory.text;
    return Semantics(
      button: true,
      label: [formatDayMonth(day), text ?? 'Fotografia'.tr].join(', '),
      child: ExcludeSemantics(
        child: Material(
          color: theme.colorScheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(KubicoRadius.field),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: memory.hasPhoto
                      ? LayoutBuilder(
                          builder: (context, box) => WallPhotoImage(
                            householdId: householdId,
                            postId: memory.id,
                            width: box.maxWidth,
                            height: box.maxHeight,
                          ),
                        )
                      : Padding(
                          padding: const EdgeInsets.all(KubicoSpace.s12),
                          child: Text(text ?? '', overflow: TextOverflow.fade, style: theme.textTheme.bodyMedium),
                        ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: KubicoSpace.s8, vertical: KubicoSpace.s4),
                  child: Text(
                    formatDayMonth(day),
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Uma memória por inteiro, com as reações. Fecha-se com true quando alguma coisa mudou.
class MemoryScreen extends StatefulWidget {
  const MemoryScreen({required this.household, required this.memory, required this.details, super.key});

  final HouseholdSummary household;
  final WallPost memory;
  final HouseholdDetails details;

  @override
  State<MemoryScreen> createState() => _MemoryScreenState();
}

class _MemoryScreenState extends State<MemoryScreen> {
  late WallPost _memory = widget.memory;
  var _changed = false;

  ApiClient get _api => context.read<ApiClient>();

  Future<void> _react(String? me) async {
    final chosen = await chooseReaction(context, _memory.reactionOf(me));
    if (chosen == null || me == null || !mounted) return;
    final emoji = chosen.isEmpty ? null : chosen;
    try {
      await _api.reactToWallPost(widget.household.id, _memory.id, emoji);
      if (!mounted) return;
      setState(() {
        _changed = true;
        _memory = _memory.withReaction(me, emoji);
      });
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _delete() async {
    final ok = await confirmAction(
      context,
      'Apagar esta memória?'.tr,
      (_memory.isMemory
              ? 'Sai do álbum para toda a casa, com a fotografia e as reações. Não se pode desfazer.'
              : 'Está também no mural: sai dos dois para toda a casa, com a fotografia e as reações. Não se pode desfazer.')
          .tr,
      'Apagar'.tr,
    );
    if (!ok || !mounted) return;
    try {
      await _api.deleteWallPost(widget.household.id, _memory.id);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final me = context.watch<SessionController>().user?.id;
    final author = widget.details.member(_memory.authorUserId);
    final day = _memory.memoryDate ?? _memory.createdAt.toLocal();
    final canDelete = widget.household.role.canManageContent || _memory.authorUserId == me;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.pop(context, _changed);
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(formatFullDate(day)),
          actions: [
            if (canDelete)
              IconButton(tooltip: 'Apagar'.tr, icon: const Icon(Icons.delete_outline_rounded), onPressed: _delete),
          ],
        ),
        body: ListView(
          padding: readablePadding(context),
          children: [
            if (_memory.hasPhoto)
              ClipRRect(
                borderRadius: BorderRadius.circular(KubicoRadius.lg),
                child: WallPhotoImage(householdId: widget.household.id, postId: _memory.id),
              ),
            if (_memory.text case final text?)
              Padding(
                padding: const EdgeInsets.only(top: KubicoSpace.s16),
                child: Text(text, style: theme.textTheme.bodyLarge),
              ),
            const SizedBox(height: KubicoSpace.s12),
            Text(
              'Juntada por ${author?.displayName ?? 'Antigo membro'.tr}'.tr,
              style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: KubicoSpace.s12),
            ReactionsRow(post: _memory, me: me, onReact: () => _react(me)),
          ],
        ),
      ),
    );
  }
}

/// Juntar uma memória antiga: uma fotografia e/ou um texto, e o dia em que aconteceu.
class NewMemoryScreen extends StatefulWidget {
  const NewMemoryScreen({required this.household, super.key});

  final HouseholdSummary household;

  @override
  State<NewMemoryScreen> createState() => _NewMemoryScreenState();
}

class _NewMemoryScreenState extends State<NewMemoryScreen> {
  final _text = TextEditingController();
  PickedPhoto? _photo;
  DateTime? _day;
  var _saving = false;

  /// O id da memória por gravar: repetir depois de uma falha não a duplica.
  var _id = newItemId();

  bool get _canSave => !_saving && _day != null && (_photo != null || _text.text.trim().isNotEmpty);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _pickPhoto() async {
    final photo = await pickChorePhoto(context, prompt: 'Uma fotografia para o álbum da família.'.tr);
    if (photo != null && mounted) setState(() => _photo = photo);
  }

  Future<void> _pickDay() async {
    final now = clock.now();
    final today = DateTime(now.year, now.month, now.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: _day ?? today,
      firstDate: DateTime(1900),
      lastDate: today,
      // Para uma data de há muitos anos, escolhe-se primeiro o ano.
      initialDatePickerMode: _day == null ? DatePickerMode.year : DatePickerMode.day,
    );
    if (picked != null && mounted) setState(() => _day = picked);
  }

  Future<void> _save({required bool another}) async {
    setState(() => _saving = true);
    final text = _text.text.trim();
    try {
      await context.read<ApiClient>().postToWall(
        widget.household.id,
        id: _id,
        text: text.isEmpty ? null : text,
        photo: _photo,
        happenedOn: _day,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Memória guardada no álbum.'.tr)));
      if (!another) return Navigator.pop(context);
      // O dia fica: quem junta várias costuma juntar as do mesmo dia.
      _text.clear();
      setState(() {
        _photo = null;
        _id = newItemId();
      });
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final day = _day;
    return Scaffold(
      appBar: AppBar(title: Text('Juntar memória'.tr)),
      body: ListView(
        padding: readablePadding(context),
        children: [
          if (_photo case final photo?) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(KubicoRadius.lg),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 320),
                child: Image.memory(
                  photo.bytes,
                  fit: BoxFit.cover,
                  width: double.infinity,
                  cacheWidth: 1200,
                  semanticLabel: 'Fotografia'.tr,
                ),
              ),
            ),
            Wrap(
              children: [
                TextButton.icon(
                  onPressed: _saving ? null : _pickPhoto,
                  icon: const Icon(Icons.photo_library_rounded),
                  label: Text('Trocar a fotografia'.tr),
                ),
                TextButton.icon(
                  onPressed: _saving ? null : () => setState(() => _photo = null),
                  icon: const Icon(Icons.close_rounded),
                  label: Text('Tirar a fotografia'.tr),
                ),
              ],
            ),
          ] else
            OutlinedButton.icon(
              onPressed: _saving ? null : _pickPhoto,
              icon: const Icon(Icons.add_photo_alternate_rounded),
              label: Text('Juntar uma fotografia'.tr),
            ),
          const SizedBox(height: KubicoSpace.s16),
          Card(
            margin: EdgeInsets.zero,
            child: ListTile(
              leading: const Icon(Icons.event_rounded),
              title: Text('Quando aconteceu?'.tr),
              subtitle: Text(day == null ? 'Escolhe o dia'.tr : formatFullDate(day)),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: _saving ? null : _pickDay,
            ),
          ),
          const SizedBox(height: KubicoSpace.s16),
          TextField(
            controller: _text,
            minLines: 2,
            maxLines: 6,
            maxLength: 1000,
            buildCounter: quietCounter,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(
              labelText: 'O que aconteceu?'.tr,
              helperText: 'Com uma fotografia, é opcional.'.tr,
              helperMaxLines: 2,
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: KubicoSpace.s8),
          FilledButton(onPressed: _canSave ? () => _save(another: false) : null, child: Text('Guardar no álbum'.tr)),
          const SizedBox(height: KubicoSpace.s8),
          TextButton(onPressed: _canSave ? () => _save(another: true) : null, child: Text('Guardar e juntar outra'.tr)),
        ],
      ),
    );
  }
}
