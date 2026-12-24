using System.ComponentModel.DataAnnotations;
using System.Security.Claims;
using Kubico.Api.Activity;
using Kubico.Api.Common;
using Kubico.Api.Realtime;
using Kubico.Domain.Expenses;
using Kubico.Domain.Households;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Expenses;

public record ShareDto(Guid UserId, int AmountCents);

/// <summary>
/// Uma despesa. Com <c>Shares</c>, a parte de cada um (tem de somar o total); sem elas, divide-se em partes iguais
/// por <c>SplitWith</c> (por omissão, quem pagou).
/// </summary>
public record SaveExpenseRequest(
    [property: Required, StringLength(200, MinimumLength = 1)] string Description,
    [property: Range(1, 100_000_000)] int AmountCents,
    Guid PaidByUserId,
    DateOnly Date,
    [property: StringLength(50)] string? Category = null,
    IReadOnlyList<Guid>? SplitWith = null,
    IReadOnlyList<ShareDto>? Shares = null,
    // Só ao criar: repetir o pedido com o mesmo id não duplica (CreateOnce).
    Guid? Id = null);

public record ExpenseDto(
    Guid Id,
    string Description,
    int AmountCents,
    Guid PaidByUserId,
    DateOnly Date,
    string? Category,
    IReadOnlyList<ShareDto> Shares,
    Guid CreatedByUserId,
    DateTimeOffset UpdatedAt);

public record SaveSettlementRequest(
    Guid FromUserId, Guid ToUserId, [property: Range(1, 100_000_000)] int AmountCents, DateOnly Date, Guid? Id = null);

public record SettlementDto(Guid Id, Guid FromUserId, Guid ToUserId, int AmountCents, DateOnly Date, Guid CreatedByUserId);

public record BalanceDto(Guid UserId, int NetCents);

/// <summary>Alguém que já saiu da casa mas continua nas contas (quem apagou a conta já não tem nome).</summary>
public record FormerMemberDto(Guid UserId, string DisplayName);

/// <summary>As despesas recentes, os acertos, o saldo de cada um e quem paga a quem para ficarem acertados.</summary>
public record ExpensesOverviewDto(
    IReadOnlyList<ExpenseDto> Expenses,
    IReadOnlyList<SettlementDto> Settlements,
    IReadOnlyList<BalanceDto> Balances,
    IReadOnlyList<Transfer> Transfers,
    IReadOnlyList<FormerMemberDto> FormerMembers);

/// <summary>
/// Despesas partilhadas (F4-10): ver é <c>View</c>; registar despesas e acertos é <c>Participate</c> (e mudar ou
/// apagar as que registou); <c>Manage</c> muda e apaga todas. Os saldos contam tudo, desde sempre, também os de quem já
/// saiu da casa: esses podem acertar-se, e as despesas em que entram podem corrigir-se.
/// </summary>
public static class ExpenseEndpoints
{
    private const int Recent = 100;

    public static RouteGroupBuilder MapExpenseEndpoints(this RouteGroupBuilder api)
    {
        var household = api.MapGroup("/households/{householdId:guid}")
            .WithTags("Expenses")
            .RequireAuthorization();

        household.MapGet("/expenses", GetOverview);
        household.MapPost("/expenses", CreateExpense);
        household.MapPut("/expenses/{expenseId:guid}", UpdateExpense);
        household.MapDelete("/expenses/{expenseId:guid}", DeleteExpense);
        household.MapPost("/settlements", CreateSettlement);
        household.MapDelete("/settlements/{settlementId:guid}", DeleteSettlement);
        return api;
    }

    private static async Task<IResult> GetOverview(
        Guid householdId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access, CancellationToken ct)
    {
        var (_, _, error) = await access.RequireAsync(principal.GetUserId(), householdId, HouseholdModule.Expenses, ModuleAccess.View, ct);
        if (error is not null)
        {
            return error;
        }

        var expenses = await db.Expenses.AsNoTracking().Where(e => e.HouseholdId == householdId).ToListAsync(ct);
        var settlements = await db.Settlements.AsNoTracking().Where(s => s.HouseholdId == householdId).ToListAsync(ct);
        var balances = ExpenseMath.Balances(expenses, settlements);
        List<ExpenseDto> recentExpenses =
            [.. expenses.OrderByDescending(e => e.Date).ThenByDescending(e => e.CreatedAt).Take(Recent).Select(ToDto)];
        List<SettlementDto> recentSettlements =
            [.. settlements.OrderByDescending(s => s.Date).ThenByDescending(s => s.CreatedAt).Take(Recent).Select(ToDto)];
        var shown = balances.Where(b => b.Value != 0).Select(b => b.Key)
            .Concat(recentExpenses.SelectMany(e => e.Shares.Select(s => s.UserId).Append(e.PaidByUserId)))
            .Concat(recentSettlements.SelectMany(s => new[] { s.FromUserId, s.ToUserId }))
            .Distinct().ToList();
        var former = await db.Users.AsNoTracking()
            .Where(u => shown.Contains(u.Id) && !db.Memberships.Any(m => m.HouseholdId == householdId && m.UserId == u.Id))
            .Select(u => new FormerMemberDto(u.Id, u.DisplayName))
            .ToListAsync(ct);
        return Results.Ok(new ExpensesOverviewDto(
            recentExpenses,
            recentSettlements,
            [.. balances.Where(b => b.Value != 0).OrderByDescending(b => b.Value).Select(b => new BalanceDto(b.Key, b.Value))],
            ExpenseMath.Settle(balances),
            former));
    }

