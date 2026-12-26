import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../l10n/strings.dart';
import '../realtime/household_realtime.dart';
import '../realtime/live_loader.dart';
import '../shopping/shopping_repository.dart' show newItemId;
import 'calendar_privacy.dart';
import 'dates_pt.dart';
import 'design/components.dart';
import 'theme.dart';

/// Os calendários de fora: a escola, o clube ou o trabalho, seguidos pelo endereço. Só para ver.
class OutsideCalendarsScreen extends StatefulWidget {
  const OutsideCalendarsScreen({super.key, required this.household});

  final HouseholdSummary household;

  @override
  State<OutsideCalendarsScreen> createState() => _OutsideCalendarsScreenState();
}

class _OutsideCalendarsScreenState extends State<OutsideCalendarsScreen> {
  late final LiveLoader<(HouseholdDetails, List<OutsideCalendar>)> _loader = LiveLoader(
    realtime: context.read<HouseholdRealtime>(),
    when: (event) => event is CalendarChanged || event is MembersChanged,
    fetch: () {
      final api = context.read<ApiClient>();
      return (api.getHousehold(_householdId), api.getOutsideCalendars(_householdId)).wait;
    },
  );
  String? _reading;

  String get _householdId => widget.household.id;

  bool get _canAdd =>
      widget.household.role != HouseholdRole.child && widget.household.accessTo(HouseholdModule.calendar).canManage;

  @override
  void dispose() {
    _loader.dispose();
    super.dispose();
  }

  Future<void> _edit(HouseholdDetails details, [OutsideCalendar? calendar]) async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _CalendarSheet(household: widget.household, details: details, calendar: calendar),
    );
    if (saved == true && mounted) await _loader.load();
  }

  Future<void> _refresh(OutsideCalendar calendar) async {
    setState(() => _reading = calendar.id);
    try {
      await context.read<ApiClient>().refreshOutsideCalendar(_householdId, calendar.id);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('«${calendar.name}» está em dia.'.tr)));
      }
    } catch (e) {
      if (mounted) showError(context, e);
    }
    if (!mounted) return;
    setState(() => _reading = null);
    await _loader.load();
  }

  Future<void> _delete(OutsideCalendar calendar) async {
    final sure = await confirmAction(
      context,
      'Tirar «${calendar.name}»?'.tr,
      'O que vinha dele deixa de aparecer no calendário. Lá fora não muda nada.'.tr,
      'Tirar'.tr,
    );
    if (!sure || !mounted) return;
    try {
      await context.read<ApiClient>().deleteOutsideCalendar(_householdId, calendar.id);
      await _loader.load();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('Calendários de fora'.tr)),
    floatingActionButton: _canAdd
        ? ListenableBuilder(
            listenable: _loader,
            builder: (context, _) => switch (_loader.data) {
              (final details, _) => FloatingActionButton.extended(
                onPressed: () => _edit(details),
                icon: const Icon(Icons.add_rounded),
                label: Text('Juntar calendário'.tr),
              ),
              null => const SizedBox.shrink(),
            },
          )
        : null,
    body: LiveLoaderView(
      loader: _loader,
      builder: (context, data) {
        final (details, calendars) = data;
        return RefreshIndicator(
          onRefresh: _loader.load,
          child: ListView(
            padding: readablePadding(context, bottom: 96),
            children: [
              if (calendars.isEmpty)
                StateView(
                  icon: Icons.event_repeat_rounded,
                  title: 'Ainda não há nenhum'.tr,
                  message: 'A escola, o clube ou o trabalho dão um endereço para subscrever o calendário (acaba em .ics). Cola-o aqui e o que lá está aparece no da casa.'
                      .tr,
                  inList: true,
                )
              else
                Text('São só para ver: mudam-se lá, e aqui leem-se de 3 em 3 horas.'.tr),
              for (final c in calendars) _tile(details, c),
            ],
          ),
        );
      },
    ),
  );

  Widget _tile(HouseholdDetails details, OutsideCalendar calendar) {
    final warning = context.kubico.warning;
    final who = details.member(calendar.memberUserId);
    String at(DateTime d) => '${formatDayMonthShort(d)} ${formatTime(d)}';
    return ListTile(
      key: ValueKey(calendar.id),
      contentPadding: EdgeInsets.zero,
      leading: who == null
          ? const Icon(Icons.groups_rounded, size: 32)
          : ExcludeSemantics(
              child: MemberAvatar(name: who.displayName, color: who.color, emoji: who.avatar, photo: who.photo),
            ),
      title: Text(calendar.name),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            [
              who?.displayName ?? 'Da casa toda'.tr,
              if (calendar.visibility != EventVisibility.household) calendar.visibility.label,
              if (calendar.readAt case final read? when calendar.failingSince == null) 'lido ${at(read)}'.tr,
            ].join(' · '),
          ),
          if (calendar.failingSince case final since?)
            Text(
              'Não se consegue ler desde ${at(since)}. O que está no calendário pode já ter mudado.'.tr,
              style: TextStyle(color: warning),
            ),
          if (calendar.unsupported > 0)
            Text(
              calendar.unsupported == 1
                  ? 'Um evento repete-se de uma forma que o Kubico não sabe mostrar: só aparece o primeiro dia.'.tr
                  : '${calendar.unsupported} eventos repetem-se de uma forma que o Kubico não sabe mostrar: só aparece o primeiro dia.'
                        .tr,
              style: TextStyle(color: warning),
            ),
        ],
      ),
      trailing: !calendar.canEdit
          ? null
          : _reading == calendar.id
          ? const SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 2))
          : PopupMenuButton<VoidCallback>(
              tooltip: 'Opções de ${calendar.name}'.tr,
              onSelected: (run) => run(),
              itemBuilder: (_) => [
                PopupMenuItem(value: () => _refresh(calendar), child: Text('Ler agora'.tr)),
                PopupMenuItem(value: () => _edit(details, calendar), child: Text('Mudar'.tr)),
                PopupMenuItem(value: () => _delete(calendar), child: Text('Tirar'.tr)),
              ],
            ),
      onTap: calendar.canEdit ? () => _edit(details, calendar) : null,
    );
  }
}

