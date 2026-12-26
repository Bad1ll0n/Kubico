import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../l10n/strings.dart';
import '../offline/chore_queue.dart';
import '../realtime/household_realtime.dart';
import '../realtime/live_loader.dart';
import '../session/session_controller.dart';
import '../shopping/shopping_repository.dart' show newItemId;
import 'calendar_privacy.dart' show eventTitle;
import 'chores_view.dart' show describeChoreDue;
import 'complete_chore.dart';
import 'dates_pt.dart';
import 'deferred.dart';
import 'design/components.dart';
import 'design/house.dart';
import 'care_screen.dart' deferred as care;
import 'care_words.dart';
import 'health_screen.dart' deferred as health;
import 'meeting_screen.dart' deferred as meeting;
import 'memories_screen.dart' deferred as memories;
import 'meter_words.dart';
import 'meters_screen.dart' deferred as meters;
import 'pantry_screen.dart' deferred as pantry;
import 'pantry_words.dart';
import 'payment_amounts.dart';
import 'payments_view.dart' show describeDue, paymentIcon;
import 'pet_words.dart';
import 'pets_screen.dart' deferred as pets;
import 'poll_card.dart';
import 'polls_screen.dart' deferred as polls;
import 'quick_add.dart';
import 'room_status.dart';
import 'school_screen.dart' deferred as school;
import 'theme.dart';
import 'wall_parts.dart';
import 'wall_screen.dart' deferred as wall;

/// O meu dia, num só ecrã (é o ecrã inicial): quem está em casa, os meus pontos, a minha agenda e as minhas tarefas
/// (com as que são de qualquer pessoa), as compras por fazer e o que está à espera de aprovação. O que é dos outros
/// fica em "O resto da casa", recolhido. O botão "Juntar" cria um evento, uma tarefa, um artigo ou uma despesa. Cada bloco só aparece a
/// quem tem acesso a essa área. Os blocos levam à área ([onOpen]) para fazer o resto.
class TodayView extends StatefulWidget {
  const TodayView({required this.household, required this.onOpen, super.key});

  final HouseholdSummary household;
  final void Function(HouseholdModule module) onOpen;

  @override
  State<TodayView> createState() => _TodayViewState();
}

class _TodayData {
  _TodayData({
    required this.details,
    required this.absences,
    required this.chores,
    required this.calendar,
    required this.lists,
    required this.rewards,
    this.notes,
    this.payments,
    this.wall,
    this.checkIns,
    this.medications,
    this.savings,
    this.school,
    this.pets,
    this.polls,
    this.memories,
    this.meetingDue = false,
    this.care = const [],
    this.meters = const [],
    this.pantry = const [],
  });

  /// O que está a acabar o prazo na despensa.
  final List<PantryItem> pantry;

  /// As leituras dos contadores que estão na altura de fazer.
  final List<MeterDue> meters;

  final HouseholdDetails details;
  final bool meetingDue;
  final List<CareStay> care;
  final List<MemberAbsence> absences;
  final List<Chore>? chores;
  final CalendarRange? calendar;
  final List<ShoppingList>? lists;
  final RewardsOverview? rewards;

  /// Os recados do quadro da casa (F4-12).
  final List<HouseNote>? notes;

  /// Os pagamentos em atraso e os dos próximos 7 dias (fase 5E).
  final List<DuePayment>? payments;

  /// O mural: os avisos fixados e as mensagens mais recentes.
  final WallPage? wall;

  /// Quem avisou hoje que chegou.
  final List<CheckIn>? checkIns;

  /// As tomas de hoje que são comigo.
  final List<DoseInfo>? medications;

  /// Os meus mealheiros.
  final List<SavingsGoal>? savings;

  /// As aulas de hoje e o que falta fazer para a escola.
  final List<Student>? school;

  /// Os animais que comem a horas ou têm um cuidado para breve.
  final List<Pet>? pets;

  /// As votações abertas e as que fecharam no último dia.
  final List<Poll>? polls;

  /// As memórias deste dia noutros anos.
  final List<WallPost>? memories;
}

class _TodayViewState extends State<TodayView> {
  late final LiveLoader<_TodayData> _loader = LiveLoader(
    realtime: context.read<HouseholdRealtime>(),
    // Tudo o que se mostra aqui pode mudar com os outros eventos.
    when: (event) => event is! ShoppingItemUpserted && event is! ShoppingItemDeleted && event is! NotificationReceived,
    fetch: () async {
      // Um só pedido para tudo (F4-19).
      final bundle = await context.read<ApiClient>().getToday(_household.id);
      return _TodayData(
        details: bundle.details,
        absences: bundle.absences,
        chores: bundle.chores,
        calendar: bundle.calendar,
        lists: bundle.lists,
        rewards: bundle.rewards,
        notes: bundle.notes,
        payments: bundle.payments,
        wall: bundle.wall,
        checkIns: bundle.checkIns,
        medications: bundle.medications,
        savings: bundle.savings,
        school: bundle.school,
        pets: bundle.pets,
        polls: bundle.polls,
        memories: bundle.memories,
        meetingDue: bundle.meetingDue,
        care: bundle.care,
        meters: bundle.meters,
        pantry: bundle.pantry,
      );
    },
  );
  StreamSubscription<void>? _sent;

  HouseholdSummary get _household => widget.household;

  @override
  void initState() {
    super.initState();
    // Uma tarefa feita sem rede chegou ao servidor.
    _sent = maybeChoreQueue(context, listen: false)?.sent.listen((_) => _loader.load());
  }