    /// <summary>O saldo de cada pessoa numa casa (positivo: tem a receber; negativo: deve).</summary>
    internal static async Task<Dictionary<Guid, int>> BalancesAsync(KubicoDbContext db, Guid householdId, CancellationToken ct) =>
        ExpenseMath.Balances(
            await db.Expenses.AsNoTracking().Where(e => e.HouseholdId == householdId).ToListAsync(ct),
            await db.Settlements.AsNoTracking().Where(s => s.HouseholdId == householdId).ToListAsync(ct));

    private static async Task<IResult> CreateExpense(
        Guid householdId,
        SaveExpenseRequest request,
        ClaimsPrincipal principal,
        KubicoDbContext db,
        ActivityLog activity,
        HouseholdAccess access,
        HouseholdNotifier notifier,
        Notifications.NotificationService notifications,
        TimeProvider clock,
        CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var (_, _, error) = await access.RequireAsync(userId, householdId, HouseholdModule.Expenses, ModuleAccess.Participate, ct);
        if (error is not null)
        {
            return error;
        }

        if (await CreateOnce.FindAsync(db.Expenses, request.Id, householdId, ToDto, ct) is { } repeated)
        {
            return repeated;
        }

        if (!string.IsNullOrWhiteSpace(request.Category)
            && !Enum.TryParse<Kubico.Domain.Budget.SpendingCategory>(request.Category.Trim(), out _))
        {
            return Results.ValidationProblem(new Dictionary<string, string[]> { ["category"] = ["Escolhe uma das categorias."] });
        }

        if (await SharesAsync(db, householdId, request, new HashSet<Guid>(), ct) is not { } shares)
        {
            return Invalid();
        }

        var now = clock.GetUtcNow();
        var expense = new Expense
        {
            Id = request.Id ?? Guid.NewGuid(), HouseholdId = householdId, Description = request.Description.Trim(),
            CreatedByUserId = userId, CreatedAt = now,
        };
        Apply(expense, request, shares, now);
        db.Expenses.Add(expense);
        activity.Capture(householdId, userId, HouseholdModule.Expenses,
            $"registou «{expense.Description}» ({Euros(expense.AmountCents)})", undoable: false, access: ModuleAccess.Participate);
        if (await CreateOnce.SaveAsync(db, db.Expenses, request.Id, householdId, ToDto, ct) is { } first)
        {
            return first;
        }

        await notifier.ExpensesChanged(householdId, ct);
        await Budget.BudgetEndpoints.CheckAlertsAsync(db, access, notifications, householdId, userId, expense.Category, expense.Date, now, ct);
        return Results.Created($"/api/households/{householdId}/expenses/{expense.Id}", ToDto(expense));
    }

    private static async Task<IResult> UpdateExpense(
        Guid householdId,
        Guid expenseId,
        SaveExpenseRequest request,
        ClaimsPrincipal principal,
        KubicoDbContext db,
        ActivityLog activity,
        HouseholdAccess access,
        HouseholdNotifier notifier,
        Notifications.NotificationService notifications,
        TimeProvider clock,
        CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var (_, level, error) = await access.RequireAsync(userId, householdId, HouseholdModule.Expenses, ModuleAccess.Participate, ct);
        if (error is not null)
        {
            return error;
        }

        var expense = await db.Expenses.SingleOrDefaultAsync(e => e.Id == expenseId && e.HouseholdId == householdId, ct);
        if (expense is null)
        {
            return Results.NotFound();
        }

        if (level < ModuleAccess.Manage && expense.CreatedByUserId != userId)
        {
            return Results.Forbid();
        }

        if (await LinkedPaymentAsync(db, expense.Id, ct) is { } linked)
        {
            return linked;
        }

        if (!string.IsNullOrWhiteSpace(request.Category)
            && !Enum.TryParse<Kubico.Domain.Budget.SpendingCategory>(request.Category.Trim(), out _))
        {
            return Results.ValidationProblem(new Dictionary<string, string[]> { ["category"] = ["Escolhe uma das categorias."] });
        }

        // Quem já estava na despesa pode continuar nela, mesmo que tenha saído da casa.
        var already = expense.Shares.Select(s => s.UserId).Append(expense.PaidByUserId).ToHashSet();
        if (await SharesAsync(db, householdId, request, already, ct) is not { } shares)
        {
            return Invalid();
        }

        Apply(expense, request, shares, clock.GetUtcNow());
        activity.Capture(householdId, userId, HouseholdModule.Expenses, $"mudou a despesa «{expense.Description}»", undoable: false,
            access: ModuleAccess.Participate);
        await db.SaveChangesAsync(ct);
        await notifier.ExpensesChanged(householdId, ct);
        await Budget.BudgetEndpoints.CheckAlertsAsync(db, access, notifications, householdId, userId, expense.Category, expense.Date, clock.GetUtcNow(), ct);
        return Results.Ok(ToDto(expense));
    }

