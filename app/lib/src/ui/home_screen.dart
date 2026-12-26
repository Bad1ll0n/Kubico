import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../api/models.dart';
import '../l10n/strings.dart';
import '../notifications/notification_center.dart';
import '../notifications/open_notification.dart';
import '../notifications/push_registration.dart';
import '../realtime/household_realtime.dart';
import '../session/child_device.dart';
import '../session/session_controller.dart';
import '../shopping/shopping_repository.dart';
import 'account_screen.dart' deferred as account;
import 'activity_screen.dart' deferred as activity;
import 'calendar_view.dart';
import 'care_screen.dart' deferred as care;
import 'chores_view.dart';
import 'dates_pt.dart';
import 'deferred.dart';
import 'design/brand.dart';
import 'design/components.dart';
import 'design/house.dart';
import 'devices_screen.dart' deferred as devices;
import 'first_steps.dart';
import 'health_screen.dart' deferred as health;
import 'help_screen.dart' deferred as help;
import 'home_area_screen.dart' deferred as homearea;
import 'household_screen.dart' deferred as members;
import 'kitchen_panel.dart' deferred as kitchen;
import 'meals_view.dart';
import 'meeting_screen.dart' deferred as meeting;
import 'memories_screen.dart' deferred as memories;
import 'meters_screen.dart' deferred as meters;
import 'pantry_screen.dart' deferred as pantry;
import 'money_view.dart';
import 'notifications_screen.dart';
import 'onboarding_screen.dart';
import 'pets_screen.dart' deferred as pets;
import 'polls_screen.dart' deferred as polls;
import 'responsibilities_screen.dart' deferred as responsibilities;
import 'rewards_view.dart';
import 'room_status.dart';
import 'school_screen.dart' deferred as school;
import 'search_screen.dart' deferred as search;
import 'settings_screen.dart' deferred as settings;
import 'shopping_items_view.dart';
import 'shopping_lists_view.dart';
import 'theme.dart';
import 'today_view.dart';
import 'wall_screen.dart' deferred as wall;

/// Uma área dentro de uma secção (com mais de uma, são separadores).
typedef _Tab = ({HouseholdModule module, String label, Widget view});

/// Um destino da navegação. Sem [tabs], é o Hoje.
typedef _Section = ({KubicoArea area, String label, List<_Tab> tabs});