  @override
  void dispose() {
    _sent?.cancel();
    _loader.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LiveLoaderView(loader: _loader, builder: _content);

  Widget _content(BuildContext context, _TodayData data) {
    final me = context.watch<SessionController>().user;
    // O dia na casa (o telemóvel pode estar noutro fuso).
    final today = data.details.todayAt(clock.now());
    final rooms = _rooms(data, me?.id, today);
    final blocks = <Widget>[
      _Greeting(
        name: data.details.member(me?.id)?.displayName ?? me?.displayName ?? '',
        today: today,
        lit: rooms.where((r) => r.lit).length,
      ),
      HouseView(key: const ValueKey('house'), rooms: rooms),
      _WhoIsHome(details: data.details, absences: data.absences, today: today),
      if (data.care.isNotEmpty) _care(data, me?.id),
      if (data.meetingDue) _meeting(),
      if (data.notes case final notes? when notes.isNotEmpty) _notes(notes),
      if (data.polls case final votes? when votes.isNotEmpty) _polls(data, votes, me?.id),
      if (data.medications case final doses? when doses.isNotEmpty) _medications(data, doses, me?.id),
      if (data.calendar != null) _agenda(data, me?.id, today),
      if (data.chores != null) _chores(data, me?.id, today),
      if (data.payments != null) ?_payments(data, me?.id, today),
      if (data.meters.isNotEmpty) _meters(data.meters, today),
      if (data.pantry.isNotEmpty) _pantry(data.pantry, today),
      if (data.school case final students? when students.isNotEmpty) _school(data, students, me?.id, today),
      if (data.pets case final animals? when animals.isNotEmpty) _pets(data, animals, today),
      if (data.checkIns case final checkIns?) _checkIns(data, checkIns, me?.id),
      if (data.savings case final goals? when goals.isNotEmpty) _savings(goals),
      if (data.memories case final past? when past.isNotEmpty) _memories(data, past, today),
      if (data.wall case final wall?) _wall(data, wall),
      if (data.rewards != null) ?_myPoints(data, me?.id),
      if (data.lists != null) _shopping(data.lists!),
      if (data.rewards != null && _household.accessTo(HouseholdModule.rewards).canManage) ?_waiting(data),
      ?_restOfHouse(data, me?.id, today),
    ];

    final list = RefreshIndicator(
      onRefresh: _loader.load,
      child: LayoutBuilder(
        builder: (context, constraints) {
          // Num ecrã largo, duas colunas: a casa e o resto à esquerda, a agenda e as tarefas à direita.
          final wide = constraints.maxWidth >= 840;
          final padding = EdgeInsets.symmetric(horizontal: wide ? KubicoSpace.s32 : KubicoSpace.s16, vertical: 8);
          if (!wide) {
            return ListView(padding: padding.copyWith(bottom: 96), children: blocks);
          }
          final [greeting, house, who, ...rest] = blocks;
          final day = rest.where((b) => _dayBlocks.contains(b.key));
          final others = rest.where((b) => !day.contains(b));
          return ListView(
            padding: padding.copyWith(bottom: 96),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1280),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      greeting,
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            flex: 5,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [house, who, ...others],
                            ),
                          ),
                          const SizedBox(width: KubicoSpace.s32),
                          Expanded(flex: 6, child: Column(children: [...day])),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
    return Scaffold(
      floatingActionButton: quickAddsFor(_household).isEmpty
          ? null
          : FloatingActionButton.extended(
              onPressed: () => showQuickAdd(
                context,
                household: _household,
                details: data.details,
                onDone: () {
                  if (mounted) _loader.load();
                },
              ),
              icon: const Icon(Icons.add_rounded),
              label: Text('Juntar'.tr),
            ),
      body: list,
    );
  }

  /// Os eventos de hoje que me dizem respeito (participo, levo, vou buscar, ou são da casa toda) ou, com
  /// [mine] a false, os dos outros.
  List<(CalendarOccurrence, CalendarEvent)> _events(_TodayData data, String? me, DateTime today, {required bool mine}) {
    final calendar = data.calendar;
    if (calendar == null) return const [];
    return [
      for (final o in calendar.on(today))
        if (calendar.events[o.eventId] case final event? when (event.isForWholeHouse || event.concerns(me)) == mine)
          (o, event),
    ]..sort((a, b) {
      if (a.$1.isAllDay != b.$1.isAllDay) return a.$1.isAllDay ? -1 : 1;
      return (a.$1.startsAt ?? a.$1.startDate!).compareTo(b.$1.startsAt ?? b.$1.startDate!);
    });
  }

  /// O dia, na coluna da direita dos ecrãs largos.
  static const _dayBlocks = [ValueKey('agenda'), ValueKey('chores'), ValueKey('payments')];

  /// As divisões da casa que esta pessoa pode ver: acesas quando há alguma coisa à espera dela.
  List<HouseRoom> _rooms(_TodayData data, String? me, DateTime today) {
    HouseRoom room(HouseRoomKind kind, String title, RoomState state, VoidCallback onTap) =>
        HouseRoom(kind: kind, title: title, status: state.text, lit: state.lit, onTap: onTap);
    VoidCallback open(HouseholdModule module) =>
        () => widget.onOpen(module);
    final queued = maybeChoreQueue(context)?.pendingIn(_household.id) ?? const <String>{};

    final rooms = [
      if (data.chores case final chores?)
        room(
          HouseRoomKind.chores,
          'Tarefas'.tr,
          RoomStatus.chores(chores, me: me, today: today, queued: queued),
          open(HouseholdModule.chores),
        ),
      if (data.wall case final wall?)
        room(HouseRoomKind.wall, 'Mural'.tr, _wallState(data, wall, me, today), _openWall),
      if (data.lists case final lists?)
        room(HouseRoomKind.shopping, 'Compras'.tr, RoomStatus.shopping(lists), open(HouseholdModule.shopping)),
      if (data.payments case final due?)
        room(
          HouseRoomKind.money,
          'Contas'.tr,
          RoomStatus.money(due, me: me, today: today),
          open(HouseholdModule.expenses),
        )
      else if (data.rewards case final rewards?)
        room(HouseRoomKind.rewards, 'Prémios'.tr, RoomStatus.rewards(rewards, me: me), open(HouseholdModule.rewards)),
    ];
    // Com um número ímpar de divisões, o calendário completa o andar.
    if (data.calendar case final calendar? when rooms.length.isOdd) {
      rooms.add(
        room(
          HouseRoomKind.calendar,
          'Calendário'.tr,
          RoomStatus.calendar(calendar, me: me, today: today),
          open(HouseholdModule.calendar),
        ),
      );
    }
    return rooms;
  }

  /// No mural acendem a luz os avisos fixados e o que os outros escreveram hoje.
  RoomState _wallState(_TodayData data, WallPage wall, String? me, DateTime today) {
    final notices = wall.pinned.length;
    final posts = wall.posts.where((p) => p.authorUserId != me && data.details.todayAt(p.createdAt) == today).length;
    return (
      text: switch ((notices, posts)) {
        (0, 0) => 'sossegado'.tr,
        (0, 1) => '1 mensagem hoje'.tr,
        (0, _) => '$posts mensagens hoje'.tr,
        (1, _) => '1 aviso'.tr,
        _ => '$notices avisos'.tr,
      },
      lit: notices + posts > 0,
    );
  }

  /// As boleias que me tocam: as que dou e, para quem participa, quem me leva e quem me vem buscar.
  String? _ride(_TodayData data, CalendarEvent event, String? me) {
    String first(String? id) => data.details.member(id)?.displayName.trim().split(' ').first ?? '';
    final going = event.participantUserIds.contains(me);
    final parts = [
      if (event.dropOffUserId == me && me != null)
        'vais levar'.tr
      else if (going && first(event.dropOffUserId) != '')
        '${first(event.dropOffUserId)} leva-te'.tr,
      if (event.pickUpUserId == me && me != null)
        'vais buscar'.tr
      else if (going && first(event.pickUpUserId) != '')
        '${first(event.pickUpUserId)} vai buscar-te'.tr,
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  Widget _eventLine(_TodayData data, CalendarOccurrence o, CalendarEvent event, String? me) {
    final large = hasLargeText(context);
    return _Line(
      // Com letra grande, a hora vai por baixo do título em vez de lhe tirar a largura.
      leading: large
          ? null
          : SizedBox(
              width: 52,
              child: Text(
                _timeOf(o),
                style: Theme.of(context).textTheme.labelLarge?.copyWith(fontFeatures: tabularFigures),
              ),
            ),
      accent: event.isRedacted
          ? Theme.of(context).colorScheme.outline
          : event.participantUserIds.isEmpty
          ? context.kubico.area(KubicoArea.calendar).color
          : memberColor(context, data.details.member(event.participantUserIds.first)?.color ?? ''),
      title: eventTitle(event, (id) => data.details.member(id)?.displayName),
      subtitle: [if (large) _timeOf(o), ?event.privacyText, ?event.location, ?_ride(data, event, me)].join(' · '),
      trailing: _Avatars([for (final id in event.participantUserIds) ?data.details.member(id)]),
      warning: o.conflictUserIds.isNotEmpty ? 'Há um conflito neste evento.'.tr : null,
    );
  }

  Widget? _myPoints(_TodayData data, String? me) {
    final mine = data.rewards!.pointsOf(me);
    if (mine == null || data.rewards!.rewards.isEmpty) return null;
    // Os pontos são sobretudo das crianças: um adulto só vê o cartão se também já ganhou pontos.
    if (_household.role != HouseholdRole.child && mine.earned == 0) return null;
    // A recompensa mais barata que ainda não chega (ou a mais cara, se já chegam para todas).
    final rewards = [...data.rewards!.rewards]..sort((a, b) => a.cost.compareTo(b.cost));
    final next = rewards.firstWhere((r) => r.cost > mine.available, orElse: () => rewards.last);
    return _PointsCard(points: mine.available, next: next, onTap: () => widget.onOpen(HouseholdModule.rewards));
  }

  Widget _agenda(_TodayData data, String? me, DateTime today) {
    final events = _events(data, me, today, mine: true);
    final holiday = data.calendar!.holidayOn(today);
    final outside = [
      for (final o in data.calendar!.outsideOn(today))
        if (o.userId == null || o.userId == me) o,
    ];
    return _Block(
      key: const ValueKey('agenda'),
      header: SectionHeader(
        'A minha agenda'.tr,
        icon: Icons.calendar_month_rounded,
        color: context.kubico.area(KubicoArea.calendar).color,
        count: events.length + outside.length,
        action: TextButton(onPressed: () => widget.onOpen(HouseholdModule.calendar), child: Text('Ver'.tr)),
      ),
      children: [
        if (holiday != null)
          _Line(
            leading: Icon(Icons.celebration_rounded, color: context.kubico.info),
            title: holiday.name,
            subtitle: 'Feriado'.tr,
          ),
        if (events.isEmpty && outside.isEmpty && holiday == null) _Empty('Nada marcado para ti hoje.'.tr),
        for (final (o, event) in events.take(5)) _eventLine(data, o, event, me),
        if (events.length > 5) _Empty('E mais ${events.length - 5}.'.tr),
        for (final o in outside.take(5))
          _Line(
            leading: _LeadingIcon(Icons.event_repeat_rounded, context.kubico.area(KubicoArea.calendar).color),
            title: o.title,
            subtitle: describeOutside(o),
          ),
      ],
    );
  }

  String _timeOf(CalendarOccurrence o) => o.isAllDay ? 'Dia todo'.tr : formatTime(o.startsAt!.toLocal());

  /// O círculo de uma tarefa: marca-a como feita aqui mesmo. As rotinas e as que pedem foto fazem-se nas Tarefas.
  Widget _choreLeading(_TodayData data, Chore chore, String? me, DateTime today, Color color) {
    final access = _household.accessTo(HouseholdModule.chores);
    if (chore.isRoutine) {
      return _LeadingIcon(
        chore.timeOfDay == ChoreTimeOfDay.evening ? Icons.bedtime_rounded : Icons.wb_sunny_rounded,
        color,
      );
    }
    if (chore.requiresPhoto) return _LeadingIcon(Icons.photo_camera_rounded, color);
    if (!canCompleteChore(chore, access: access, me: me, today: today)) {
      return _LeadingIcon(Icons.task_alt_rounded, color);
    }
    return IconButton(
      tooltip: 'Marcar «${chore.title}» como feita'.tr,
      icon: const WindowPane(),
      onPressed: () => completeChore(
        context,
        household: _household,
        chore: chore,
        details: data.details,
        onChanged: (_) {
          if (mounted) _loader.load();
        },
      ),
    );
  }

  /// As tarefas de hoje e em atraso: as minhas e as de qualquer pessoa ou, com [mine] a false, as dos outros.
  List<Chore> _due(_TodayData data, String? me, DateTime today, {required bool mine}) {
    final queued = maybeChoreQueue(context)?.pendingIn(_household.id) ?? const <String>{};
    return [
      for (final c in data.chores ?? const <Chore>[])
        if (RoomStatus.isDue(c, today: today, queued: queued) &&
            (c.assigneeUserId == null || c.assigneeUserId == me) == mine)
          c,
    ]..sort((a, b) {
      final mineA = a.assigneeUserId == me ? 0 : 1;
      final mineB = b.assigneeUserId == me ? 0 : 1;
      return mineA != mineB ? mineA - mineB : a.dueDate!.compareTo(b.dueDate!);
    });
  }

  Widget _choreLine(_TodayData data, Chore chore, String? me, DateTime today) => _Line(
    leading: _choreLeading(data, chore, me, today, context.kubico.area(KubicoArea.chores).color),
    title: chore.title,
    subtitle: chore.isRoutine ? '${chore.doneSteps.length} de ${chore.steps.length} passos'.tr : null,
    warning: chore.dueDate!.isBefore(today) ? describeChoreDue(chore.dueDate!, today) : null,
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (chore.points > 0) PointsBadge(chore.points),
        if (data.details.member(chore.assigneeUserId) case final m?) ...[
          const SizedBox(width: KubicoSpace.s8),
          MemberAvatar(name: m.displayName, color: m.color, emoji: m.avatar, photo: m.photo, size: 28),
        ],
      ],
    ),
    onTap: () => widget.onOpen(HouseholdModule.chores),
  );

  Widget _chores(_TodayData data, String? me, DateTime today) {
    final due = _due(data, me, today, mine: true);
    return _Block(
      key: const ValueKey('chores'),
      header: SectionHeader(
        'As minhas tarefas'.tr,
        icon: Icons.check_circle_rounded,
        color: context.kubico.area(KubicoArea.chores).color,
        count: due.length,
        action: TextButton(onPressed: () => widget.onOpen(HouseholdModule.chores), child: Text('Ver'.tr)),
      ),
      children: [
        if (due.isEmpty) _Empty('Tudo feito por hoje!'.tr),
        for (final chore in due.take(6)) _choreLine(data, chore, me, today),
        if (due.length > 6) _Empty('E mais ${due.length - 6}.'.tr),
      ],
    );
  }

  /// O que é dos outros, recolhido: o título diz quanto há (e se alguma coisa está em atraso). As crianças veem os
  /// eventos da casa, mas não as tarefas dos irmãos.
  Widget? _restOfHouse(_TodayData data, String? me, DateTime today) {
    final events = _events(data, me, today, mine: false);
    final chores = _household.role == HouseholdRole.child ? const <Chore>[] : _due(data, me, today, mine: false);
    if (events.isEmpty && chores.isEmpty) return null;
    final overdue = chores.where((c) => c.dueDate!.isBefore(today)).length;
    final theme = Theme.of(context);
    return Padding(
      key: const ValueKey('rest'),
      padding: const EdgeInsets.only(top: KubicoSpace.s12),
      child: Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(KubicoRadius.lg)),
        child: ExpansionTile(
          shape: const Border(),
          leading: Icon(Icons.groups_rounded, color: theme.colorScheme.onSurfaceVariant),
          title: Text('O resto da casa'.tr, style: theme.textTheme.titleMedium),
          subtitle: Text(
            [
              if (events.isNotEmpty) events.length == 1 ? '1 evento'.tr : '${events.length} eventos'.tr,
              if (chores.isNotEmpty) chores.length == 1 ? '1 tarefa'.tr : '${chores.length} tarefas'.tr,
              if (overdue > 0) '$overdue em atraso'.tr,
            ].join(' · '),
          ),
          childrenPadding: const EdgeInsets.fromLTRB(KubicoSpace.s16, 0, KubicoSpace.s8, KubicoSpace.s8),
          children: [
            for (final (o, event) in events) _eventLine(data, o, event, me),
            for (final chore in chores) _choreLine(data, chore, me, today),
          ],
        ),
      ),
    );
  }