    private static async Task<IResult> DeleteExpense(
        Guid householdId,
        Guid expenseId,
        ClaimsPrincipal principal,
        KubicoDbContext db,
        ActivityLog activity,
        HouseholdAccess access,
        HouseholdNotifier notifier,
        CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var (_, level, error) = await access.RequireAsync(userId, householdId, HouseholdModule.Expenses, ModuleAccess.Participate, ct);
        if (error is not null)
        {
            return error;
        }

        var expense = await db.Expenses.SingleOrDefaultAsync(e => e.Id == expenseId && e.HouseholdId == householdId, ct);
        if (expense is null)
        {
            return Results.NotFound();
        }

        if (level < ModuleAccess.Manage && expense.CreatedByUserId != userId)
        {
            return Results.Forbid();
        }

        if (await LinkedPaymentAsync(db, expense.Id, ct) is { } linked)
        {
            return linked;
        }

        db.Expenses.Remove(expense);
        activity.Capture(householdId, userId, HouseholdModule.Expenses, $"apagou a despesa «{expense.Description}»", undoable: false,
            access: ModuleAccess.Participate);
        await db.SaveChangesAsync(ct);
        await notifier.ExpensesChanged(householdId, ct);
        return Results.NoContent();
    }

    private static async Task<IResult> CreateSettlement(
        Guid householdId,
        SaveSettlementRequest request,
        ClaimsPrincipal principal,
        KubicoDbContext db,
        ActivityLog activity,
        HouseholdAccess access,
        HouseholdNotifier notifier,
        TimeProvider clock,
        CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var (_, _, error) = await access.RequireAsync(userId, householdId, HouseholdModule.Expenses, ModuleAccess.Participate, ct);
        if (error is not null)
        {
            return error;
        }

        if (await CreateOnce.FindAsync(db.Settlements, request.Id, householdId, ToDto, ct) is { } repeated)
        {
            return repeated;
        }

        if (request.FromUserId == request.ToUserId || !SupportedDates.IsSupported(request.Date))
        {
            return Invalid();
        }

        // Com quem já saiu só se acertam contas que existam.
        var outsiders = await OutsidersAsync(db, householdId, [request.FromUserId, request.ToUserId], ct);
        if (outsiders.Count > 0)
        {
            var balances = await BalancesAsync(db, householdId, ct);
            if (outsiders.Any(id => balances.GetValueOrDefault(id) == 0))
            {
                return Invalid();
            }
        }

        var settlement = new Settlement
        {
            Id = request.Id ?? Guid.NewGuid(),
            HouseholdId = householdId,
            FromUserId = request.FromUserId,
            ToUserId = request.ToUserId,
            AmountCents = request.AmountCents,
            Date = request.Date,
            CreatedByUserId = userId,
            CreatedAt = clock.GetUtcNow(),
        };
        db.Settlements.Add(settlement);
        activity.Capture(householdId, userId, HouseholdModule.Expenses, $"registou um acerto de {Euros(settlement.AmountCents)}",
            undoable: false, access: ModuleAccess.Participate);
        if (await CreateOnce.SaveAsync(db, db.Settlements, request.Id, householdId, ToDto, ct) is { } first)
        {
            return first;
        }

        await notifier.ExpensesChanged(householdId, ct);
        return Results.Created($"/api/households/{householdId}/settlements/{settlement.Id}", ToDto(settlement));
    }

    private static async Task<IResult> DeleteSettlement(
        Guid householdId,
        Guid settlementId,
        ClaimsPrincipal principal,
        KubicoDbContext db,
        ActivityLog activity,
        HouseholdAccess access,
        HouseholdNotifier notifier,
        CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var (_, level, error) = await access.RequireAsync(userId, householdId, HouseholdModule.Expenses, ModuleAccess.Participate, ct);
        if (error is not null)
        {
            return error;
        }

        var settlement = await db.Settlements.SingleOrDefaultAsync(s => s.Id == settlementId && s.HouseholdId == householdId, ct);
        if (settlement is null)
        {
            return Results.NotFound();
        }

        if (level < ModuleAccess.Manage && settlement.CreatedByUserId != userId)
        {
            return Results.Forbid();
        }

        db.Settlements.Remove(settlement);
        activity.Capture(householdId, userId, HouseholdModule.Expenses, $"apagou um acerto de {Euros(settlement.AmountCents)}",
            undoable: false, access: ModuleAccess.Participate);
        await db.SaveChangesAsync(ct);
        await notifier.ExpensesChanged(householdId, ct);
        return Results.NoContent();
    }