/// Ecrã principal de uma casa: abre no Hoje (o meu dia) e tem o Calendário, as Tarefas (com as Recompensas), as
/// Compras (com as Refeições) e o Dinheiro. As crianças têm as Recompensas na barra e não têm o Dinheiro. O que é
/// da casa (recados, membros, histórico) está no ícone da casa; o que é da pessoa, no avatar dela.
/// Em ecrãs largos (PC, tablet) usa uma barra lateral e mostra listas e artigos lado a lado;
/// no telemóvel usa a barra inferior e abre cada lista num ecrã próprio.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  static const wideLayoutBreakpoint = 840.0;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  String? _connectedHouseholdId;
  var _pushRegistered = false;
  ShoppingList? _selectedList;
  var _searches = 0;

  /// A área aberta (null é o Hoje): diz a secção e, dentro dela, o separador.
  HouseholdModule? _module;

  /// O separador do Dinheiro que um aviso, o Hoje ou a pesquisa pediram, e quantas vezes já se pediu.
  var _money = (tab: MoneyView.payments, count: 0);

  /// O dia do evento que se procurou (o calendário abre nele, com a casa toda à vista).
  ({DateTime day, int count})? _foundDay;

  /// O que cada área diz que lá se passa, para o topo dela.
  final RoomStatuses _statuses = ValueNotifier(const {});
  SessionController? _session;
  StreamSubscription<HouseholdEvent>? _membership;

  @override
  void initState() {
    super.initState();
    // Quem sai (ou é tirado) de uma casa deixa de a ver: abre-se outra, ou o ecrã de boas-vindas.
    _membership = context.read<HouseholdRealtime>().events.listen(_onEvent);
    OpenNotification.requested.addListener(_openNotification);
    _session = context.read<SessionController>()..justCreated.addListener(_showFirstSteps);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _showFirstSteps();
      _offerPendingInvite();
      // Um aviso do telemóvel pode ter aberto a app antes de este ecrã existir.
      _openNotification();
    });
  }

  /// Tocou-se num aviso: muda para a casa dele e abre a área (ou os membros).
  /// Acabou de se criar uma casa: os primeiros passos (F4-06).
  Future<void> _showFirstSteps() async {
    final session = context.read<SessionController>();
    final householdId = session.justCreated.value;
    if (householdId == null || !mounted) return;
    session.justCreated.value = null;
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => FirstStepsScreen(householdId: householdId)));
  }

  Future<void> _openNotification() async {
    final target = OpenNotification.requested.value;
    if (target == null || !mounted) return;
    OpenNotification.requested.value = null;
    final session = context.read<SessionController>();
    if (!session.households.any((h) => h.id == target.householdId)) return;
    await session.selectHousehold(target.householdId);
    if (!mounted) return;
    // Os avisos da Casa abrem o ecrã "A casa" por cima do Hoje.
    if (target.module == HouseholdModule.home) {
      final household = session.households.firstWhere((h) => h.id == target.householdId);
      setState(() => _module = null);
      await pushDeferred<void>(context, homearea.loadLibrary, () => homearea.HomeAreaScreen(household: household));
      return;
    }
    setState(() {
      _module = target.module;
      if (target.module == HouseholdModule.expenses) _askMoney(MoneyView.payments);
      _selectedList = null;
    });
    if (target.meters) {
      final household = session.households.firstWhere((h) => h.id == target.householdId);
      await pushDeferred<void>(context, meters.loadLibrary, () => meters.MetersScreen(household: household));
    }
    if (target.pantry && mounted) {
      final household = session.households.firstWhere((h) => h.id == target.householdId);
      await pushDeferred<void>(context, pantry.loadLibrary, () => pantry.PantryScreen(household: household));
    }
    if (target.members && mounted) {
      await pushDeferred<void>(
        context,
        members.loadLibrary,
        () => members.HouseholdScreen(householdId: target.householdId),
      );
    }
  }

  /// Mudar de área: o "Desfazer" do que se fez na outra não fica por cima dos botões desta.
  void _show(HouseholdModule? module) {
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    setState(() {
      _module = module;
      _foundDay = null;
      _money = (tab: MoneyView.payments, count: _money.count);
    });
  }

  void _askMoney(int tab) => _money = (tab: tab, count: _money.count + 1);

  /// Procurar em tudo; o que se escolher abre a área dele.
  Future<void> _search(HouseholdSummary household) async {
    final hit = await pushDeferred<SearchHit>(
      context,
      search.loadLibrary,
      () => search.SearchScreen(household: household),
    );
    if (hit != null && mounted) await _openHit(household, hit);
  }

  Future<void> _openHit(HouseholdSummary household, SearchHit hit) async {
    Future<void> homeArea(int tab) => pushDeferred<void>(
      context,
      homearea.loadLibrary,
      () => homearea.HomeAreaScreen(household: household, initialTab: tab),
    );
    switch (hit.kind) {
      case SearchKind.event || SearchKind.outside:
        _show(HouseholdModule.calendar);
        if (hit.date case final day?) setState(() => _foundDay = (day: day, count: ++_searches));
      case SearchKind.chore:
        _show(HouseholdModule.chores);
      case SearchKind.item:
        _show(HouseholdModule.shopping);
        try {
          final lists = await context.read<ShoppingRepository>().lists(household.id);
          final list = lists.where((l) => l.id == hit.listId).firstOrNull;
          if (list == null || !mounted) return;
          _openList(list, MediaQuery.sizeOf(context).width >= HomeScreen.wideLayoutBreakpoint);
        } catch (e) {
          if (mounted) showError(context, e);
        }
      case SearchKind.recipe:
        _show(HouseholdModule.meals);
      case SearchKind.expense || SearchKind.payment:
        _show(HouseholdModule.expenses);
        setState(() => _askMoney(hit.kind == SearchKind.expense ? MoneyView.expenses : MoneyView.payments));
      case SearchKind.pantry:
        await pushDeferred<void>(context, pantry.loadLibrary, () => pantry.PantryScreen(household: household));
      case SearchKind.meter:
        await pushDeferred<void>(context, meters.loadLibrary, () => meters.MetersScreen(household: household));
      case SearchKind.note:
        await homeArea(0);
      case SearchKind.appliance:
        await homeArea(1);
      case SearchKind.document:
        await homeArea(2);
      case SearchKind.contact:
        await homeArea(3);
      case SearchKind.pet:
        await pushDeferred<void>(context, pets.loadLibrary, () => pets.PetsScreen(household: household));
      case SearchKind.school:
        await pushDeferred<void>(context, school.loadLibrary, () => school.SchoolScreen(household: household));
      case SearchKind.wall:
        await pushDeferred<void>(context, wall.loadLibrary, () => wall.WallScreen(household: household));
      case SearchKind.memory:
        await pushDeferred<void>(context, memories.loadLibrary, () => memories.MemoriesScreen(household: household));
    }
  }

  /// Chegou-se por um link de convite já com casas: pergunta se quer entrar na casa do convite.
  Future<void> _offerPendingInvite() async {
    final session = context.read<SessionController>();
    final code = session.pendingInvite;
    if (code == null) return;
    session.pendingInvite = null;
    try {
      final invite = await session.api.previewInvite(code);
      if (!mounted) return;
      if (invite.alreadyMember) {
        await session.selectHousehold(invite.householdId);
        return;
      }

      final join = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Entrar em ${invite.householdName}?'.tr),
          content: Text(
            [
              'Recebeste um convite para esta casa, com o papel de ${invite.role.label}.'.tr,
              if (invite.accessUntil case final until?) 'O teu acesso acaba a ${formatFullDate(until)}.'.tr,
            ].join('\n\n'),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text('Agora não'.tr)),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: Text('Entrar'.tr)),
          ],
        ),
      );
      if (join == true) await session.joinHousehold(code);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  void _onEvent(HouseholdEvent event) {
    if (!mounted) return;
    final session = context.read<SessionController>();
    if (event is PermissionsChanged) {
      // As áreas que deixei de ver desaparecem; as novas aparecem.
      session.refresh().ignore();
      return;
    }
    if (event is HouseholdDeleted) {
      // Saiu o último membro com conta (noutro aparelho): a casa já não existe.
      final name = event.name.isNotEmpty
          ? event.name
          : session.households.where((h) => h.id == event.householdId).firstOrNull?.name ?? '';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('A casa «$name» foi apagada.'.tr)));
      session.householdLost(event.householdId).ignore();
      return;
    }
    if (event is! MembersChanged) return;
    if (event.removedUserId != null && event.removedUserId == session.user?.id) {
      final name = session.households.where((h) => h.id == event.householdId).firstOrNull?.name;
      if (name != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Já não estás em $name.'.tr)));
      }
    }
    session.memberChanged(event.householdId, member: event.member, removedUserId: event.removedUserId);
  }

  @override
  void dispose() {
    _membership?.cancel();
    _statuses.dispose();
    OpenNotification.requested.removeListener(_openNotification);
    _session?.justCreated.removeListener(_showFirstSteps);
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final household = context.watch<SessionController>().currentHousehold;
    if (household != null && household.id != _connectedHouseholdId) {
      _connectedHouseholdId = household.id;
      _selectedList = null;
      context.read<HouseholdRealtime>().connect(household.id);
      context.read<NotificationCenter>().load();
      if (!_pushRegistered) {
        _pushRegistered = true;
        context.read<PushRegistration>().register();
      }
    }
  }

  Future<void> _signOut(SessionController session, {required bool everywhere}) async {
    var resetFeeds = false;
    if (everywhere) {
      final answer = await showDialog<bool>(context: context, builder: (_) => const _SignOutEverywhereDialog());
      if (answer == null || !mounted) return;
      resetFeeds = answer;
    }

    final realtime = context.read<HouseholdRealtime>();
    final shopping = context.read<ShoppingRepository>();
    final notifications = context.read<NotificationCenter>();
    final push = context.read<PushRegistration>();
    try {
      // Ainda com sessão: o telemóvel deixa de receber os avisos desta conta.
      await push.unregister();
      await (everywhere ? session.signOutEverywhere(resetCalendarFeeds: resetFeeds) : session.signOut());
    } catch (e) {
      if (mounted) showError(context, e);
      return;
    }
    await realtime.disconnect();
    await shopping.clear();
    notifications.clear();
  }

  /// "Mudar de criança" (tablet partilhado): termina esta sessão e abre logo o "Quem és tu?".
  Future<void> _switchChild(SessionController session) {
    ChildDevice.openPickerOnSignIn = true;
    return _signOut(session, everywhere: false);
  }

  /// A minha conta. Se for apagada, arruma o que a app guardou desta sessão (como ao terminar sessão).
  /// Arruma o que a app tem guardado quando a conta é apagada.
  Future<void> Function() _clearOnAccountDeleted() {
    final realtime = context.read<HouseholdRealtime>();
    final shopping = context.read<ShoppingRepository>();
    final notifications = context.read<NotificationCenter>();
    return () async {
      await realtime.disconnect();
      await shopping.clear();
      notifications.clear();
    };
  }

  Future<void> _openAccount() {
    final onDeleted = _clearOnAccountDeleted();
    return pushDeferred<void>(context, account.loadLibrary, () => account.AccountScreen(onDeleted: onDeleted));
  }

  Future<void> _openSettings(String householdId) {
    final onDeleted = _clearOnAccountDeleted();
    return pushDeferred<void>(
      context,
      settings.loadLibrary,
      () => settings.SettingsScreen(householdId: householdId, onAccountDeleted: onDeleted),
    );
  }

  /// Os destinos desta casa: só as áreas a que o meu papel dá acesso (e o Hoje, se houver alguma).
  List<_Section> _sectionsOf(HouseholdSummary household, Widget shoppingLists) {
    bool sees(HouseholdModule module) => household.accessTo(module).canView;
    final id = household.id;
    final calendar = (
      module: HouseholdModule.calendar,
      label: HouseholdModule.calendar.label,
      view: CalendarView(
        key: ValueKey(('calendar', id, _foundDay?.count)),
        household: household,
        initialDate: _foundDay?.day,
        showEveryone: _foundDay != null,
      ),
    );
    final chores = (
      module: HouseholdModule.chores,
      label: HouseholdModule.chores.label,
      view: ChoresView(key: ValueKey('chores-$id'), household: household),
    );
    final rewards = (
      module: HouseholdModule.rewards,
      label: HouseholdModule.rewards.label,
      view: RewardsView(key: ValueKey('rewards-$id'), household: household),
    );
    // Para as crianças, as recompensas são um destino só delas ("Prémios": o nome inteiro não cabia na barra nem na
    // divisão da casa num telemóvel); para os adultos, são um separador das Tarefas.
    final rewardsApart = household.role == HouseholdRole.child || !sees(HouseholdModule.chores);

    // Com uma só área à vista, a secção tem o nome dela.
    _Section section(KubicoArea area, String label, List<_Tab> all) {
      final tabs = [...all.where((t) => sees(t.module))];
      return (
        area: area,
        label: tabs.length == 1 && area != KubicoArea.money && area != KubicoArea.rewards
            ? tabs.single.module.label
            : label,
        tabs: tabs,
      );
    }

    final areas = [
      section(KubicoArea.calendar, 'Calendário'.tr, [calendar]),
      section(KubicoArea.chores, 'Tarefas'.tr, [chores, if (!rewardsApart) rewards]),
      section(KubicoArea.shopping, 'Compras'.tr, [
        (module: HouseholdModule.shopping, label: 'Listas'.tr, view: shoppingLists),
        (
          module: HouseholdModule.meals,
          label: HouseholdModule.meals.label,
          view: MealsView(key: ValueKey('meals-$id'), household: household),
        ),
      ]),
      // Os pagamentos que se repetem e as despesas são a mesma área: os separadores são do MoneyView.
      section(KubicoArea.money, 'Dinheiro'.tr, [
        (
          module: HouseholdModule.expenses,
          label: HouseholdModule.expenses.label,
          view: MoneyView(key: ValueKey('money-$id'), household: household, request: _money),
        ),
      ]),
      if (rewardsApart) section(KubicoArea.rewards, 'Prémios'.tr, [rewards]),
    ].where((s) => s.tabs.isNotEmpty);
    return [if (areas.isNotEmpty) (area: KubicoArea.today, label: 'Hoje'.tr, tabs: const <_Tab>[]), ...areas];
  }

  static PopupMenuItem<VoidCallback> _menuItem(IconData icon, String label, VoidCallback onTap) => PopupMenuItem(
    value: onTap,
    child: Row(
      children: [
        Icon(icon),
        const SizedBox(width: 12),
        Expanded(child: Text(label)),
      ],
    ),
  );

  /// O que é da casa: o quadro e os documentos, os membros, o histórico e o painel de cozinha.
  Widget _houseMenu(SessionController session, HouseholdSummary household) => PopupMenuButton<VoidCallback>(
    tooltip: 'A casa'.tr,
    icon: const Icon(Icons.cottage_rounded),
    onSelected: (open) => open(),
    itemBuilder: (_) => [
      if (household.accessTo(HouseholdModule.home).canView)
        _menuItem(
          Icons.dashboard_rounded,
          'Recados, equipamentos e documentos'.tr,
          () => pushDeferred<void>(context, homearea.loadLibrary, () => homearea.HomeAreaScreen(household: household)),
        ),
      _menuItem(
        Icons.school_rounded,
        'Escola'.tr,
        () => pushDeferred<void>(context, school.loadLibrary, () => school.SchoolScreen(household: household)),
      ),
      // As crianças não têm aqui nada; quem fica com elas vê a sua marcação e a folha.
      if (household.role != HouseholdRole.child)
        _menuItem(
          Icons.child_care_rounded,
          'Fica com as crianças'.tr,
          () => pushDeferred<void>(context, care.loadLibrary, () => care.CareScreen(household: household)),
        ),
      _menuItem(
        Icons.balance_rounded,
        'Quem trata do quê'.tr,
        () => pushDeferred<void>(
          context,
          responsibilities.loadLibrary,
          () => responsibilities.ResponsibilitiesScreen(household: household),
        ),
      ),
      if (household.role.canManageContent)
        _menuItem(
          Icons.handshake_rounded,
          'Reunião da semana'.tr,
          () => pushDeferred<void>(context, meeting.loadLibrary, () => meeting.MeetingScreen(household: household)),
        ),
      _menuItem(
        Icons.photo_album_rounded,
        'Memórias'.tr,
        () => pushDeferred<void>(context, memories.loadLibrary, () => memories.MemoriesScreen(household: household)),
      ),
      _menuItem(
        Icons.how_to_vote_rounded,
        'Votações'.tr,
        () => pushDeferred<void>(context, polls.loadLibrary, () => polls.PollsScreen(household: household)),
      ),
      if (household.accessTo(HouseholdModule.home).canView)
        _menuItem(
          Icons.pets_rounded,
          'Animais'.tr,
          () => pushDeferred<void>(context, pets.loadLibrary, () => pets.PetsScreen(household: household)),
        ),
      _menuItem(
        Icons.medical_information_rounded,
        'Saúde e emergência'.tr,
        () => pushDeferred<void>(context, health.loadLibrary, () => health.HealthScreen(household: household)),
      ),
      _menuItem(
        Icons.group_rounded,
        'Membros e convites'.tr,
        () =>
            pushDeferred<void>(context, members.loadLibrary, () => members.HouseholdScreen(householdId: household.id)),
      ),
      if (session.user?.isChildProfile != true)
        _menuItem(
          Icons.history_rounded,
          'Histórico de alterações'.tr,
          () => pushDeferred<void>(context, activity.loadLibrary, () => activity.ActivityScreen(household: household)),
        ),
      // O painel de cozinha funciona com a sessão de um adulto (conclui tarefas por quem as fez).
      if (household.role.canManageContent)
        _menuItem(
          Icons.countertops_rounded,
          'Modo painel de cozinha'.tr,
          () => pushDeferred<void>(
            context,
            kitchen.loadLibrary,
            () => kitchen.KitchenPanelScreen(household: household),
            fullscreenDialog: true,
          ),
        ),
    ],
  );

  /// O que é meu: a conta, os dispositivos, a ajuda e sair. Uma criança só vê o que é dela.
  Widget _myMenu(SessionController session, HouseholdSummary household) {
    final user = session.user;
    final child = user?.isChildProfile == true;
    return PopupMenuButton<VoidCallback>(
      tooltip: 'O meu menu'.tr,
      onSelected: (open) => open(),
      icon: MemberAvatar(
        name: user?.displayName ?? '',
        color: household.color ?? '',
        emoji: user?.avatar,
        photo: user?.photo,
        size: 32,
      ),
      itemBuilder: (_) => [
        PopupMenuItem(enabled: false, child: Text(user?.email ?? user?.displayName ?? '')),
        _menuItem(Icons.settings_rounded, 'Definições'.tr, () => _openSettings(household.id)),
        _menuItem(Icons.person_rounded, 'A minha conta'.tr, _openAccount),
        if (!child)
          _menuItem(
            Icons.devices_rounded,
            'Dispositivos com sessão iniciada'.tr,
            () => pushDeferred<void>(context, devices.loadLibrary, () => devices.DevicesScreen()),
          ),
        _menuItem(
          Icons.help_rounded,
          'Ajuda e sugestões'.tr,
          () => pushDeferred<void>(context, help.loadLibrary, () => help.HelpScreen(householdId: household.id)),
        ),
        const PopupMenuDivider(),
        if (child)
          _menuItem(Icons.switch_account_rounded, 'Mudar de criança'.tr, () => _switchChild(session))
        else ...[
          _menuItem(Icons.logout_rounded, 'Terminar sessão'.tr, () => _signOut(session, everywhere: false)),
          _menuItem(
            Icons.phonelink_erase_rounded,
            'Terminar sessão em todos os dispositivos'.tr,
            () => _signOut(session, everywhere: true),
          ),
        ],
      ],
    );
  }

  void _openList(ShoppingList list, bool wide) {
    if (wide) {
      setState(() => _selectedList = list);
      return;
    }
    final household = context.read<SessionController>().currentHousehold;
    final access = household?.accessTo(HouseholdModule.shopping);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          appBar: AppBar(title: Text(list.name)),
          body: ShoppingItemsView(
            householdId: list.householdId,
            list: list,
            canEdit: access?.canParticipate ?? true,
            canManage: access?.canManage ?? false,
            canStore: household?.accessTo(HouseholdModule.meals).canParticipate ?? false,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final session = context.watch<SessionController>();
    final household = session.currentHousehold!;

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= HomeScreen.wideLayoutBreakpoint;
        final lists = ShoppingListsView(
          key: ValueKey(household.id),
          household: household,
          selectedListId: wide ? _selectedList?.id : null,
          onOpen: (list) => _openList(list, wide),
          onDeleted: (listId) {
            if (_selectedList?.id == listId) setState(() => _selectedList = null);
          },
        );

        final Widget shoppingLists = wide
            ? Row(
                children: [
                  SizedBox(width: 340, child: lists),
                  const VerticalDivider(width: 1),
                  Expanded(
                    child: _selectedList == null
                        ? const _EmptyDetail()
                        : ShoppingItemsView(
                            key: ValueKey(_selectedList!.id),
                            householdId: household.id,
                            list: _selectedList!,
                            showTitle: true,
                            canEdit: household.accessTo(HouseholdModule.shopping).canParticipate,
                            canManage: household.accessTo(HouseholdModule.shopping).canManage,
                            canStore: household.accessTo(HouseholdModule.meals).canParticipate,
                          ),
                  ),
                ],
              )
            : lists;
        final sections = _sectionsOf(household, shoppingLists);
        // Se a área aberta deixou de se ver, fica-se na que a substituiu (mesmo que a outra volte).
        final section =
            sections.where((s) => s.tabs.any((t) => t.module == _module)).firstOrNull ?? sections.firstOrNull;
        if (section != null && !section.tabs.any((t) => t.module == _module)) _module = null;
        final index = section == null ? 0 : sections.indexOf(section);
        void select(int i) => _show(sections[i].tabs.firstOrNull?.module);
        final Widget content = switch (section) {
          null => const _NoAreas(),
          (tabs: [], area: _, label: _) => TodayView(
            key: ValueKey('today-${household.id}'),
            household: household,
            onOpen: (module) => setState(() {
              _module = module;
              if (module == HouseholdModule.expenses) _askMoney(MoneyView.payments);
            }),
          ),
          (tabs: [final only], area: _, label: _) => only.view,
          _ => _SectionTabs(
            // Com outras áreas, outros separadores.
            key: ValueKey((household.id, section.tabs.map((t) => t.module).join())),
            tabs: section.tabs,
            selected: section.tabs.indexWhere((t) => t.module == _module),
            onSelected: (i) => _show(section.tabs[i].module),
          ),
        };
        // As barras de navegação precisam de pelo menos duas áreas.
        final navigation = sections.length >= 2;
        // Abrir uma área é entrar na divisão dela: no topo, a parede acesa com a mobília.
        final room = switch (section?.area) {
          KubicoArea.chores when _module == HouseholdModule.rewards => HouseRoomKind.rewards,
          KubicoArea.chores => HouseRoomKind.chores,
          KubicoArea.shopping => HouseRoomKind.shopping,
          KubicoArea.money => HouseRoomKind.money,
          KubicoArea.calendar => HouseRoomKind.calendar,
          KubicoArea.rewards => HouseRoomKind.rewards,
          _ => null,
        };
        final inRoom = room == null || !RoomHeader.fits(context)
            ? content
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ValueListenableBuilder(
                    valueListenable: _statuses,
                    builder: (_, statuses, _) =>
                        RoomHeader(kind: room, title: section!.label, status: statuses[(household.id, room)]),
                  ),
                  Expanded(
                    child: RoomStatusScope(statuses: _statuses, child: content),
                  ),
                ],
              );

        return Scaffold(
          appBar: AppBar(
            titleSpacing: MediaQuery.sizeOf(context).width < 600 ? 8 : null,
            title: _HouseholdSwitcher(session: session, current: household),
            actions: [
              IconButton(
                icon: const Icon(Icons.search_rounded),
                tooltip: 'Procurar'.tr,
                onPressed: () => _search(household),
              ),
              _houseMenu(session, household),
              const NotificationsBell(),
              _myMenu(session, household),
              const SizedBox(width: 4),
            ],
          ),
          body: Column(
            children: [
              _CopyBanner(api: context.read<ApiClient>()),
              Expanded(
                child: wide && navigation
                    ? Row(
                        children: [
                          NavigationRail(
                            selectedIndex: index,
                            onDestinationSelected: select,
                            labelType: NavigationRailLabelType.all,
                            destinations: [
                              for (final s in sections)
                                NavigationRailDestination(
                                  icon: AreaSymbol(s.area),
                                  selectedIcon: AreaSymbol(s.area, selected: true),
                                  label: Text(s.label),
                                ),
                            ],
                          ),
                          const VerticalDivider(width: 1),
                          Expanded(child: inRoom),
                        ],
                      )
                    : inRoom,
              ),
            ],
          ),
          bottomNavigationBar: wide || !navigation
              ? null
              : NavigationBar(
                  selectedIndex: index,
                  onDestinationSelected: select,
                  destinations: [
                    for (final s in sections)
                      NavigationDestination(
                        icon: AreaSymbol(s.area),
                        selectedIcon: AreaSymbol(s.area, selected: true),
                        // "Recompensas" não cabe num quinto do ecrã com letra grande.
                        label: s.label,
                      ),
                  ],
                ),
        );
      },
    );
  }
}

