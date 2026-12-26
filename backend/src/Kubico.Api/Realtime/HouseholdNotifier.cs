using Kubico.Api.Calendar;
using Kubico.Api.Calendar.Sync;
using Kubico.Api.Chores;
using Kubico.Api.Households;
using Kubico.Api.Rewards;
using Kubico.Api.Shopping;
using Kubico.Domain.Calendar;
using Kubico.Domain.Households;
using Microsoft.AspNetCore.SignalR;

namespace Kubico.Api.Realtime;

/// <summary>Nomes dos eventos enviados aos clientes. Mantidos iguais na app Flutter.</summary>
public static class HouseholdEvents
{
    public const string ShoppingListUpserted = "ShoppingListUpserted";
    public const string ShoppingListDeleted = "ShoppingListDeleted";
    public const string ShoppingItemUpserted = "ShoppingItemUpserted";
    public const string ShoppingItemDeleted = "ShoppingItemDeleted";

    /// <summary>Vários artigos de uma lista saíram de uma vez (limpar o carrinho): leva o id da lista e os dos artigos.</summary>
    public const string ShoppingItemsDeleted = "ShoppingItemsDeleted";

    /// <summary>A ordem nova dos artigos de uma lista (arrastar): leva o id da lista e os dos artigos, por ordem.</summary>
    public const string ShoppingItemsReordered = "ShoppingItemsReordered";

    /// <summary>A ordem nova das listas da casa: leva os ids, por ordem.</summary>
    public const string ShoppingListsReordered = "ShoppingListsReordered";
    public const string ChoreUpserted = "ChoreUpserted";
    public const string ChoreDeleted = "ChoreDeleted";
    public const string CalendarEventUpserted = "CalendarEventUpserted";
    public const string CalendarEventDeleted = "CalendarEventDeleted";

    /// <summary>Vários eventos saíram de uma vez (uma série e as suas exceções): leva os ids.</summary>
    public const string CalendarEventsDeleted = "CalendarEventsDeleted";

    /// <summary>Mudou algo no calendário que não se diz o que é (eventos de alguém): só leva o id da casa, e a app volta a pedir.</summary>
    public const string CalendarChanged = "CalendarChanged";
    public const string RewardUpserted = "RewardUpserted";
    public const string RewardDeleted = "RewardDeleted";
    public const string RedemptionUpserted = "RedemptionUpserted";
    public const string RedemptionDeleted = "RedemptionDeleted";

    /// <summary>Refeições (F4-09): uma receita mudou ou saiu; um dia do plano mudou (vai o dia, o que lá está ou null).</summary>
    public const string RecipeUpserted = "RecipeUpserted";
    public const string RecipeDeleted = "RecipeDeleted";
    public const string MealPlanChanged = "MealPlanChanged";
    public const string PantryChanged = "PantryChanged";

    /// <summary>Despesas (F4-10): mudou uma despesa ou um acerto; a app volta a pedir o resumo (os saldos mudam).</summary>
    public const string ExpensesChanged = "ExpensesChanged";

    /// <summary>
    /// Pagamentos (fase 5E): mudou um pagamento ou um vencimento; a app volta a pedir. Só leva o id da casa: os da casa
    /// vão para quem vê as Despesas, os pessoais só para o canal do dono.
    /// </summary>
    public const string PaymentsChanged = "PaymentsChanged";

    /// <summary>A área Casa (F4-07, F4-12, F4-13): mudou um equipamento, documento, recado ou contacto.</summary>
    public const string HomeChanged = "HomeChanged";
    public const string PollsChanged = "PollsChanged";
    public const string PlanningChanged = "PlanningChanged";
    public const string CareChanged = "CareChanged";
    public const string PetsChanged = "PetsChanged";
    public const string MetersChanged = "MetersChanged";
    public const string WallChanged = "WallChanged";
    public const string CheckInsChanged = "CheckInsChanged";
    public const string HealthChanged = "HealthChanged";
    public const string SavingsChanged = "SavingsChanged";
    public const string SchoolChanged = "SchoolChanged";

    /// <summary>
    /// Mudaram os pontos ganhos (uma tarefa feita, não aceite, desfeita ou apagada): os saldos, a mesada e as
    /// estatísticas voltam a ler-se. Vai para a casa toda, só com o id da casa. Assim a app não tem de os voltar a pedir
    /// a cada <c>ChoreUpserted</c> (mudar o título de uma tarefa não mexe nos pontos).
    /// </summary>
    public const string PointsChanged = "PointsChanged";