  /// Os pagamentos que me dizem respeito, em atraso ou nos próximos 7 dias: só aparece se houver algum.
  Widget? _payments(_TodayData data, String? me, DateTime today) {
    // O mais próximo primeiro (os atrasados, que já passaram, ficam no topo).
    final due = [
      for (final p in data.payments!)
        if (p.concerns(me)) p,
    ]..sort((a, b) => a.dueDate.compareTo(b.dueDate));
    if (due.isEmpty) return null;
    final color = context.kubico.area(KubicoArea.money).color;
    final large = hasLargeText(context);
    void open() => widget.onOpen(HouseholdModule.expenses);
    return ValueListenableBuilder(
      key: const ValueKey('payments'),
      valueListenable: PaymentAmounts.hidden,
      builder: (context, _, _) => _Block(
        header: SectionHeader(
          'Pagamentos'.tr,
          icon: Icons.account_balance_wallet_rounded,
          color: color,
          count: due.length,
          action: TextButton(onPressed: open, child: Text('Ver'.tr)),
        ),
        children: [
          for (final p in due.take(3))
            () {
              final late = p.state == DueState.overdue;
              final amount = PaymentAmounts.text(p.amountCents, estimate: p.isEstimate);
              return _Line(
                leading: Icon(p.isPersonal ? Icons.lock_rounded : paymentIcon(p.category), color: color),
                title: p.name,
                subtitle: [if (!late) describeDue(p, today), if (large && amount.isNotEmpty) amount].join(' · '),
                warning: late ? describeDue(p, today) : null,
                trailing: large || amount.isEmpty
                    ? null
                    : Text(
                        amount,
                        style: Theme.of(context).textTheme.labelLarge?.copyWith(fontFeatures: tabularFigures),
                      ),
                onTap: open,
              );
            }(),
          if (due.length > 3) _Empty('E mais ${due.length - 3}.'.tr),
        ],
      ),
    );
  }