/// Confirmar "terminar sessão em todos os dispositivos", com a opção de gerar também endereços novos para o
/// calendário subscrito (o de um telemóvel perdido continuaria a mostrar os eventos). Devolve essa escolha.
class _SignOutEverywhereDialog extends StatefulWidget {
  const _SignOutEverywhereDialog();

  @override
  State<_SignOutEverywhereDialog> createState() => _SignOutEverywhereDialogState();
}

class _SignOutEverywhereDialogState extends State<_SignOutEverywhereDialog> {
  var _resetFeeds = true;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('Terminar sessão em todos os dispositivos?'.tr),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Vais ter de entrar outra vez em todos os telemóveis e computadores. '
                  'Útil se perdeste um telemóvel ou entraste num computador que não é teu.'
              .tr,
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          value: _resetFeeds,
          onChanged: (value) => setState(() => _resetFeeds = value ?? false),
          title: Text('Gerar também endereços novos para o calendário subscrito'.tr),
          subtitle: Text('Os calendários que o subscreveram deixam de receber os eventos.'.tr),
        ),
      ],
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: Text('Cancelar'.tr)),
      FilledButton(onPressed: () => Navigator.pop(context, _resetFeeds), child: Text('Terminar sessões'.tr)),
    ],
  );
}

class _HouseholdSwitcher extends StatelessWidget {
  const _HouseholdSwitcher({required this.session, required this.current});