    /// <summary>
    /// Uma despesa que veio de um pagamento muda-se lá (desfazer e voltar a pagar), senão ficavam a dizer coisas
    /// diferentes. Depois de o pagamento terminar, já se pode corrigir aqui.
    /// </summary>
    private static async Task<IResult?> LinkedPaymentAsync(KubicoDbContext db, Guid expenseId, CancellationToken ct) =>
        await db.PaymentOccurrences.AnyAsync(
            o => o.ExpenseId == expenseId && db.RecurringPayments.Any(p => p.Id == o.PaymentId && p.ArchivedAt == null), ct)
            ? Results.Problem(
                title: "Esta despesa veio de um pagamento. Para a mudar, desfaz o pagamento e volta a registá-lo.",
                statusCode: StatusCodes.Status409Conflict,
                extensions: new Dictionary<string, object?> { ["code"] = Payments.PaymentEndpoints.LinkedPaymentCode })
            : null;

    /// <summary>Destas pessoas, as que não estão na casa.</summary>
    private static async Task<List<Guid>> OutsidersAsync(
        KubicoDbContext db, Guid householdId, IReadOnlyCollection<Guid> people, CancellationToken ct)
    {
        var members = await db.Memberships.Where(m => m.HouseholdId == householdId && people.Contains(m.UserId))
            .Select(m => m.UserId).ToListAsync(ct);
        return [.. people.Distinct().Except(members)];
    }

    /// <summary>
    /// As partes de cada um, já validadas (somam o total e são de membros da casa ou de quem já estava na despesa,
    /// <paramref name="already"/>), ou null se o pedido não serve.
    /// </summary>
    private static async Task<List<ExpenseShare>?> SharesAsync(
        KubicoDbContext db, Guid householdId, SaveExpenseRequest request, IReadOnlySet<Guid> already, CancellationToken ct)
    {
        if (string.IsNullOrWhiteSpace(request.Description) || !SupportedDates.IsSupported(request.Date))
        {
            return null;
        }

        List<ExpenseShare> shares;
        if (request.Shares is { Count: > 0 } exact)
        {
            if (exact.Any(s => s.AmountCents < 0) || exact.Sum(s => (long)s.AmountCents) != request.AmountCents
                || exact.Select(s => s.UserId).Distinct().Count() != exact.Count)
            {
                return null;
            }

            shares = [.. exact.Where(s => s.AmountCents > 0).Select(s => new ExpenseShare { UserId = s.UserId, AmountCents = s.AmountCents })];
        }
        else
        {
            var people = (request.SplitWith is { Count: > 0 } with ? with : [request.PaidByUserId]).Distinct().ToList();
            shares = ExpenseMath.SplitEqually(request.AmountCents, people);
        }

        var involved = shares.Select(s => s.UserId).Append(request.PaidByUserId).Distinct().ToList();
        return (await OutsidersAsync(db, householdId, involved, ct)).All(already.Contains) ? shares : null;
    }

    private static void Apply(Expense expense, SaveExpenseRequest request, List<ExpenseShare> shares, DateTimeOffset now)
    {
        expense.Description = request.Description.Trim();
        expense.AmountCents = request.AmountCents;
        expense.PaidByUserId = request.PaidByUserId;
        expense.Date = request.Date;
        expense.Category = string.IsNullOrWhiteSpace(request.Category) ? null : request.Category.Trim();
        expense.Shares = shares;
        expense.UpdatedAt = now;
    }

    private static IResult Invalid() => Results.ValidationProblem(new Dictionary<string, string[]>
    {
        ["Shares"] = ["Confirma quem pagou e entre quem se divide: têm de ser pessoas da casa e as partes têm de somar o total."],
    });

    private static string Euros(int cents) => $"{cents / 100m:0.00} €";

    private static ExpenseDto ToDto(Expense e) => new(
        e.Id, e.Description, e.AmountCents, e.PaidByUserId, e.Date, e.Category,
        [.. e.Shares.Select(s => new ShareDto(s.UserId, s.AmountCents))], e.CreatedByUserId, e.UpdatedAt);

    private static SettlementDto ToDto(Settlement s) => new(s.Id, s.FromUserId, s.ToUserId, s.AmountCents, s.Date, s.CreatedByUserId);
}