    /// <summary>Mudou a mesada de alguém (valores, ou um período pago). Leva o id da pessoa.</summary>
    public const string AllowanceChanged = "AllowanceChanged";
    public const string MemberUpserted = "MemberUpserted";
    public const string AbsenceUpserted = "AbsenceUpserted";
    public const string AbsenceDeleted = "AbsenceDeleted";

    /// <summary>Alguém saiu ou foi tirado da casa. Vai também para o canal pessoal dessa pessoa.</summary>
    public const string MemberDeleted = "MemberDeleted";

    /// <summary>A casa foi apagada (saiu o último membro com conta). Leva o id e o nome; vai para o canal de cada membro.</summary>
    public const string HouseholdDeleted = "HouseholdDeleted";

    /// <summary>Um aviso pessoal novo (vai só para o canal da pessoa, não para a casa toda).</summary>
    public const string NotificationCreated = "NotificationCreated";

    /// <summary>O administrador mudou o que cada papel pode fazer: as apps voltam a ler as permissões.</summary>
    public const string PermissionsChanged = "PermissionsChanged";

    /// <summary>Uma ligação a um calendário externo mudou (estado, última sincronização). Só para o dono.</summary>
    public const string CalendarConnectionUpserted = "CalendarConnectionUpserted";
    public const string CalendarConnectionDeleted = "CalendarConnectionDeleted";
}

/// <summary>
/// Avisa as apps das alterações em tempo real. As alterações ao calendário também pedem uma sincronização com os
/// calendários externos ligados. Para as apps não terem de voltar a pedir listas inteiras: cada alteração aos artigos
/// vai seguida do <c>ShoppingListUpserted</c> com as contagens novas (<c>ShoppingEndpoints.NotifyCountsAsync</c>), e o
/// que sai de uma vez (limpar o carrinho, uma série com exceções) vai numa só mensagem.
/// </summary>
public class HouseholdNotifier(IHubContext<HouseholdHub> hub, HouseholdGroups groups, CalendarSyncTrigger calendarSync)
{
    /// <summary>
    /// Os envios acontecem depois de gravar: se o pedido for cancelado nesse momento (a app perdeu a rede), a alteração
    /// já está feita e os outros aparelhos têm de saber. Por isso não seguem o cancelamento do pedido, só um prazo
    /// próprio de alguns segundos.
    /// </summary>
    internal static CancellationToken AfterCommit() =>
        new CancellationTokenSource(TimeSpan.FromSeconds(5)).Token;

    public Task ShoppingListUpserted(Guid householdId, ShoppingListDto list, CancellationToken ct) =>
        Area(householdId, HouseholdModule.Shopping).SendAsync(HouseholdEvents.ShoppingListUpserted, list, AfterCommit());

    public Task ShoppingListDeleted(Guid householdId, Guid listId, CancellationToken ct) =>
        Area(householdId, HouseholdModule.Shopping).SendAsync(HouseholdEvents.ShoppingListDeleted, listId, AfterCommit());

    public Task ShoppingItemUpserted(Guid householdId, ShoppingItemDto item, CancellationToken ct) =>
        Area(householdId, HouseholdModule.Shopping).SendAsync(HouseholdEvents.ShoppingItemUpserted, item, AfterCommit());

    public Task ShoppingItemDeleted(Guid householdId, Guid listId, Guid itemId, CancellationToken ct) =>
        Area(householdId, HouseholdModule.Shopping).SendAsync(HouseholdEvents.ShoppingItemDeleted, listId, itemId, AfterCommit());

    /// <summary>Uma mensagem só (em vez de uma por artigo); com um só artigo, vai o <c>ShoppingItemDeleted</c> de sempre.</summary>
    public Task ShoppingItemsDeleted(Guid householdId, Guid listId, IReadOnlyCollection<Guid> itemIds, CancellationToken ct) =>
        itemIds.Count switch
        {
            0 => Task.CompletedTask,
            1 => ShoppingItemDeleted(householdId, listId, itemIds.Single(), ct),
            _ => Area(householdId, HouseholdModule.Shopping).SendAsync(HouseholdEvents.ShoppingItemsDeleted, listId, itemIds, ct),
        };

    public Task ShoppingItemsReordered(Guid householdId, Guid listId, IReadOnlyList<Guid> itemIds, CancellationToken ct) =>
        Area(householdId, HouseholdModule.Shopping).SendAsync(HouseholdEvents.ShoppingItemsReordered, listId, itemIds, AfterCommit());