  Widget _meters(List<MeterDue> due, DateTime today) {
    final color = context.kubico.area(KubicoArea.money).color;
    void open() => pushDeferred<void>(context, meters.loadLibrary, () => meters.MetersScreen(household: _household));
    return _Block(
      key: const ValueKey('meters'),
      header: SectionHeader(
        'Contadores'.tr,
        icon: Icons.speed_rounded,
        color: color,
        action: TextButton(onPressed: open, child: Text('Ver'.tr)),
      ),
      children: [
        for (final m in due)
          _Line(
            leading: Icon(meterIcon(m.kind), color: color),
            title: m.name,
            subtitle: m.due.isBefore(today) ? null : describeMeterDue(m.due, today),
            warning: m.due.isBefore(today) ? describeMeterDue(m.due, today) : null,
            onTap: open,
          ),
      ],
    );
  }

  /// O que está a passar do prazo, para se gastar a tempo.
  Widget _pantry(List<PantryItem> items, DateTime today) {
    final color = context.kubico.area(KubicoArea.shopping).color;
    void open() => pushDeferred<void>(context, pantry.loadLibrary, () => pantry.PantryScreen(household: _household));
    return _Block(
      key: const ValueKey('pantry'),
      header: SectionHeader(
        'Gastar primeiro'.tr,
        icon: Icons.kitchen_rounded,
        color: color,
        action: TextButton(onPressed: open, child: Text('Ver'.tr)),
      ),
      children: [
        for (final i in items.take(5)) _Line(title: i.name, warning: describeExpiry(i.expiresOn!, today), onTap: open),
        if (items.length > 5) _Line(title: 'E mais ${items.length - 5}'.tr, onTap: open),
      ],
    );
  }

