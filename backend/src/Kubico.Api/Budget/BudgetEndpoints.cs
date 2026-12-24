using System.ComponentModel.DataAnnotations;
using System.Globalization;
using System.Security.Claims;
using Kubico.Api.Common;
using Kubico.Api.Notifications;
using Kubico.Api.Realtime;
using Kubico.Domain.Budget;
using Kubico.Domain.Households;
using Kubico.Domain.Notifications;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Budget;

public record CategorySpendingDto(SpendingCategory Category, int SpentCents, int? LimitCents);

public record BudgetDto(DateOnly Month, IReadOnlyList<CategorySpendingDto> Categories, int SpentCents, int? LimitCents);

public record LimitRequest(SpendingCategory Category, [property: Range(0, 100_000_000)] int? MonthlyCents);

public record SaveLimitsRequest(IReadOnlyList<LimitRequest> Limits);

public record SavingsMovementDto(Guid Id, Guid UserId, int AmountCents, string? Note, DateOnly Date);

public record SavingsGoalDto(
    Guid Id, string Name, int TargetCents, int SavedCents, Guid? OwnerUserId, DateOnly? Deadline,
    IReadOnlyList<SavingsMovementDto> Recent);

public record SaveGoalRequest(
    Guid? Id,
    [property: Required, StringLength(SavingsGoal.MaxName)] string Name,
    [property: Range(1, 100_000_000)] int TargetCents,
    Guid? OwnerUserId = null,
    DateOnly? Deadline = null);

public record MovementRequest(
    Guid? Id,
    [property: Range(-100_000_000, 100_000_000)] int AmountCents,
    [property: StringLength(SavingsMovement.MaxNote)] string? Note = null);

/// <summary>
/// Orçamento do mês e poupança (área Despesas). O gasto de cada categoria é a soma das despesas desse mês (o total
/// pago, não as partes); os limites por mês e os objetivos são de quem gere as Despesas, e pôr ou tirar dinheiro de um
/// objetivo pede usar. Cada pessoa vê sempre os seus mealheiros (as crianças, que não veem as Despesas, também).
/// </summary>
public static class BudgetEndpoints
{
    private static readonly CultureInfo Portuguese = CultureInfo.GetCultureInfo("pt-PT");

    public static RouteGroupBuilder MapBudgetEndpoints(this RouteGroupBuilder api)
    {
        var group = api.MapGroup("/households/{householdId:guid}")
            .WithTags("Budget")
            .RequireAuthorization();

        group.MapGet("/budget", GetBudget);
        group.MapPut("/budget/limits", SaveLimits);
        group.MapGet("/savings", GetSavings);
        group.MapPost("/savings", CreateGoal);
        group.MapPut("/savings/{goalId:guid}", UpdateGoal);
        group.MapDelete("/savings/{goalId:guid}", DeleteGoal);
        group.MapPost("/savings/{goalId:guid}/movements", AddMovement);
        return api;
    }