  final SessionController session;
  final HouseholdSummary current;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      tooltip: 'Mudar de casa'.tr,
      onSelected: (id) {
        if (id == '_add') {
          Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const OnboardingScreen(canGoBack: true)));
        } else {
          session.selectHousehold(id);
        }
      },
      itemBuilder: (_) => [
        for (final h in session.households)
          CheckedPopupMenuItem(value: h.id, checked: h.id == current.id, child: Text(h.name)),
        // Os perfis de criança só existem na sua casa.
        if (session.user?.isChildProfile != true) ...[
          const PopupMenuDivider(),
          PopupMenuItem(value: '_add', child: Text('Adicionar casa…'.tr)),
        ],
      ],
      borderRadius: BorderRadius.circular(KubicoRadius.lg),
      // Discreto, para não competir com o título do ecrã: a seta diz que se pode tocar, e a zona de toque tem 48 px.
      child: Container(
        constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // O símbolo do Kubico, para se saber logo em que app se está.
            const ExcludeSemantics(child: KubicoMark(size: 24)),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                current.name,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            const Icon(Icons.arrow_drop_down_rounded, size: 20),
          ],
        ),
      ),
    );
  }
}

/// Uma secção com mais de uma área: um separador para cada. O separador aberto é do ecrã principal ([selected]), para
/// um aviso ou o Hoje poderem abrir as Recompensas diretamente.
class _SectionTabs extends StatefulWidget {
  const _SectionTabs({required this.tabs, required this.selected, required this.onSelected, super.key});