    public Task ShoppingListsReordered(Guid householdId, IReadOnlyList<Guid> listIds, CancellationToken ct) =>
        Area(householdId, HouseholdModule.Shopping).SendAsync(HouseholdEvents.ShoppingListsReordered, listIds, AfterCommit());

    public Task ChoreUpserted(Guid householdId, ChoreDto chore, CancellationToken ct) =>
        Area(householdId, HouseholdModule.Chores).SendAsync(HouseholdEvents.ChoreUpserted, chore, AfterCommit());

    public Task ChoreDeleted(Guid householdId, Guid choreId, CancellationToken ct) =>
        Area(householdId, HouseholdModule.Chores).SendAsync(HouseholdEvents.ChoreDeleted, choreId, AfterCommit());

    /// <summary>
    /// Um evento da casa vai para quem vê o calendário; um de alguém vai só para o dono. Os outros recebem um aviso sem
    /// dados quando muda o que veem: um "ocupado", ou um evento que era da casa (<paramref name="before"/>).
    /// </summary>
    public async Task CalendarEventUpserted(
        Guid householdId, CalendarEventDto calendarEvent, CancellationToken ct, EventVisibility? before = null)
    {
        calendarSync.Request(householdId);
        await (calendarEvent.OwnerUserId is { } owner ? User(owner) : Area(householdId, HouseholdModule.Calendar))
            .SendAsync(HouseholdEvents.CalendarEventUpserted, calendarEvent, AfterCommit());
        if (calendarEvent.OwnerUserId is null
            ? before == EventVisibility.Busy
            : calendarEvent.Visibility == EventVisibility.Busy || before is EventVisibility.Household or EventVisibility.Busy)
        {
            await CalendarChanged(householdId);
        }
    }

    /// <summary>
    /// Uma mensagem só (em vez de uma por evento); com um só, vai o <c>CalendarEventDeleted</c> de sempre. Os ids do que
    /// era de alguém só vão para o dono.
    /// </summary>
    public async Task CalendarEventsDeleted(Guid householdId, IReadOnlyCollection<CalendarEvent> events, CancellationToken ct)
    {
        if (events.Count == 0)
        {
            return;
        }

        calendarSync.Request(householdId);
        foreach (var group in events.GroupBy(e => e.OwnerUserId))
        {
            var to = group.Key is { } owner ? User(owner) : Area(householdId, HouseholdModule.Calendar);
            var ids = group.Select(e => e.Id).Distinct().ToList();
            await (ids.Count == 1
                ? to.SendAsync(HouseholdEvents.CalendarEventDeleted, ids[0], AfterCommit())
                : to.SendAsync(HouseholdEvents.CalendarEventsDeleted, ids, AfterCommit()));
        }

        if (events.Any(e => e.Visibility == EventVisibility.Busy))
        {
            await CalendarChanged(householdId);
        }
    }

    /// <summary>Mudou algo que só esta pessoa vê no calendário (o seu lembrete): os outros aparelhos dela voltam a ler.</summary>
    public Task MyCalendarChanged(Guid householdId, Guid userId) =>
        User(userId).SendAsync(HouseholdEvents.CalendarChanged, householdId, AfterCommit());

    /// <summary>Mudou um calendário de fora: só quem o vê volta a ler. Não pede uma sincronização, que ele não vai para lado nenhum.</summary>
    public Task OutsideCalendarsChanged(Guid householdId, Guid? onlyFor) =>
        onlyFor is { } owner ? MyCalendarChanged(householdId, owner) : CalendarChanged(householdId);

    private Task CalendarChanged(Guid householdId) =>
        Area(householdId, HouseholdModule.Calendar).SendAsync(HouseholdEvents.CalendarChanged, householdId, AfterCommit());

    public Task PointsChanged(Guid householdId, CancellationToken ct) =>
        Group(householdId).SendAsync(HouseholdEvents.PointsChanged, householdId, AfterCommit());

    public Task AbsenceUpserted(Guid householdId, AbsenceDto absence, CancellationToken ct) =>
        Group(householdId).SendAsync(HouseholdEvents.AbsenceUpserted, absence, AfterCommit());

    public Task AbsenceDeleted(Guid householdId, Guid absenceId, CancellationToken ct) =>
        Group(householdId).SendAsync(HouseholdEvents.AbsenceDeleted, absenceId, AfterCommit());