  Widget _shopping(List<ShoppingList> lists) {
    final colors = context.kubico.area(KubicoArea.shopping);
    final pending = lists.where((l) => l.pendingCount > 0).toList();
    return _Block(
      key: const ValueKey('shopping'),
      header: SectionHeader(
        'Compras'.tr,
        icon: Icons.shopping_basket_rounded,
        color: colors.color,
        action: TextButton(onPressed: () => widget.onOpen(HouseholdModule.shopping), child: Text('Ver'.tr)),
      ),
      children: [
        if (pending.isEmpty) _Empty('Não falta comprar nada.'.tr),
        for (final list in pending.take(4))
          _Line(
            leading: Icon(Icons.shopping_cart_rounded, color: colors.color),
            title: list.name,
            subtitle: list.pendingCount == 1 ? '1 por comprar'.tr : '${list.pendingCount} por comprar'.tr,
            trailing: SizedBox(
              width: 56,
              child: LinearProgressIndicator(
                value: list.itemCount == 0 ? 0 : list.checkedCount / list.itemCount,
                color: colors.color,
                minHeight: 6,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
            onTap: () => widget.onOpen(HouseholdModule.shopping),
          ),
      ],
    );
  }

  /// "Cheguei bem": quem já avisou hoje, o botão para avisar e o pedido a alguém para avisar.
  Widget _checkIns(_TodayData data, List<CheckIn> checkIns, String? me) {
    final colors = context.kubico.area(KubicoArea.today);
    final others = data.details.members.where((m) => m.userId != me).toList();
    return _Block(
      key: const ValueKey('checkins'),
      header: SectionHeader('Cheguei bem'.tr, icon: Icons.where_to_vote_rounded, color: colors.color),
      children: [
        for (final c in checkIns)
          _Line(
            leading: switch (data.details.member(c.userId)) {
              final m? => MemberAvatar(name: m.displayName, color: m.color, emoji: m.avatar, photo: m.photo, size: 32),
              null => const Icon(Icons.person_rounded),
            },
            title: c.userId == me ? c.arrivedMine : '${data.details.member(c.userId)?.displayName ?? ''} ${c.arrived}',
            subtitle: formatTime(c.at.toLocal()),
          ),
        if (checkIns.isEmpty) _Empty('Ninguém avisou ainda hoje.'.tr),
        Padding(
          padding: const EdgeInsets.only(top: KubicoSpace.s8, right: KubicoSpace.s8),
          // Lado a lado quando cabem; com letra grande, um por baixo do outro.
          child: Wrap(
            spacing: KubicoSpace.s8,
            runSpacing: KubicoSpace.s8,
            children: [
              FilledButton.tonalIcon(
                onPressed: _checkIn,
                icon: const Icon(Icons.where_to_vote_rounded),
                label: Text('Cheguei bem'.tr),
              ),
              if (others.isNotEmpty)
                TextButton.icon(
                  onPressed: () => _askToCheckIn(others),
                  icon: const Icon(Icons.notifications_active_rounded),
                  label: Text('Pedir aviso'.tr),
                ),
            ],
          ),
        ),
      ],
    );
  }

  /// Os medicamentos de hoje (os meus e, para os adultos, os das crianças), com "Tomei".
  Widget _medications(_TodayData data, List<DoseInfo> doses, String? me) {
    final colors = context.kubico.area(KubicoArea.today);
    final missing = doses.where((d) => !d.taken).length;
    return _Block(
      key: const ValueKey('medications'),
      header: SectionHeader(
        'Medicamentos de hoje'.tr,
        icon: Icons.medication_rounded,
        color: colors.color,
        count: missing == 0 ? null : missing,
        action: TextButton(onPressed: _openHealth, child: Text('Ver'.tr)),
      ),
      children: [
        for (final d in doses)
          _Line(
            leading: d.userId == me
                ? null
                : switch (data.details.member(d.userId)) {
                    final m? => MemberAvatar(
                      name: m.displayName,
                      color: m.color,
                      emoji: m.avatar,
                      photo: m.photo,
                      size: 32,
                    ),
                    null => null,
                  },
            title: d.userId == me ? d.label : '${data.details.member(d.userId)?.displayName ?? ''}: ${d.label}',
            subtitle: d.taken ? 'Tomado às ${formatTime(d.takenAt!.toLocal())}'.tr : 'Às ${d.time}'.tr,
            trailing: WindowCheckTheme(
              child: Transform.scale(
                scale: WindowCheckTheme.scale,
                child: Checkbox(
                  value: d.taken,
                  semanticLabel: 'Já tomou ${d.label} das ${d.time}'.tr,
                  onChanged: (taken) => _markDose(d, taken ?? false),
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// A escola: as aulas de hoje e o que falta fazer nos próximos dias, com o círculo para marcar.
  Widget _school(_TodayData data, List<Student> students, String? me, DateTime today) {
    final colors = context.kubico.area(KubicoArea.today);
    final count = students.fold(0, (sum, s) => sum + s.work.length);
    // Um adulto vê de quem é cada coisa; uma criança só vê as suas.
    Widget? avatar(Student s) => s.userId == me
        ? null
        : switch (data.details.member(s.userId)) {
            final m? => MemberAvatar(name: m.displayName, color: m.color, emoji: m.avatar, photo: m.photo, size: 32),
            null => null,
          };
    return _Block(
      key: const ValueKey('school'),
      header: SectionHeader(
        'Escola'.tr,
        icon: Icons.school_rounded,
        color: colors.color,
        count: count == 0 ? null : count,
        action: TextButton(
          onPressed: () =>
              pushDeferred<void>(context, school.loadLibrary, () => school.SchoolScreen(household: _household)),
          child: Text('Ver'.tr),
        ),
      ),
      children: [
        for (final s in students) ...[
          if (s.lessons.isNotEmpty)
            _Line(
              leading: avatar(s) ?? const Icon(Icons.schedule_rounded),
              title: 'Aulas das ${s.lessons.first.start} às ${s.lessons.last.end}'.tr,
              subtitle: s.lessons.map((l) => l.subject).join(' · '),
            ),
          for (final w in s.work)
            _Line(
              leading: avatar(s) ?? Icon(w.kind.icon),
              title: w.label,
              subtitle: '${w.kind.label} · ${describeSchoolDue(w.dueDate, today)}',
              trailing: WindowCheckTheme(
                child: Transform.scale(
                  scale: WindowCheckTheme.scale,
                  child: Checkbox(
                    value: w.done,
                    semanticLabel: 'Feito: ${w.label}'.tr,
                    onChanged: (done) => _markSchoolWork(w, done ?? false),
                  ),
                ),
              ),
            ),
        ],
      ],
    );
  }

  /// A reunião da semana, no dia marcado e até se fazer.
  /// Quem fica com as crianças hoje ou amanhã: tocar abre a folha.
  Widget _care(_TodayData data, String? me) => _Block(
    key: const ValueKey('care'),
    header: SectionHeader(
      'Fica com as crianças'.tr,
      icon: Icons.child_care_rounded,
      color: context.kubico.area(KubicoArea.today).color,
      action: TextButton(
        onPressed: () => pushDeferred<void>(context, care.loadLibrary, () => care.CareScreen(household: _household)),
        child: Text('Ver'.tr),
      ),
    ),
    children: [
      for (final s in data.care)
        _Line(
          leading: _LeadingIcon(Icons.description_rounded, context.kubico.area(KubicoArea.today).color),
          title: s.caregiverUserId == me
              ? 'Ficas com: ${_childrenOf(data, s)}'.tr
              : '${s.caregiverName} fica com: ${_childrenOf(data, s)}'.tr,
          subtitle: '${describeStay(s)} · ${'ver a folha'.tr}',
          onTap: () => pushDeferred<void>(
            context,
            care.loadLibrary,
            () => care.CareSheetScreen(household: _household, stayId: s.id),
          ),
        ),
    ],
  );

  static String _childrenOf(_TodayData data, CareStay stay) =>
      joinNames([for (final id in stay.childIds) ?data.details.member(id)?.displayName]);

  Widget _meeting() {
    Future<void> open() async {
      await pushDeferred<void>(context, meeting.loadLibrary, () => meeting.MeetingScreen(household: _household));
      if (mounted) await _loader.load();
    }

    return _Block(
      key: const ValueKey('meeting'),
      header: SectionHeader(
        'Reunião da semana'.tr,
        icon: Icons.handshake_rounded,
        color: context.kubico.area(KubicoArea.today).color,
        action: TextButton(onPressed: open, child: Text('Começar'.tr)),
      ),
      children: [_Line(title: 'Cinco minutos para combinar a semana que vem.'.tr, onTap: open)],
    );
  }

  /// As votações: vota-se ali mesmo.
  Widget _polls(_TodayData data, List<Poll> votes, String? me) => _Block(
    key: const ValueKey('polls'),
    header: SectionHeader(
      'Votações'.tr,
      icon: Icons.how_to_vote_rounded,
      color: context.kubico.area(KubicoArea.today).color,
      action: TextButton(
        onPressed: () => pushDeferred<void>(context, polls.loadLibrary, () => polls.PollsScreen(household: _household)),
        child: Text('Ver'.tr),
      ),
    ),
    children: [
      for (final p in votes)
        Padding(
          key: ValueKey(p.id),
          padding: const EdgeInsets.only(right: KubicoSpace.s8, bottom: KubicoSpace.s12),
          child: PollView(
            poll: p,
            householdId: _household.id,
            details: data.details,
            me: me,
            onChanged: () async {
              if (mounted) await _loader.load();
            },
          ),
        ),
    ],
  );

  /// "Neste dia": as fotografias e memórias de há um mês, seis meses e dos outros anos.
  Widget _memories(_TodayData data, List<WallPost> past, DateTime today) {
    final theme = Theme.of(context);
    return _Block(
      key: const ValueKey('memories'),
      header: SectionHeader(
        'Neste dia'.tr,
        icon: Icons.photo_album_rounded,
        color: context.kubico.area(KubicoArea.today).color,
        action: TextButton(
          onPressed: () =>
              pushDeferred<void>(context, memories.loadLibrary, () => memories.MemoriesScreen(household: _household)),
          child: Text('Ver'.tr),
        ),
      ),
      children: [
        for (final m in past.take(3))
          Padding(
            key: ValueKey(m.id),
            padding: const EdgeInsets.only(right: KubicoSpace.s8, bottom: KubicoSpace.s12),
            child: InkWell(
              borderRadius: BorderRadius.circular(KubicoRadius.field),
              onTap: () => pushDeferred<void>(
                context,
                memories.loadLibrary,
                () => memories.MemoryScreen(household: _household, memory: m, details: data.details),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(describeMemoryAge(m.memoryDate ?? m.createdAt, today), style: theme.textTheme.titleSmall),
                  if (m.hasPhoto)
                    Padding(
                      padding: const EdgeInsets.only(top: KubicoSpace.s8),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(KubicoRadius.field),
                        child: WallPhotoImage(householdId: _household.id, postId: m.id, height: 200),
                      ),
                    ),
                  if (m.text case final text?)
                    Padding(
                      padding: const EdgeInsets.only(top: KubicoSpace.s4),
                      child: Text(text, maxLines: 3, overflow: TextOverflow.ellipsis),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  /// Os animais: se já comeram hoje (com um toque) e os cuidados desta semana ou em atraso.
  Widget _pets(_TodayData data, List<Pet> animals, DateTime today) {
    final colors = context.kubico.area(KubicoArea.today);
    void open() => pushDeferred<void>(context, pets.loadLibrary, () => pets.PetsScreen(household: _household));
    String fed(Pet p) {
      if (p.meals.isEmpty) return 'Ainda não comeu hoje.'.tr;
      final last = p.meals.reduce((a, b) => b.at.isAfter(a.at) ? b : a);
      final who = data.details.member(last.userId)?.displayName;
      return [
        p.mealsPerDay == 1 ? 'Já comeu'.tr : 'Comeu ${p.meals.length} de ${p.mealsPerDay} vezes'.tr,
        who == null ? 'às ${formatTime(last.at)}'.tr : '$who, às ${formatTime(last.at)}'.tr,
      ].join(' · ');
    }

    return _Block(
      key: const ValueKey('pets'),
      header: SectionHeader(
        'Animais'.tr,
        icon: Icons.pets_rounded,
        color: colors.color,
        action: TextButton(onPressed: open, child: Text('Ver'.tr)),
      ),
      children: [
        for (final p in animals) ...[
          if (p.mealsPerDay > 0)
            _Line(
              leading: Icon(p.species.icon),
              title: p.name,
              subtitle: fed(p),
              trailing: switch (p.nextMeal) {
                null => Icon(Icons.check_circle_rounded, color: context.kubico.success),
                final meal when _household.accessTo(HouseholdModule.home).canParticipate => IconButton.filledTonal(
                  tooltip: 'Marcar que ${p.name} já comeu'.tr,
                  icon: const Icon(Icons.restaurant_rounded),
                  onPressed: () => _feed(p, meal),
                ),
                _ => null,
              },
            ),
          for (final c in p.care)
            _Line(
              leading: Icon(c.kind.icon),
              title: '${p.name}: ${c.title}',
              subtitle: c.nextDate.isBefore(today) ? null : capitalize(describePetDue(c.nextDate, today)),
              warning: c.nextDate.isBefore(today) ? capitalize(describePetDue(c.nextDate, today)) : null,
              onTap: open,
            ),
        ],
      ],
    );
  }

  Future<void> _feed(Pet pet, int meal) async {
    final api = context.read<ApiClient>();
    final messenger = ScaffoldMessenger.of(context);
    Future<void> mark({required bool fed}) async {
      try {
        await api.feedPet(_household.id, pet.id, meal, fed: fed);
        if (mounted) await _loader.load();
      } catch (e) {
        if (mounted) showError(context, e);
        rethrow;
      }
    }

    try {
      await mark(fed: true);
    } catch (_) {
      return;
    }
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('${pet.name} já comeu.'.tr),
          persist: false,
          duration: const Duration(seconds: 6),
          action: SnackBarAction(label: 'Desfazer'.tr, onPressed: () => mark(fed: false).ignore()),
        ),
      );
  }

  Future<void> _markSchoolWork(SchoolWork work, bool done) async {
    try {
      await context.read<ApiClient>().markSchoolWork(_household.id, work.id, done: done);
      await _loader.load();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  /// O meu mealheiro: quanto já pus de parte e quanto falta.
  Widget _savings(List<SavingsGoal> goals) {
    final colors = context.kubico.area(KubicoArea.today);
    final theme = Theme.of(context);
    return _Block(
      key: const ValueKey('savings'),
      header: SectionHeader(
        goals.length == 1 ? 'O meu mealheiro'.tr : 'Os meus mealheiros'.tr,
        icon: Icons.savings_rounded,
        color: colors.color,
      ),
      children: [
        for (final g in goals)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: KubicoSpace.s8, horizontal: KubicoSpace.s4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(g.name, style: theme.textTheme.titleMedium),
                Text(
                  g.reached
                      ? 'Já tens ${formatEuros(g.savedCents)}: objetivo cumprido!'.tr
                      : '${formatEuros(g.savedCents)} / ${formatEuros(g.targetCents)} · faltam ${formatEuros(g.targetCents - g.savedCents)}'
                            .tr,
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: KubicoSpace.s4),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: g.progress,
                    minHeight: 8,
                    color: context.kubico.success,
                    backgroundColor: theme.colorScheme.surfaceContainerHighest,
                    semanticsLabel: g.name,
                    semanticsValue: '${(g.progress * 100).round()} %',
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Future<void> _markDose(DoseInfo dose, bool taken) async {
    try {
      await context.read<ApiClient>().markDose(_household.id, dose, taken: taken);
      await _loader.load();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  void _openHealth() =>
      pushDeferred<void>(context, health.loadLibrary, () => health.HealthScreen(household: _household));

  Future<void> _checkIn() async {
    final chosen = await showModalBottomSheet<(CheckInPlace, String?)>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => const _CheckInSheet(),
    );
    if (chosen == null || !mounted) return;
    final (place, label) = chosen;
    try {
      await context.read<ApiClient>().checkIn(_household.id, id: newItemId(), place: place, label: label);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('A casa já sabe que chegaste.'.tr)));
      await _loader.load();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _askToCheckIn(List<Member> others) async {
    final chosen = await showModalBottomSheet<(Member, String?)>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _AskToCheckInSheet(members: others),
    );
    if (chosen == null || !mounted) return;
    final (member, where) = chosen;
    try {
      await context.read<ApiClient>().askToCheckIn(_household.id, member.userId, where: where);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Pedimos a ${member.displayName} que avise quando chegar.'.tr)));
      }
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  void _openWall() => pushDeferred<void>(context, wall.loadLibrary, () => wall.WallScreen(household: _household));

  /// O mural da família: os avisos fixados primeiro, depois as mensagens mais recentes.
  Widget _wall(_TodayData data, WallPage page) {
    final colors = context.kubico.area(KubicoArea.today);
    final posts = [...page.pinned.take(2), ...page.posts.take(2)];
    String preview(WallPost p) => switch (p.text) {
      final text? when text.length > 120 => '${text.substring(0, 120)}…',
      final text? => text,
      null => 'Uma fotografia'.tr,
    };
    return _Block(
      key: const ValueKey('wall'),
      header: SectionHeader(
        'Mural'.tr,
        icon: Icons.forum_rounded,
        color: colors.color,
        action: TextButton(onPressed: _openWall, child: Text('Ver'.tr)),
      ),
      children: [
        if (posts.isEmpty)
          _Line(
            leading: Icon(Icons.edit_note_rounded, color: colors.color),
            title: 'Escreve a primeira mensagem para a família.'.tr,
            onTap: _openWall,
          ),
        for (final p in posts)
          _Line(
            leading: p.isPinned
                ? Icon(Icons.push_pin_rounded, color: colors.color)
                : switch (data.details.member(p.authorUserId)) {
                    final m? => MemberAvatar(
                      name: m.displayName,
                      color: m.color,
                      emoji: m.avatar,
                      photo: m.photo,
                      size: 32,
                    ),
                    null => const Icon(Icons.person_rounded),
                  },
            title: preview(p),
            subtitle: [
              if (p.isPinned) 'Aviso'.tr,
              data.details.member(p.authorUserId)?.displayName ?? 'Antigo membro'.tr,
              if (p.reactions.isNotEmpty) p.reactions.map((r) => r.emoji).toSet().join(' '),
            ].join(' · '),
            onTap: _openWall,
          ),
      ],
    );
  }

  /// Os recados da casa (F4-12), no topo do dia.
  Widget _notes(List<HouseNote> notes) {
    final theme = Theme.of(context);
    return Card(
      key: const ValueKey('notes'),
      color: context.kubico.infoContainer,
      child: Padding(
        padding: const EdgeInsets.all(KubicoSpace.s16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.sticky_note_2_rounded, color: context.kubico.onInfoContainer),
                const SizedBox(width: 8),
                Text('Recados'.tr, style: theme.textTheme.titleMedium?.copyWith(color: context.kubico.onInfoContainer)),
              ],
            ),
            const SizedBox(height: 8),
            for (final n in notes)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('• ${n.text}', style: TextStyle(color: context.kubico.onInfoContainer)),
              ),
          ],
        ),
      ),
    );
  }

  Widget? _waiting(_TodayData data) {
    final pending = data.rewards!.redemptions.where((r) => r.status == RedemptionStatus.pending).toList();
    if (pending.isEmpty) return null;
    final colors = context.kubico.area(KubicoArea.rewards);
    return _Block(
      key: const ValueKey('waiting'),
      header: SectionHeader(
        'À espera de ti'.tr,
        icon: Icons.star_rounded,
        color: colors.color,
        count: pending.length,
        action: TextButton(onPressed: () => widget.onOpen(HouseholdModule.rewards), child: Text('Ver'.tr)),
      ),
      children: [
        for (final r in pending.take(4))
          _Line(
            leading: switch (data.details.member(r.userId)) {
              final m? => MemberAvatar(name: m.displayName, color: m.color, emoji: m.avatar, photo: m.photo, size: 32),
              null => const Icon(Icons.person_rounded),
            },
            title: r.rewardTitle,
            subtitle: '${data.details.member(r.userId)?.displayName ?? ''} pediu'.tr,
            trailing: PointsBadge(r.points),
            onTap: () => widget.onOpen(HouseholdModule.rewards),
          ),
      ],
    );
  }
}

class _Greeting extends StatelessWidget {
  const _Greeting({required this.name, required this.today, required this.lit});

  final String name;
  final DateTime today;

  /// Quantas divisões da casa estão acesas (à espera desta pessoa).
  final int lit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hour = clock.now().hour;
    final first = name.trim().split(' ').first;
    final hello = hour < 6 || hour >= 20
        ? 'Boa noite, $first'.tr
        : hour < 13
        ? 'Bom dia, $first'.tr
        : 'Boa tarde, $first'.tr;
    return Padding(
      padding: const EdgeInsets.only(top: KubicoSpace.s16, bottom: KubicoSpace.s8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(hello, style: theme.textTheme.headlineLarge),
          const SizedBox(height: 4),
          Text(switch (lit) {
            0 => 'A casa está sossegada: não há nada à tua espera.'.tr,
            1 => 'Há uma divisão acesa à tua espera.'.tr,
            _ => 'Há $lit divisões acesas à tua espera.'.tr,
          }, style: theme.textTheme.bodyLarge),
          const SizedBox(height: 2),
          Text(
            capitalize(formatLongDate(today)),
            style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

/// Os membros da casa, com quem está fora (ausência marcada para hoje) assinalado.
class _WhoIsHome extends StatelessWidget {
  const _WhoIsHome({required this.details, required this.absences, required this.today});

  final HouseholdDetails details;
  final List<MemberAbsence> absences;
  final DateTime today;

  @override
  Widget build(BuildContext context) {
    final away = {
      for (final a in absences)
        if (a.covers(today)) a.userId,
    };
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: KubicoSpace.s8),
      child: Wrap(
        spacing: KubicoSpace.s16,
        runSpacing: KubicoSpace.s12,
        children: [
          for (final m in details.members)
            SizedBox(
              width: 64,
              child: Column(
                children: [
                  MemberAvatar(
                    name: m.displayName,
                    color: m.color,
                    emoji: m.avatar,
                    photo: m.photo,
                    size: 48,
                    away: away.contains(m.userId),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    m.displayName.trim().split(' ').first,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Os meus pontos e quanto falta para a próxima recompensa (progresso pessoal, sem comparar com os irmãos).
class _PointsCard extends StatelessWidget {
  const _PointsCard({required this.points, required this.next, required this.onTap});

  final int points;
  final Reward next;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final missing = next.cost - points;
    return Padding(
      padding: const EdgeInsets.only(top: KubicoSpace.s12),
      child: Material(
        color: scheme.tertiaryContainer,
        borderRadius: BorderRadius.circular(KubicoRadius.xl),
        child: InkWell(
          borderRadius: BorderRadius.circular(KubicoRadius.xl),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(KubicoSpace.s24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.star_rounded, size: 40, color: scheme.tertiary),
                    const SizedBox(width: KubicoSpace.s8),
                    Text(
                      pointsText(points),
                      style: theme.textTheme.displaySmall?.copyWith(
                        color: scheme.onTertiaryContainer,
                        fontFeatures: tabularFigures,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: KubicoSpace.s12),
                LinearProgressIndicator(
                  value: next.cost == 0 ? 1 : (points / next.cost).clamp(0, 1).toDouble(),
                  minHeight: 10,
                  borderRadius: BorderRadius.circular(5),
                  color: scheme.tertiary,
                  backgroundColor: scheme.surfaceContainerLowest.withValues(alpha: 0.6),
                ),
                const SizedBox(height: KubicoSpace.s8),
                Text(
                  missing > 0 ? 'Faltam $missing para «${next.title}»'.tr : 'Já dá para «${next.title}»!'.tr,
                  style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onTertiaryContainer),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Um bloco do ecrã: o cabeçalho da secção e as linhas, separadas por um traço fino (sem cartões).
class _Block extends StatelessWidget {
  const _Block({required this.header, required this.children, super.key});

  final Widget header;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: KubicoSpace.s8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        for (final child in children)
          DecoratedBox(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: Theme.of(context).colorScheme.outlineVariant)),
            ),
            child: child,
          ),
      ],
    ),
  );
}

class _Line extends StatelessWidget {
  const _Line({required this.title, this.leading, this.subtitle, this.trailing, this.accent, this.warning, this.onTap});

  final Widget? leading;
  final String title;
  final String? subtitle;
  final Widget? trailing;

  /// Uma barra fina à esquerda (a cor da pessoa no evento).
  final Color? accent;

  /// Um aviso que tem de se ver (não numa tooltip).
  final String? warning;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(KubicoRadius.field),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: KubicoSpace.s8, horizontal: KubicoSpace.s4),
        child: Row(
          children: [
            if (leading != null) ...[leading!, const SizedBox(width: KubicoSpace.s12)],
            if (accent != null) ...[
              Container(
                width: 4,
                height: 36,
                decoration: BoxDecoration(color: accent, borderRadius: BorderRadius.circular(2)),
              ),
              const SizedBox(width: KubicoSpace.s12),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: theme.textTheme.titleMedium),
                  if (subtitle != null && subtitle!.isNotEmpty)
                    Text(
                      subtitle!,
                      style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                  if (warning != null)
                    Row(
                      children: [
                        Icon(Icons.error_rounded, size: 16, color: context.kubico.warning),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            warning!,
                            style: theme.textTheme.bodySmall?.copyWith(color: context.kubico.onWarningContainer),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
            if (trailing != null) ...[const SizedBox(width: KubicoSpace.s8), trailing!],
          ],
        ),
      ),
    );
  }
}

/// Um ícone com a mesma largura do botão de concluir, para os títulos das tarefas ficarem alinhados.
class _LeadingIcon extends StatelessWidget {
  const _LeadingIcon(this.icon, this.color);

  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) => SizedBox(width: 48, child: Icon(icon, color: color));
}

class _Avatars extends StatelessWidget {
  const _Avatars(this.members);

  final List<Member> members;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final m in members.take(3))
        Padding(
          padding: const EdgeInsets.only(left: 4),
          child: MemberAvatar(name: m.displayName, color: m.color, emoji: m.avatar, photo: m.photo, size: 28),
        ),
      if (members.length > 3)
        Padding(
          padding: const EdgeInsets.only(left: 4),
          child: Text('+${members.length - 3}', style: Theme.of(context).textTheme.labelMedium),
        ),
    ],
  );
}

class _Empty extends StatelessWidget {
  const _Empty(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: KubicoSpace.s8, horizontal: KubicoSpace.s4),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
    ),
  );
}

/// Onde chegaste: casa, escola, trabalho ou outro sítio (com o nome).
class _CheckInSheet extends StatefulWidget {
  const _CheckInSheet();

  @override
  State<_CheckInSheet> createState() => _CheckInSheetState();
}

class _CheckInSheetState extends State<_CheckInSheet> {
  var _place = CheckInPlace.home;
  final _label = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  void _send() {
    final label = _label.text.trim();
    if (_place == CheckInPlace.other && label.isEmpty) {
      setState(() => _error = 'Diz onde chegaste.'.tr);
      return;
    }
    Navigator.pop(context, (_place, _place == CheckInPlace.other ? label : null));
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Onde chegaste?'.tr, style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 4),
        Text(
          'A casa recebe um aviso. Não se partilha a tua localização.'.tr,
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final place in CheckInPlace.values)
              ChoiceChip(
                label: Text(place.label),
                selected: _place == place,
                onSelected: (_) => setState(() {
                  _place = place;
                  _error = null;
                }),
              ),
          ],
        ),
        if (_place == CheckInPlace.other) ...[
          const SizedBox(height: 12),
          TextField(
            controller: _label,
            autofocus: true,
            maxLength: 60,
            buildCounter: quietCounter,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(labelText: 'Onde?'.tr, hintText: 'Natação, casa da avó…'.tr, errorText: _error),
            onSubmitted: (_) => _send(),
          ),
        ],
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton.icon(
            onPressed: _send,
            icon: const Icon(Icons.where_to_vote_rounded),
            label: Text('Avisar a casa'.tr),
          ),
        ),
      ],
    ),
  );
}

/// A quem pedir que avise quando chegar (e, se quiseres, onde).
class _AskToCheckInSheet extends StatefulWidget {
  const _AskToCheckInSheet({required this.members});

  final List<Member> members;

  @override
  State<_AskToCheckInSheet> createState() => _AskToCheckInSheetState();
}

class _AskToCheckInSheetState extends State<_AskToCheckInSheet> {
  Member? _who;
  final _where = TextEditingController();

  @override
  void dispose() {
    _where.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Pedir para avisar quando chegar'.tr, style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final m in widget.members)
              ChoiceChip(
                avatar: MemberAvatar(name: m.displayName, color: m.color, emoji: m.avatar, photo: m.photo, size: 24),
                label: Text(m.displayName),
                selected: _who == m,
                onSelected: (_) => setState(() => _who = m),
              ),
          ],
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _where,
          maxLength: 60,
          buildCounter: quietCounter,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(labelText: 'Onde? (opcional)'.tr),
        ),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton(
            onPressed: _who == null
                ? null
                : () => Navigator.pop(context, (_who!, _where.text.trim().isEmpty ? null : _where.text.trim())),
            child: Text('Pedir'.tr),
          ),
        ),
      ],
    ),
  );
}