class _CalendarSheet extends StatefulWidget {
  const _CalendarSheet({required this.household, required this.details, this.calendar});

  final HouseholdSummary household;
  final HouseholdDetails details;
  final OutsideCalendar? calendar;

  @override
  State<_CalendarSheet> createState() => _CalendarSheetState();
}

class _CalendarSheetState extends State<_CalendarSheet> {
  final _id = newItemId();
  late final _name = TextEditingController(text: widget.calendar?.name ?? '');
  final _url = TextEditingController();
  late String? _member = widget.calendar?.memberUserId;
  late var _visibility = widget.calendar?.visibility ?? EventVisibility.household;
  String? _error;
  var _busy = false;

  bool get _isNew => widget.calendar == null;
  bool get _ready => !_busy && _name.text.trim().isNotEmpty && (!_isNew || _url.text.trim().isNotEmpty);

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final url = _url.text.trim();
    try {
      await context.read<ApiClient>().saveOutsideCalendar(
        widget.household.id,
        id: widget.calendar?.id ?? _id,
        isNew: _isNew,
        name: _name.text.trim(),
        url: url.isEmpty ? null : url,
        memberUserId: _visibility == EventVisibility.household ? _member : null,
        visibility: _visibility,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      // O erro fica à vista aqui: uma SnackBar ficava por trás da folha.
      if (mounted) {
        setState(() {
          _busy = false;
          _error = errorText(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(KubicoSpace.s16, 0, KubicoSpace.s16, KubicoSpace.s16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_isNew ? 'Juntar calendário'.tr : 'Mudar calendário'.tr, style: theme.textTheme.titleLarge),
              const SizedBox(height: KubicoSpace.s16),
              TextField(
                controller: _name,
                autofocus: _isNew,
                maxLength: 60,
                buildCounter: quietCounter,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(labelText: 'Nome (por exemplo, Escola)'.tr),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: KubicoSpace.s12),
              TextField(
                controller: _url,
                keyboardType: TextInputType.url,
                autocorrect: false,
                maxLength: 2000,
                buildCounter: quietCounter,
                decoration: InputDecoration(
                  labelText: 'Endereço do calendário'.tr,
                  hintText: 'https://…/calendario.ics',
                  helperText: _isNew
                      ? 'No Google Calendar chama-se «endereço secreto em formato iCal»; no Outlook, «publicar calendário».'
                            .tr
                      : 'Deixa vazio para ficar com o mesmo.'.tr,
                  helperMaxLines: 4,
                  errorText: _error,
                  errorMaxLines: 4,
                ),
                onChanged: (_) => setState(() => _error = null),
              ),
              const SizedBox(height: KubicoSpace.s12),
              if (_visibility == EventVisibility.household && widget.details.members.length > 1) ...[
                DropdownButtonFormField<String?>(
                  isExpanded: true,
                  initialValue: _member,
                  decoration: InputDecoration(labelText: 'De quem é?'.tr),
                  items: [
                    DropdownMenuItem(child: Text('Da casa toda'.tr)),
                    for (final m in widget.details.members)
                      DropdownMenuItem(
                        value: m.userId,
                        child: Text(m.displayName, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (id) => setState(() => _member = id),
                ),
                const SizedBox(height: KubicoSpace.s12),
              ],
              if ((_isNew || widget.calendar!.canHide) && widget.details.members.length > 1) ...[
                VisibilityField(value: _visibility, onChanged: (v) => setState(() => _visibility = v)),
                const SizedBox(height: KubicoSpace.s12),
              ],
              Text(
                'Não conta para os conflitos nem para o tempo livre. O endereço fica guardado cifrado.'.tr,
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: KubicoSpace.s16),
              FilledButton(
                onPressed: _ready ? _save : null,
                child: Text(
                  _busy
                      ? 'A ler o calendário…'.tr
                      : _isNew
                      ? 'Juntar'.tr
                      : 'Guardar'.tr,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