    /// <summary>
    /// O papel pode ter mudado: as ligações da pessoa passam primeiro para os grupos das áreas que vê agora. Vai para
    /// a casa toda, por isso sem a data de nascimento (quem gere os perfis lê-a da casa).
    /// </summary>
    public async Task MemberUpserted(Guid householdId, MemberDto member, CancellationToken ct)
    {
        await groups.RefreshAsync(householdId, ct, member.UserId);
        await Group(householdId).SendAsync(HouseholdEvents.MemberUpserted, householdId, member with { BirthDate = null }, AfterCommit());
    }

    /// <summary>Depois de avisar, as ligações de quem saiu deixam os grupos da casa.</summary>
    public async Task MemberDeleted(Guid householdId, Guid userId, CancellationToken ct)
    {
        await Group(householdId).SendAsync(HouseholdEvents.MemberDeleted, householdId, userId, AfterCommit());
        await User(userId).SendAsync(HouseholdEvents.MemberDeleted, householdId, userId, AfterCommit());
        await groups.RefreshAsync(householdId, ct, userId);
    }

    /// <summary>A casa foi apagada: cada membro (também os perfis de criança, noutros aparelhos) fica a saber.</summary>
    public async Task HouseholdDeleted(Guid householdId, string name, IEnumerable<Guid> memberIds, CancellationToken ct)
    {
        foreach (var userId in memberIds)
        {
            await User(userId).SendAsync(HouseholdEvents.HouseholdDeleted, householdId, name, AfterCommit());
        }
    }

    public async Task PermissionsChanged(Guid householdId, CancellationToken ct)
    {
        await groups.RefreshAsync(householdId, ct);
        await Group(householdId).SendAsync(HouseholdEvents.PermissionsChanged, householdId, AfterCommit());
    }

    public Task CalendarConnectionUpserted(Guid userId, CalendarConnectionDto connection, CancellationToken ct) =>
        User(userId).SendAsync(HouseholdEvents.CalendarConnectionUpserted, connection, AfterCommit());

    public Task CalendarConnectionDeleted(Guid userId, Guid householdId, Guid connectionId, CancellationToken ct) =>
        User(userId).SendAsync(HouseholdEvents.CalendarConnectionDeleted, householdId, connectionId, AfterCommit());

    public Task RewardUpserted(Guid householdId, RewardDto reward, CancellationToken ct) =>
        Area(householdId, HouseholdModule.Rewards).SendAsync(HouseholdEvents.RewardUpserted, reward, AfterCommit());

    public Task RewardDeleted(Guid householdId, Guid rewardId, CancellationToken ct) =>
        Area(householdId, HouseholdModule.Rewards).SendAsync(HouseholdEvents.RewardDeleted, rewardId, AfterCommit());

    public Task RedemptionUpserted(Guid householdId, RedemptionDto redemption, CancellationToken ct) =>
        Area(householdId, HouseholdModule.Rewards).SendAsync(HouseholdEvents.RedemptionUpserted, redemption, AfterCommit());

    public Task AllowanceChanged(Guid householdId, Guid userId, CancellationToken ct) =>
        Area(householdId, HouseholdModule.Rewards).SendAsync(HouseholdEvents.AllowanceChanged, userId, AfterCommit());

    public Task RedemptionDeleted(Guid householdId, Guid redemptionId, CancellationToken ct) =>
        Area(householdId, HouseholdModule.Rewards).SendAsync(HouseholdEvents.RedemptionDeleted, redemptionId, AfterCommit());

    public Task RecipeUpserted(Guid householdId, Meals.RecipeDto recipe, CancellationToken ct) =>
        Area(householdId, HouseholdModule.Meals).SendAsync(HouseholdEvents.RecipeUpserted, recipe, AfterCommit());

    public Task RecipeDeleted(Guid householdId, Guid recipeId, CancellationToken ct) =>
        Area(householdId, HouseholdModule.Meals).SendAsync(HouseholdEvents.RecipeDeleted, recipeId, AfterCommit());

    /// <summary>Mudou a despensa (sem dados; é da área Refeições).</summary>
    public Task PantryChanged(Guid householdId, CancellationToken ct) =>
        Area(householdId, HouseholdModule.Meals).SendAsync(HouseholdEvents.PantryChanged, householdId, AfterCommit());

