using System.Security.Claims;
using Kubico.Api.Calendar;
using Kubico.Api.Chores;
using Kubico.Api.Common;
using Kubico.Api.Rewards;
using Kubico.Api.Shopping;
using Kubico.Domain.Households;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Households;

/// <summary>
/// O ecrã Hoje (e o painel de cozinha) num só pedido, em vez de seis (F4-19). Cada parte é a resposta do endpoint da
/// sua área, com as mesmas permissões: o que a pessoa não vê vem a null.
/// </summary>
public sealed record TodayDto(
    object Household,
    object Absences,
    object? Chores,
    object? Calendar,
    object? Lists,
    object? Rewards,
    object? Notes = null,
    object? Payments = null,
    object? Wall = null,
    object? CheckIns = null,
    object? Medications = null,
    object? Savings = null,
    object? School = null,
    object? Pets = null,
    object? Polls = null,
    object? Memories = null,
    bool MeetingDue = false,
    object? Care = null,
    object? Meters = null,
    object? Pantry = null);

public static class TodayEndpoints
{
    public static RouteGroupBuilder MapTodayEndpoints(this RouteGroupBuilder api)
    {
        api.MapGet("/households/{householdId:guid}/today", GetToday)
            .WithTags("Households")
            .RequireAuthorization();
        return api;
    }

    private static async Task<IResult> GetToday(
        Guid householdId,
        ClaimsPrincipal principal,
        KubicoDbContext db,
        HouseholdAccess access,
        TimeProvider clock,
        HttpContext http,
        CancellationToken ct,
        string? audience = null)
    {
        // Não-membros recebem 404, como em todos os endpoints da casa.
        var household = await HouseholdEndpoints.GetHousehold(householdId, principal, db, access, clock, ct);
        if (Value(household) is not { } details)
        {
            return household;
        }

        var house = await db.Households.AsNoTracking().SingleAsync(h => h.Id == householdId, ct);
        var today = house.Today(clock.GetUtcNow());
        var absences = await AbsenceEndpoints.GetAbsences(householdId, principal, db, access, clock, ct);
        var chores = await ChoreEndpoints.GetChores(householdId, null, principal, db, access, ct);
        var calendar = await CalendarEndpoints.GetCalendar(
            householdId, today, today.AddDays(1), principal, db, access, clock, http, ct, audience);
        var lists = await ShoppingEndpoints.GetLists(householdId, principal, db, access, ct);
        var rewards = await RewardEndpoints.GetRewards(householdId, principal, db, access, ct);

        // Os recados da casa (F4-12), para quem vê a área Casa.
        var (_, _, homeError) = await access.RequireAsync(principal.GetUserId(), householdId, HouseholdModule.Home, ModuleAccess.View, ct);
        var notes = homeError is not null
            ? null
            : (await db.HouseNotes.AsNoTracking()
                    .Where(n => n.HouseholdId == householdId && (n.Until == null || n.Until >= today))
                    .OrderByDescending(n => n.CreatedAt)
                    .Take(10)
                    .ToListAsync(ct))
                .Select(n => new Home.NoteDto(n.Id, n.Text, n.Until, n.CreatedByUserId, n.CreatedAt))
                .ToList();

        // Os pagamentos em atraso e os da semana (fase 5E), só os que esta pessoa vê.
        var (viewer, paymentsError) = await Payments.PaymentEndpoints.RequireAsync(
            principal.GetUserId(), householdId, ModuleAccess.View, access, ct);
        // No painel de cozinha (audience=household) não entram os pessoais de quem lá tem a sessão.
        viewer = audience == CalendarEndpoints.HouseholdAudience ? viewer with { UserId = Guid.Empty } : viewer;
        var payments = paymentsError is not null
            ? null
            : (await Payments.PaymentQueries.UpToAsync(db, householdId, viewer, today, today.AddDays(7), ct)).Take(20).ToList();

        // O mural é de todos os membros: os avisos fixados e as duas mensagens mais recentes.
        var wall = await Wall.WallEndpoints.GetWall(householdId, null, 2, principal, db, access, ct);
        var checkIns = await CheckInEndpoints.GetToday(householdId, principal, db, access, clock, ct);
        // As tomas de hoje que são comigo (as minhas e, para os adultos, as das crianças); nunca no painel de cozinha.
        var me = principal.GetUserId();
        var myRole = await db.Memberships.AsNoTracking().Where(m => m.HouseholdId == householdId && m.UserId == me).Select(m => m.Role).SingleAsync(ct);
        // Os meus mealheiros (as crianças veem aqui o que já pouparam).
        var savings = audience == CalendarEndpoints.HouseholdAudience
            ? null
            : await Budget.BudgetEndpoints.GoalsAsync(db, householdId, me, ct);
        var medications = audience == CalendarEndpoints.HouseholdAudience
            ? null
            : await Health.HealthEndpoints.TodayForAsync(db, householdId, me, myRole, today, clock.GetUtcNow(), ct);
        // A escola de hoje: a minha e, para os adultos, a das crianças.
        var school = audience == CalendarEndpoints.HouseholdAudience
            ? null
            : await School.SchoolEndpoints.TodayForAsync(db, householdId, me, myRole, today, ct);

        // Os animais, para quem vê a área Casa.
        var pets = homeError is not null ? null : await Pets.PetEndpoints.TodayForAsync(db, householdId, today, ct);

        // As votações da família são de todos os membros.
        var polls = await Polls.PollEndpoints.TodayForAsync(db, householdId, clock.GetUtcNow(), ct);

        // As fotografias e memórias deste dia noutros anos.
        var memories = await Wall.MemoryEndpoints.OnThisDayAsync(db, householdId, today, ct);

        // A reunião da semana, no dia marcado e enquanto não se fez, para os adultos.
        var meetingDue = audience != CalendarEndpoints.HouseholdAudience && myRole.CanManageContent()
            && await Planning.MeetingEndpoints.IsDueTodayAsync(db, house, today, ct);

        // Quem fica com as crianças, desde a véspera: a própria pessoa e os adultos.
        var care = audience == CalendarEndpoints.HouseholdAudience
            ? null
            : await Care.CareEndpoints.TodayForAsync(db, householdId, me, myRole, clock.GetUtcNow(), ct);

        // As leituras dos contadores que estão na altura de fazer, para quem vê as Despesas (as crianças nunca, como nos pagamentos).
        var meters = audience == CalendarEndpoints.HouseholdAudience || paymentsError is not null
            ? null
            : await Meters.MeterEndpoints.TodayForAsync(db, householdId, today, ct);

        // O que está a acabar o prazo, para quem vê as Refeições.
        var (_, _, mealsError) = await access.RequireAsync(me, householdId, HouseholdModule.Meals, ModuleAccess.View, ct);
        var pantry = mealsError is not null ? null : await Meals.PantryEndpoints.TodayForAsync(db, householdId, today, ct);

        return Results.Ok(new TodayDto(
            details, Value(absences) ?? Array.Empty<object>(), Value(chores), Value(calendar), Value(lists), Value(rewards), notes, payments,
            Value(wall), Value(checkIns), medications, savings, school, pets, polls, memories, meetingDue, care, meters, pantry));
    }

    /// <summary>O conteúdo de uma resposta 200; null para as outras (sem acesso à área).</summary>
    private static object? Value(IResult result) =>
        result is IStatusCodeHttpResult { StatusCode: 200 } and IValueHttpResult { Value: var value } ? value : null;
}