  final List<_Tab> tabs;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  State<_SectionTabs> createState() => _SectionTabsState();
}

class _SectionTabsState extends State<_SectionTabs> with SingleTickerProviderStateMixin {
  late final _controller = TabController(length: widget.tabs.length, initialIndex: widget.selected, vsync: this);

  @override
  void didUpdateWidget(_SectionTabs old) {
    super.didUpdateWidget(old);
    if (widget.selected != _controller.index) _controller.animateTo(widget.selected);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      TabBar(
        controller: _controller,
        onTap: widget.onSelected,
        // Com letra grande, os separadores deslizam em vez de cortar o nome.
        isScrollable: hasLargeText(context),
        tabAlignment: hasLargeText(context) ? TabAlignment.start : null,
        tabs: [for (final t in widget.tabs) Tab(text: t.label)],
      ),
      Expanded(
        child: TabBarView(
          controller: _controller,
          physics: const NeverScrollableScrollPhysics(),
          children: [for (final t in widget.tabs) t.view],
        ),
      ),
    ],
  );
}

/// Sem ligação, os ecrãs abrem com a última cópia guardada (F4-14): esta faixa, na cor de aviso, diz que é uma cópia.
class _CopyBanner extends StatelessWidget {
  const _CopyBanner({required this.api});