    public Task MealPlanChanged(Guid householdId, Meals.MealPlanEntryDto entry, CancellationToken ct) =>
        Area(householdId, HouseholdModule.Meals).SendAsync(HouseholdEvents.MealPlanChanged, entry, AfterCommit());

    public Task ExpensesChanged(Guid householdId, CancellationToken ct) =>
        Area(householdId, HouseholdModule.Expenses).SendAsync(HouseholdEvents.ExpensesChanged, householdId, AfterCommit());

    public Task PaymentsChanged(Guid householdId, Guid? ownerUserId, CancellationToken ct) =>
        (ownerUserId is { } owner ? User(owner) : Area(householdId, HouseholdModule.Expenses))
            .SendAsync(HouseholdEvents.PaymentsChanged, householdId, AfterCommit());

    /// <summary>Mudou um objetivo de poupança ou um mealheiro (sem dados: a casa toda, porque as crianças veem o seu).</summary>
    public Task SavingsChanged(Guid householdId, CancellationToken ct) =>
        Group(householdId).SendAsync(HouseholdEvents.SavingsChanged, householdId, AfterCommit());

    /// <summary>Mudou uma ficha de saúde, um medicamento ou uma toma (sem dados: quem pode ver volta a pedir).</summary>
    public Task HealthChanged(Guid householdId, CancellationToken ct) =>
        Group(householdId).SendAsync(HouseholdEvents.HealthChanged, householdId, AfterCommit());

    /// <summary>Mudou a escola de alguém: horário, trabalhos ou contactos (sem dados: quem pode ver volta a pedir).</summary>
    public Task SchoolChanged(Guid householdId, CancellationToken ct) =>
        Group(householdId).SendAsync(HouseholdEvents.SchoolChanged, householdId, AfterCommit());

    /// <summary>Alguém da casa avisou que chegou (a casa toda vê quem chegou hoje).</summary>
    public Task CheckInsChanged(Guid householdId, CancellationToken ct) =>
        Group(householdId).SendAsync(HouseholdEvents.CheckInsChanged, householdId, AfterCommit());

    /// <summary>O mural mudou (mensagem nova, apagada, fixada ou reação): toda a casa o vê.</summary>
    public Task WallChanged(Guid householdId, CancellationToken ct) =>
        Group(householdId).SendAsync(HouseholdEvents.WallChanged, householdId, AfterCommit());

    /// <summary>Uma votação foi criada, votada, fechada ou apagada (sem dados; é da casa toda).</summary>
    public Task PollsChanged(Guid householdId, CancellationToken ct) =>
        Group(householdId).SendAsync(HouseholdEvents.PollsChanged, householdId, AfterCommit());

    /// <summary>Mudou quem trata de um assunto, ou a reunião da semana (sem dados).</summary>
    public Task PlanningChanged(Guid householdId, CancellationToken ct) =>
        Group(householdId).SendAsync(HouseholdEvents.PlanningChanged, householdId, AfterCommit());

    /// <summary>Mudou quem fica com as crianças, ou a folha (sem dados: quem pode ver volta a pedir).</summary>
    public Task CareChanged(Guid householdId, CancellationToken ct) =>
        Group(householdId).SendAsync(HouseholdEvents.CareChanged, householdId, AfterCommit());

    /// <summary>Mudou um animal: os dados, um cuidado ou uma refeição (sem dados; é da área Casa).</summary>
    public Task PetsChanged(Guid householdId, CancellationToken ct) =>
        Area(householdId, HouseholdModule.Home).SendAsync(HouseholdEvents.PetsChanged, householdId, AfterCommit());

    /// <summary>Mudou um contador ou uma leitura (sem dados; é da área Despesas).</summary>
    public Task MetersChanged(Guid householdId, CancellationToken ct) =>
        Area(householdId, HouseholdModule.Expenses).SendAsync(HouseholdEvents.MetersChanged, householdId, AfterCommit());

    public Task HomeChanged(Guid householdId, CancellationToken ct) =>
        Area(householdId, HouseholdModule.Home).SendAsync(HouseholdEvents.HomeChanged, householdId, AfterCommit());

    private IClientProxy Group(Guid householdId) => hub.Clients.Group(HouseholdHub.GroupName(householdId));

    private IClientProxy Area(Guid householdId, HouseholdModule module) =>
        hub.Clients.Group(HouseholdHub.ModuleGroupName(householdId, module));

    private IClientProxy User(Guid userId) => hub.Clients.Group(HouseholdHub.UserGroupName(userId));
}