    private static async Task<IResult> GetBudget(
        Guid householdId, string? month, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        TimeProvider clock, CancellationToken ct)
    {
        var (_, _, error) = await access.RequireAsync(principal.GetUserId(), householdId, HouseholdModule.Expenses, ModuleAccess.View, ct);
        if (error is not null)
        {
            return error;
        }

        DateOnly first;
        if (month is null)
        {
            var household = await db.Households.AsNoTracking().SingleAsync(h => h.Id == householdId, ct);
            var today = household.Today(clock.GetUtcNow());
            first = new DateOnly(today.Year, today.Month, 1);
        }
        else if (!DateOnly.TryParseExact($"{month}-01", "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out first)
                 || !SupportedDates.IsSupported(first))
        {
            return Results.ValidationProblem(new Dictionary<string, string[]> { ["month"] = ["Escolhe um mês como 2026-12."] });
        }

        return Results.Ok(await BudgetOfAsync(db, householdId, first, ct));
    }

    public static async Task<BudgetDto> BudgetOfAsync(KubicoDbContext db, Guid householdId, DateOnly first, CancellationToken ct)
    {
        var spent = await SpentAsync(db, householdId, first, ct);
        var limits = await db.BudgetLimits.AsNoTracking().Where(l => l.HouseholdId == householdId)
            .ToDictionaryAsync(l => l.Category, l => l.MonthlyCents, ct);
        var categories = Enum.GetValues<SpendingCategory>()
            .Where(c => spent.ContainsKey(c) || limits.ContainsKey(c))
            .Select(c => new CategorySpendingDto(c, spent.GetValueOrDefault(c), limits.TryGetValue(c, out var l) ? l : null))
            .OrderByDescending(c => c.LimitCents is { } limit && limit > 0 ? (double)c.SpentCents / limit : -1)
            .ThenByDescending(c => c.SpentCents)
            .ToList();
        return new BudgetDto(first, categories, spent.Values.Sum(), limits.Count == 0 ? null : limits.Values.Sum());
    }

    /// <summary>O que se gastou em cada categoria nesse mês (as despesas sem categoria contam em "Outros").</summary>
    private static async Task<Dictionary<SpendingCategory, int>> SpentAsync(
        KubicoDbContext db, Guid householdId, DateOnly first, CancellationToken ct)
    {
        var end = first.AddMonths(1);
        var expenses = await db.Expenses.AsNoTracking()
            .Where(e => e.HouseholdId == householdId && e.Date >= first && e.Date < end)
            .Select(e => new { e.Category, e.AmountCents })
            .ToListAsync(ct);
        return expenses
            .GroupBy(e => SpendingCategories.Of(e.Category))
            .ToDictionary(g => g.Key, g => g.Sum(e => e.AmountCents));
    }

    private static async Task<IResult> SaveLimits(
        Guid householdId, SaveLimitsRequest request, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        var (_, _, error) = await access.RequireAsync(principal.GetUserId(), householdId, HouseholdModule.Expenses, ModuleAccess.Manage, ct);
        if (error is not null)
        {
            return error;
        }

        var now = clock.GetUtcNow();
        var existing = await db.BudgetLimits.Where(l => l.HouseholdId == householdId).ToDictionaryAsync(l => l.Category, ct);
        foreach (var limit in request.Limits.GroupBy(l => l.Category).Select(g => g.Last()))
        {
            var current = existing.GetValueOrDefault(limit.Category);
            if (limit.MonthlyCents is not { } cents || cents == 0)
            {
                if (current is not null)
                {
                    db.BudgetLimits.Remove(current);
                }
            }
            else if (current is null)
            {
                db.BudgetLimits.Add(new BudgetLimit { HouseholdId = householdId, Category = limit.Category, MonthlyCents = cents, UpdatedAt = now });
            }
            else
            {
                (current.MonthlyCents, current.UpdatedAt) = (cents, now);
            }
        }

        await db.SaveChangesAsync(ct);
        await notifier.ExpensesChanged(householdId, ct);
        var household = await db.Households.AsNoTracking().SingleAsync(h => h.Id == householdId, ct);
        var today = household.Today(now);
        return Results.Ok(await BudgetOfAsync(db, householdId, new DateOnly(today.Year, today.Month, 1), ct));
    }

    /// <summary>
    /// Depois de gravar uma despesa: se a categoria passou os 80 % ou o limite do mês corrente, avisa quem gere as
    /// Despesas, uma vez por categoria, mês e nível (reservado com índice único).
    /// </summary>
    public static async Task CheckAlertsAsync(
        KubicoDbContext db, HouseholdAccess access, NotificationService notifications, Guid householdId, Guid actor,
        string? category, DateOnly date, DateTimeOffset now, CancellationToken ct)
    {
        var which = SpendingCategories.Of(category);
        var limit = await db.BudgetLimits.AsNoTracking().SingleOrDefaultAsync(l => l.HouseholdId == householdId && l.Category == which, ct);
        var household = await db.Households.AsNoTracking().SingleAsync(h => h.Id == householdId, ct);
        var today = household.Today(now);
        var first = new DateOnly(today.Year, today.Month, 1);
        if (limit is null || limit.MonthlyCents <= 0 || date < first || date >= first.AddMonths(1))
        {
            return;
        }

        var spent = (await SpentAsync(db, householdId, first, ct)).GetValueOrDefault(which);
        var percent = (int)Math.Min(spent * 100L / limit.MonthlyCents, 999);
        int? reached = null;
        foreach (var level in new[] { 80, 100 }.Where(l => percent >= l))
        {
            var alert = new BudgetAlert { HouseholdId = householdId, Category = which, Month = first, Percent = level, SentAt = now };
            db.BudgetAlerts.Add(alert);
            try
            {
                await db.SaveChangesAsync(ct);
                reached = level;
            }
            catch (DbUpdateException e) when (ApiExceptionHandler.IsUniqueViolation(e))
            {
                db.Entry(alert).State = EntityState.Detached;
            }
        }

        if (reached is null)
        {
            return;
        }

        var name = which.Label();
        var title = reached == 100
            ? $"Orçamento de {name}: passou o limite do mês"
            : $"Orçamento de {name}: já vão {percent} % do mês";
        var managers = await access.MembersWithAsync(householdId, HouseholdModule.Expenses, ModuleAccess.Manage, ct);
        await notifications.NotifyAsync(
            householdId, managers, actor, NotificationKind.BudgetAlert, title,
            $"Gasto: {Euros(spent)} · Limite: {Euros(limit.MonthlyCents)}", null, ct);
    }

    private static async Task<IResult> GetSavings(
        Guid householdId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access, CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var (role, error) = await access.RequireMemberAsync(userId, householdId, ct);
        if (error is not null)
        {
            return error;
        }

        var seesAll = await access.GetAccessAsync(householdId, role!.Value, HouseholdModule.Expenses, ct) >= ModuleAccess.View;
        return Results.Ok(await GoalsAsync(db, householdId, seesAll ? null : userId, ct));
    }

    /// <summary>Os objetivos da casa (com <paramref name="onlyOf"/>, só os mealheiros dessa pessoa).</summary>
    public static async Task<List<SavingsGoalDto>> GoalsAsync(KubicoDbContext db, Guid householdId, Guid? onlyOf, CancellationToken ct)
    {
        var goals = await db.SavingsGoals.AsNoTracking()
            .Where(g => g.HouseholdId == householdId && (onlyOf == null || g.OwnerUserId == onlyOf))
            .OrderBy(g => g.OwnerUserId != null)
            .ThenBy(g => g.CreatedAt)
            .ToListAsync(ct);
        var ids = goals.Select(g => g.Id).ToList();
        var movements = await db.SavingsMovements.AsNoTracking()
            .Where(m => ids.Contains(m.GoalId))
            .ToListAsync(ct);
        return goals.Select(g =>
        {
            var mine = movements.Where(m => m.GoalId == g.Id).ToList();
            return new SavingsGoalDto(
                g.Id, g.Name, g.TargetCents, mine.Sum(m => m.AmountCents), g.OwnerUserId, g.Deadline,
                [.. mine.OrderByDescending(m => m.CreatedAt).ThenByDescending(m => m.Date).Take(5)
                    .Select(m => new SavingsMovementDto(m.Id, m.UserId, m.AmountCents, m.Note, m.Date))]);
        }).ToList();
    }

    private static async Task<IResult> CreateGoal(
        Guid householdId, SaveGoalRequest request, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var (_, _, error) = await access.RequireAsync(userId, householdId, HouseholdModule.Expenses, ModuleAccess.Manage, ct);
        if (error is not null)
        {
            return error;
        }

        if (await CreateOnce.FindAsync(db.SavingsGoals, request.Id, householdId, g => g.Id, ct) is { } repeated)
        {
            return repeated;
        }

        if (await ValidateAsync(db, householdId, request, ct) is { } invalid)
        {
            return invalid;
        }

        var now = clock.GetUtcNow();
        var goal = new SavingsGoal
        {
            Id = request.Id ?? Guid.NewGuid(), HouseholdId = householdId, CreatedByUserId = userId, CreatedAt = now,
        };
        Apply(goal, request, now);
        db.SavingsGoals.Add(goal);
        if (await CreateOnce.SaveAsync(db, db.SavingsGoals, request.Id, householdId, g => g.Id, ct) is { } raced)
        {
            return raced;
        }

        await notifier.SavingsChanged(householdId, ct);
        return Results.Created($"/api/households/{householdId}/savings/{goal.Id}", (await GoalsAsync(db, householdId, null, ct)).Single(g => g.Id == goal.Id));
    }

    private static async Task<IResult> UpdateGoal(
        Guid householdId, Guid goalId, SaveGoalRequest request, ClaimsPrincipal principal, KubicoDbContext db,
        HouseholdAccess access, HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        var (_, _, error) = await access.RequireAsync(principal.GetUserId(), householdId, HouseholdModule.Expenses, ModuleAccess.Manage, ct);
        if (error is not null)
        {
            return error;
        }

        var goal = await db.SavingsGoals.SingleOrDefaultAsync(g => g.Id == goalId && g.HouseholdId == householdId, ct);
        if (goal is null)
        {
            return Results.NotFound();
        }

        if (await ValidateAsync(db, householdId, request, ct) is { } invalid)
        {
            return invalid;
        }

        Apply(goal, request, clock.GetUtcNow());
        await db.SaveChangesAsync(ct);
        await notifier.SavingsChanged(householdId, ct);
        return Results.Ok((await GoalsAsync(db, householdId, null, ct)).Single(g => g.Id == goal.Id));
    }

    private static async Task<IResult> DeleteGoal(
        Guid householdId, Guid goalId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, CancellationToken ct)
    {
        var (_, _, error) = await access.RequireAsync(principal.GetUserId(), householdId, HouseholdModule.Expenses, ModuleAccess.Manage, ct);
        if (error is not null)
        {
            return error;
        }

        var goal = await db.SavingsGoals.SingleOrDefaultAsync(g => g.Id == goalId && g.HouseholdId == householdId, ct);
        if (goal is null)
        {
            return Results.NotFound();
        }

        db.SavingsGoals.Remove(goal);
        await db.SaveChangesAsync(ct);
        await notifier.SavingsChanged(householdId, ct);
        return Results.NoContent();
    }

    /// <summary>Pôr (valor positivo) ou tirar (negativo) dinheiro de um objetivo; nunca fica abaixo de zero.</summary>
    private static async Task<IResult> AddMovement(
        Guid householdId, Guid goalId, MovementRequest request, ClaimsPrincipal principal, KubicoDbContext db,
        HouseholdAccess access, HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var (_, _, error) = await access.RequireAsync(userId, householdId, HouseholdModule.Expenses, ModuleAccess.Participate, ct);
        if (error is not null)
        {
            return error;
        }

        var goal = await db.SavingsGoals.SingleOrDefaultAsync(g => g.Id == goalId && g.HouseholdId == householdId, ct);
        if (goal is null)
        {
            return Results.NotFound();
        }

        if (request.Id is { } id && await db.SavingsMovements.AsNoTracking().SingleOrDefaultAsync(m => m.Id == id, ct) is { } repeated)
        {
            return repeated.GoalId == goalId
                ? Results.Ok((await GoalsAsync(db, householdId, null, ct)).Single(g => g.Id == goalId))
                : Results.Problem(title: "Este pedido já foi usado noutra casa.", statusCode: StatusCodes.Status409Conflict);
        }

        if (request.AmountCents == 0)
        {
            return Results.ValidationProblem(new Dictionary<string, string[]> { ["amountCents"] = ["Diz quanto pões ou tiras."] });
        }

        var saved = await db.SavingsMovements.Where(m => m.GoalId == goalId).SumAsync(m => (int?)m.AmountCents, ct) ?? 0;
        if (saved + request.AmountCents < 0)
        {
            return Results.ValidationProblem(new Dictionary<string, string[]>
            {
                ["amountCents"] = [$"Só há {Euros(saved)} poupados."],
            });
        }

        var now = clock.GetUtcNow();
        var household = await db.Households.AsNoTracking().SingleAsync(h => h.Id == householdId, ct);
        db.SavingsMovements.Add(new SavingsMovement
        {
            Id = request.Id ?? Guid.NewGuid(), HouseholdId = householdId, GoalId = goalId, UserId = userId,
            AmountCents = request.AmountCents, Note = string.IsNullOrWhiteSpace(request.Note) ? null : request.Note.Trim(),
            Date = household.Today(now), CreatedAt = now,
        });
        // O objetivo faz de cadeado: dois levantamentos ao mesmo tempo não passam os dois.
        db.Touch(goal);
        goal.UpdatedAt = now;
        try
        {
            await db.SaveChangesAsync(ct);
        }
        catch (DbUpdateException e) when (request.Id is not null && ApiExceptionHandler.IsUniqueViolation(e))
        {
            db.ChangeTracker.Clear();
        }

        await notifier.SavingsChanged(householdId, ct);
        return Results.Ok((await GoalsAsync(db, householdId, null, ct)).Single(g => g.Id == goalId));
    }

    private static async Task<IResult?> ValidateAsync(KubicoDbContext db, Guid householdId, SaveGoalRequest request, CancellationToken ct)
    {
        if (string.IsNullOrWhiteSpace(request.Name))
        {
            return Results.ValidationProblem(new Dictionary<string, string[]> { ["name"] = ["Dá um nome ao objetivo."] });
        }

        if (request.OwnerUserId is { } owner
            && !await db.Memberships.AnyAsync(m => m.HouseholdId == householdId && m.UserId == owner, ct))
        {
            return Results.ValidationProblem(new Dictionary<string, string[]> { ["ownerUserId"] = ["Escolhe alguém da casa."] });
        }

        return request.Deadline is { } deadline && !SupportedDates.IsSupported(deadline)
            ? Results.ValidationProblem(new Dictionary<string, string[]> { ["deadline"] = ["Escolhe uma data válida."] })
            : null;
    }

    private static void Apply(SavingsGoal goal, SaveGoalRequest request, DateTimeOffset now)
    {
        goal.Name = request.Name.Trim();
        goal.TargetCents = request.TargetCents;
        goal.OwnerUserId = request.OwnerUserId;
        goal.Deadline = request.Deadline;
        goal.UpdatedAt = now;
    }

    private static string Euros(int cents) => (cents / 100m).ToString("#,##0.00", Portuguese) + " €";
}