  final ApiClient api;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: api.showingCopy,
    builder: (context, copy, _) {
      if (!copy) return const SizedBox.shrink();
      final colors = context.kubico;
      return Semantics(
        liveRegion: true,
        child: Material(
          color: colors.warningContainer,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                Icon(Icons.cloud_off_rounded, color: colors.onWarningContainer),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Sem ligação: estás a ver a última cópia guardada. O que fizeres nas tarefas e nas compras envia-se '
                            'quando houver rede.'
                        .tr,
                    style: TextStyle(color: colors.onWarningContainer),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// O administrador tirou o acesso a todas as áreas a este papel.
class _NoAreas extends StatelessWidget {
  const _NoAreas();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.lock_outline_rounded, size: 48, color: theme.colorScheme.outline),
            const SizedBox(height: 12),
            Text(
              'Ainda não tens nada para ver nesta casa'.tr,
              style: theme.textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 4),
            Text('Pede ao administrador da casa para te dar acesso.'.tr, textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }
}

class _EmptyDetail extends StatelessWidget {
  const _EmptyDetail();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const QuietRoom(HouseRoomKind.shopping),
          const SizedBox(height: 12),
          Text('Escolhe uma lista'.tr, style: theme.textTheme.titleMedium),
        ],
      ),
    );
  }
}
