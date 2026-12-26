using System.ComponentModel.DataAnnotations;
using System.Security.Claims;
using Kubico.Api.Activity;
using Kubico.Api.Auth;
using Kubico.Api.Common;
using Kubico.Api.Realtime;
using Kubico.Domain.Expenses;
using Kubico.Domain.Households;
using Kubico.Domain.Payments;
using Kubico.Infrastructure.Persistence;
using Microsoft.AspNetCore.DataProtection;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Payments;

public record SavePaymentRequest(
    [property: Required, StringLength(100, MinimumLength = 1)] string Name,
    DateOnly NextDue,
    [property: Range(1, 100_000_000)] int? AmountCents = null,
    bool IsVariable = false,
    PaymentCategory Category = PaymentCategory.Other,
    PaymentMethod Method = PaymentMethod.Other,
    PaymentUnit Unit = PaymentUnit.Month,
    [property: Range(1, 60)] int Interval = 1,
    DueRule Rule = DueRule.FixedDay,
    DateOnly? EndDate = null,
    Guid? ResponsibleUserId = null,
    // Só meu: mais ninguém o vê, nem o administrador.
    bool IsPersonal = false,
    IReadOnlyList<Guid>? SplitWith = null,
    [property: Range(0, 60)] int? RemindDaysBefore = 3,
    DateOnly? ContractEnd = null,
    [property: Range(0, 365)] int NoticeDays = 0,
    bool IsTrial = false,
    [property: StringLength(1000)] string? Notes = null,
    // Só ao criar: repetir o pedido com o mesmo id não duplica (CreateOnce).
    Guid? Id = null);

public record PaymentDto(
    Guid Id,
    string Name,
    PaymentCategory Category,
    int? AmountCents,
    bool IsVariable,
    PaymentMethod Method,
    bool IsAutomatic,
    PaymentUnit Unit,
    int Interval,
    DueRule Rule,
    DateOnly? NextDue,
    DateOnly? EndDate,
    Guid? ResponsibleUserId,
    bool IsPersonal,
    IReadOnlyList<Guid> SplitWith,
    int? RemindDaysBefore,
    DateOnly? ContractEnd,
    int NoticeDays,
    bool IsTrial,
    DateOnly? DecideBy,
    string? Notes,
    // O último valor pago e o anterior, para se ver quando sobe.
    int? LastPaidCents,
    int? PreviousPaidCents,
    long YearlyCents,
    bool IsEnded,
    bool CanEdit);

public record CategoryTotalDto(PaymentCategory Category, long MonthlyCents);

/// <summary>
/// O que está por resolver (atrasos e os próximos 60 dias), os pagamentos e quanto custam por mês em média, só com o que
/// esta pessoa vê: os totais dos outros nunca denunciam um pagamento pessoal.
/// </summary>
public record PaymentsOverviewDto(
    DateOnly Today,
    IReadOnlyList<DuePaymentDto> Due,
    IReadOnlyList<PaymentDto> Payments,
    long MonthlyCents,
    long YearlyCents,
    bool HasEstimates,
    IReadOnlyList<CategoryTotalDto> ByCategory);

public record PayRequest(
    [property: Range(1, 100_000_000)] int? AmountCents = null,
    DateOnly? PaidOn = null,
    Guid? PaidByUserId = null,
    // Escolhido por quem paga: repetir o mesmo pedido devolve o mesmo pagamento.
    Guid? RequestId = null);

public record PaidDto(
    Guid PaymentId, DateOnly DueDate, int AmountCents, DateOnly PaidOn, Guid PaidByUserId, int? PreviousCents, IReadOnlyList<int>? ShareCents);

/// <summary>A fatura de um vencimento: quanto é e, se for por Multibanco, a referência (vazia apaga-a, null deixa-a).</summary>
public record SaveBillRequest([property: Range(1, 100_000_000)] int? AmountCents = null, string? Entity = null, string? Reference = null);

public record ReferenceDto(string Entity, string Reference);

public record PaymentHistoryDto(
    DateOnly DueDate, OccurrenceStatus Status, int? AmountCents, DateOnly? PaidOn, Guid? PaidByUserId, bool HasExpense);

/// <summary>
/// Pagamentos que se repetem (fase 5E), na área Despesas. O Kubico lembra e regista; não paga, e recusa IBAN, cartões e
/// credenciais em qualquer texto. Quem vê o quê está em <see cref="PaymentViewer"/>: o que não se vê responde 404. Pagar
/// grava o vencimento, a despesa (se for dividido) e a versão do pagamento na mesma gravação: dois toques ao mesmo tempo
/// dão um só pagamento.
/// </summary>
public static class PaymentEndpoints
{
    public const string LinkedPaymentCode = "linked-payment";
    public const string AlreadyPaid = "Esse pagamento já está registado.";
    private const string ReferencePurpose = "Kubico.PaymentReference";
    private const int HorizonDays = 60;
    private const int HistoryPage = 100;

    public static RouteGroupBuilder MapPaymentEndpoints(this RouteGroupBuilder api)
    {
        var payments = api.MapGroup("/households/{householdId:guid}/payments")
            .WithTags("Payments")
            .RequireAuthorization();

        payments.MapGet("/", GetOverview);
        payments.MapPost("/", Create);
        payments.MapPost("/confirm", ConfirmAll);
        payments.MapPut("/{paymentId:guid}", Update);
        payments.MapDelete("/{paymentId:guid}", Delete);
        payments.MapGet("/{paymentId:guid}/history", GetHistory);
        payments.MapPut("/{paymentId:guid}/occurrences/{date}", SaveBill);
        payments.MapGet("/{paymentId:guid}/occurrences/{date}/reference", GetReference).RequireActiveSession();
        payments.MapPost("/{paymentId:guid}/occurrences/{date}/pay", Pay);
        payments.MapDelete("/{paymentId:guid}/occurrences/{date}/pay", Undo);
        payments.MapPost("/{paymentId:guid}/occurrences/{date}/skip", Skip);
        payments.MapDelete("/{paymentId:guid}/occurrences/{date}/skip", Undo);
        return api;
    }

    /// <summary>Quem pede, se pode ver os pagamentos: precisa das Despesas e não pode ser uma criança.</summary>
    internal static async Task<(PaymentViewer Viewer, IResult? Error)> RequireAsync(
        Guid userId, Guid householdId, ModuleAccess needed, HouseholdAccess access, CancellationToken ct)
    {
        var (role, level, error) = await access.RequireAsync(userId, householdId, HouseholdModule.Expenses, needed, ct);
        if (error is null && role == HouseholdRole.Child)
        {
            error = Results.Problem(title: "Os pagamentos são só para os adultos.", statusCode: StatusCodes.Status403Forbidden);
        }

        return (new PaymentViewer(userId, role ?? HouseholdRole.Guest, level), error);
    }

    private static async Task<DateOnly> TodayAsync(KubicoDbContext db, Guid householdId, TimeProvider clock, CancellationToken ct) =>
        (await db.Households.AsNoTracking().SingleAsync(h => h.Id == householdId, ct)).Today(clock.GetUtcNow());

    private static async Task<IResult> GetOverview(
        Guid householdId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access, TimeProvider clock, CancellationToken ct)
    {
        var (viewer, error) = await RequireAsync(principal.GetUserId(), householdId, ModuleAccess.View, access, ct);
        if (error is not null)
        {
            return error;
        }

        var today = await TodayAsync(db, householdId, clock, ct);
        var loaded = await PaymentQueries.LoadAsync(db, householdId, viewer, ended: true, ct);
        var active = loaded.Where(x => x.Payment.ArchivedAt is null).ToList();
        var due = active
            .SelectMany(x => x.Payment.Unresolved(x.Occurrences, today.AddDays(HorizonDays))
                .Select(d => PaymentQueries.Due(x.Payment, x.Occurrences, d, today, viewer)))
            .OrderBy(d => d.DueDate).ThenBy(d => d.Name, StringComparer.CurrentCultureIgnoreCase)
            .ToList();
        var dtos = loaded.Select(x => ToDto(x.Payment, x.Occurrences, today, viewer))
            .OrderBy(p => p.IsEnded).ThenBy(p => p.NextDue ?? DateOnly.MaxValue).ThenBy(p => p.Name, StringComparer.CurrentCultureIgnoreCase)
            .ToList();
        // O que já não volta a vencer não conta para o custo.
        var running = dtos.Where(p => !p.IsEnded && p.NextDue is not null).ToList();
        var yearly = running.Sum(p => p.YearlyCents);
        return Results.Ok(new PaymentsOverviewDto(
            today, due, dtos, Monthly(yearly), yearly, running.Any(p => p.IsVariable),
            [.. running.GroupBy(p => p.Category)
                .Select(g => new CategoryTotalDto(g.Key, Monthly(g.Sum(p => p.YearlyCents))))
                .Where(c => c.MonthlyCents > 0)
                .OrderByDescending(c => c.MonthlyCents)]));
    }

    private static long Monthly(long yearly) => (long)Math.Round(yearly / 12m, MidpointRounding.AwayFromZero);

    private static async Task<IResult> Create(
        Guid householdId, SavePaymentRequest request, ClaimsPrincipal principal, KubicoDbContext db, ActivityLog activity,
        HouseholdAccess access, HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        var (viewer, error) = await RequireAsync(principal.GetUserId(), householdId, ModuleAccess.Participate, access, ct);
        if (error is not null)
        {
            return error;
        }

        var now = clock.GetUtcNow();
        var today = await TodayAsync(db, householdId, clock, ct);
        object Dto(RecurringPayment p) => ToDto(p, [], today, viewer);
        // Só entre os que esta pessoa pode ver: um id repetido nunca mostra o pagamento pessoal de outro.
        var mine = db.RecurringPayments.Where(p => p.OwnerUserId == null || p.OwnerUserId == viewer.UserId);
        if (await CreateOnce.FindAsync(mine, request.Id, householdId, Dto, ct) is { } repeated)
        {
            return repeated;
        }

        if (await InvalidAsync(db, householdId, request, ct) is { } invalid)
        {
            return invalid;
        }

        var payment = new RecurringPayment
        {
            Id = request.Id ?? Guid.NewGuid(), HouseholdId = householdId, Name = request.Name.Trim(),
            CreatedByUserId = viewer.UserId, CreatedAt = now,
            OwnerUserId = request.IsPersonal ? viewer.UserId : null,
        };
        payment.Plan(request.Unit, request.Interval, request.Rule, request.NextDue);
        Apply(payment, request, now);
        db.RecurringPayments.Add(payment);
        Log(activity, payment, viewer, $"criou o pagamento «{payment.Name}»");
        if (await CreateOnce.SaveAsync(db, mine, request.Id, householdId, Dto, ct) is { } first)
        {
            return first;
        }

        await NotifyAsync(notifier, payment, ct);
        return Results.Created($"/api/households/{householdId}/payments/{payment.Id}", Dto(payment));
    }

    private static async Task<IResult> Update(
        Guid householdId, Guid paymentId, SavePaymentRequest request, ClaimsPrincipal principal, KubicoDbContext db,
        ActivityLog activity, HouseholdAccess access, HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        var (viewer, payment, occurrences, error) = await FindAsync(householdId, paymentId, principal, db, access, v => v.CanEdit, ct);
        if (error is not null)
        {
            return error;
        }

        // Passar de "da casa" a "só meu" esconderia dos outros o que já pagaram; ao contrário, mostraria o histórico.
        if (request.IsPersonal != payment!.OwnerUserId is not null)
        {
            return Results.Problem(
                title: "Quem vê um pagamento escolhe-se ao criá-lo. Termina este e cria outro.", statusCode: StatusCodes.Status409Conflict);
        }

        if (await InvalidAsync(db, householdId, request, ct) is { } invalid)
        {
            return invalid;
        }

        var now = clock.GetUtcNow();
        var today = await TodayAsync(db, householdId, clock, ct);
        var next = payment.Next(occurrences!, today);
        var sameDate = request.NextDue == next;
        var newPlan = !sameDate || (request.Unit, request.Interval, request.Rule) != (payment.Unit, payment.Interval, payment.Rule);
        if (newPlan || request.AmountCents != payment.AmountCents || request.EndDate != payment.EndDate)
        {
            // O que já venceu fica como estava: em aberto, com o valor antigo. As mudanças só valem daqui para a frente.
            foreach (var date in payment.Unresolved(occurrences!, today.AddDays(-1)).ToList())
            {
                var open = Occurrence(db, payment, occurrences!, date);
                open.AmountCents ??= payment.IsVariable ? null : payment.AmountCents;
                open.UpdatedAt = now;
            }
        }

        if (newPlan)
        {
            payment.Plan(request.Unit, request.Interval, request.Rule, request.NextDue, sameDate);
            // As faturas já lançadas para datas que deixaram de existir saem; o que venceu ou está pago fica.
            var planned = payment.Dates(today, today.AddYears(2)).ToHashSet();
            db.PaymentOccurrences.RemoveRange(occurrences!.Where(o =>
                o.Status == OccurrenceStatus.Open && o.DueDate >= today && !planned.Contains(o.DueDate)));
        }

        Apply(payment, request, now);
        db.Touch(payment);
        Log(activity, payment, viewer, $"mudou o pagamento «{payment.Name}»");
        await db.SaveChangesAsync(ct);
        await NotifyAsync(notifier, payment, ct);
        return Results.Ok(ToDto(payment, occurrences!, today, viewer));
    }

    /// <summary>Com pagamentos feitos, termina (o histórico fica); sem nenhum, apaga-se de vez.</summary>
    private static async Task<IResult> Delete(
        Guid householdId, Guid paymentId, ClaimsPrincipal principal, KubicoDbContext db, ActivityLog activity,
        HouseholdAccess access, HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        var (viewer, payment, occurrences, error) = await FindAsync(
            householdId, paymentId, principal, db, access, v => v.CanEdit, ct, ended: true);
        if (error is not null)
        {
            return error;
        }

        if (payment!.ArchivedAt is null && occurrences!.Any(o => o.Status == OccurrenceStatus.Paid))
        {
            payment.ArchivedAt = clock.GetUtcNow();
            db.PaymentOccurrences.RemoveRange(occurrences!.Where(o => o.Status == OccurrenceStatus.Open));
            Log(activity, payment, viewer, $"terminou o pagamento «{payment.Name}»");
        }
        else
        {
            db.RecurringPayments.Remove(payment);
            Log(activity, payment, viewer, $"apagou o pagamento «{payment.Name}»");
        }

        await db.SaveChangesAsync(ct);
        await NotifyAsync(notifier, payment, ct);
        return Results.NoContent();
    }

    private static async Task<IResult> GetHistory(
        Guid householdId, Guid paymentId, int? skip, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access, CancellationToken ct)
    {
        var (_, _, occurrences, error) = await FindAsync(householdId, paymentId, principal, db, access, v => v.Sees, ct, ended: true);
        return error ?? Results.Ok(occurrences!.Where(o => o.Status != OccurrenceStatus.Open)
            .OrderByDescending(o => o.DueDate).Skip(Math.Max(0, skip ?? 0)).Take(HistoryPage)
            .Select(o => new PaymentHistoryDto(o.DueDate, o.Status, o.AmountCents, o.PaidOn, o.PaidByUserId, o.ExpenseId is not null))
            .ToList());
    }

    private static async Task<IResult> SaveBill(
        Guid householdId, Guid paymentId, DateOnly date, SaveBillRequest request, ClaimsPrincipal principal, KubicoDbContext db,
        HouseholdAccess access, HouseholdNotifier notifier, IDataProtectionProvider protection, TimeProvider clock, CancellationToken ct)
    {
        var (_, payment, occurrences, error) = await FindAsync(householdId, paymentId, principal, db, access, v => v.CanPay, ct);
        if (error is not null)
        {
            return error;
        }

        if (await NotPayableAsync(db, payment!, occurrences!, date, clock, ct) is { } refused)
        {
            return refused;
        }

        var occurrence = Occurrence(db, payment!, occurrences!, date);
        if (request.Reference is { } typed)
        {
            var reference = string.Concat(typed.Where(c => !char.IsWhiteSpace(c)));
            var entity = string.Concat((request.Entity ?? "").Where(c => !char.IsWhiteSpace(c)));
            if (reference.Length > 0
                && (reference.Length != 9 || entity.Length != 5 || !reference.Concat(entity).All(char.IsAsciiDigit)))
            {
                return Invalid("Reference", "A entidade tem 5 algarismos e a referência 9.");
            }

            occurrence.ProtectedReference = reference.Length == 0
                ? null
                : protection.CreateProtector(ReferencePurpose).Protect($"{entity}|{reference}");
        }

        occurrence.AmountCents = request.AmountCents;
        occurrence.UpdatedAt = clock.GetUtcNow();
        db.Touch(payment!);
        await db.SaveChangesAsync(ct);
        await NotifyAsync(notifier, payment!, ct);
        return Results.NoContent();
    }

    /// <summary>À parte do resto, para a app nunca a guardar na cópia do aparelho.</summary>
    private static async Task<IResult> GetReference(
        Guid householdId, Guid paymentId, DateOnly date, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        IDataProtectionProvider protection, CancellationToken ct)
    {
        var (_, _, occurrences, error) = await FindAsync(householdId, paymentId, principal, db, access, v => v.CanPay, ct);
        if (error is not null)
        {
            return error;
        }

        if (occurrences!.FirstOrDefault(o => o.DueDate == date && o.Status == OccurrenceStatus.Open)?.ProtectedReference is not { } value)
        {
            return Results.NotFound();
        }

        try
        {
            var parts = protection.CreateProtector(ReferencePurpose).Unprotect(value).Split('|');
            return Results.Ok(new ReferenceDto(parts[0], parts[1]));
        }
        catch (System.Security.Cryptography.CryptographicException)
        {
            return Results.NotFound();
        }
    }

    private static async Task<IResult> Pay(
        Guid householdId, Guid paymentId, DateOnly date, PayRequest? request, ClaimsPrincipal principal, KubicoDbContext db,
        ActivityLog activity, HouseholdAccess access, HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        request ??= new PayRequest();
        var (viewer, payment, occurrences, error) = await FindAsync(householdId, paymentId, principal, db, access, v => v.CanPay, ct);
        if (error is not null)
        {
            return error;
        }

        if (Repeated(payment!, occurrences!, date, request.RequestId) is { } same)
        {
            return same;
        }

        if (await NotPayableAsync(db, payment!, occurrences!, date, clock, ct) is { } refused)
        {
            return refused;
        }

        var today = await TodayAsync(db, householdId, clock, ct);
        var paidBy = payment!.OwnerUserId ?? request.PaidByUserId ?? (payment.IsAutomatic ? payment.ResponsibleUserId : null) ?? viewer.UserId;
        if ((request.PaidOn ?? today) is var paidOn && (paidOn > today || !SupportedDates.IsSupported(paidOn)))
        {
            return Invalid("PaidOn", "O dia em que se pagou não pode ser no futuro.");
        }

        if (!await AreMembersAsync(db, householdId, [paidBy], ct))
        {
            return Invalid("PaidByUserId", "Quem pagou tem de ser da casa.");
        }

        if ((request.AmountCents ?? occurrences!.FirstOrDefault(o => o.DueDate == date)?.AmountCents ?? payment.AmountCents) is not { } amount)
        {
            return Invalid("AmountCents", "Indica quanto foi pago.");
        }

        var occurrence = Record(db, payment, occurrences!, date, amount, paidOn, paidBy, viewer.UserId, request.RequestId, clock.GetUtcNow());
        Log(activity, payment, viewer, $"pagou «{payment.Name}» ({Euros(amount)})");
        try
        {
            await db.SaveChangesAsync(ct);
        }
        catch (DbUpdateException e) when (e is DbUpdateConcurrencyException || ApiExceptionHandler.IsUniqueViolation(e))
        {
            // Outro pedido chegou primeiro: se foi este mesmo pagamento, diz-se; se mudaram o plano, volta-se a tentar.
            db.ChangeTracker.Clear();
            var stored = await db.PaymentOccurrences.AsNoTracking().Where(o => o.PaymentId == paymentId).ToListAsync(ct);
            if (Repeated(payment, stored, date, request.RequestId) is { } done)
            {
                return done;
            }

            throw;
        }

        await NotifyAsync(notifier, payment, ct, expenses: occurrence.ExpenseId is not null);
        return Results.Ok(ToPaid(payment, occurrences!, occurrence));
    }

    /// <summary>Confirma de uma vez o que devia ter saído sozinho da conta (só o que tem valor e esta pessoa pode dar como pago).</summary>
    private static async Task<IResult> ConfirmAll(
        Guid householdId, ClaimsPrincipal principal, KubicoDbContext db, ActivityLog activity, HouseholdAccess access,
        HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        var (viewer, error) = await RequireAsync(principal.GetUserId(), householdId, ModuleAccess.Participate, access, ct);
        if (error is not null)
        {
            return error;
        }

        var now = clock.GetUtcNow();
        var today = await TodayAsync(db, householdId, clock, ct);
        var payments = (await db.RecurringPayments
                .Where(p => p.HouseholdId == householdId && p.ArchivedAt == null && (p.OwnerUserId == null || p.OwnerUserId == viewer.UserId))
                .ToListAsync(ct))
            .Where(p => p.IsAutomatic && viewer.CanPay(p)).ToList();
        var ids = payments.Select(p => p.Id).ToList();
        var stored = (await db.PaymentOccurrences.Where(o => ids.Contains(o.PaymentId)).ToListAsync(ct)).ToLookup(o => o.PaymentId);
        var confirmed = 0;
        var expenses = false;
        var changed = new List<RecurringPayment>();
        foreach (var payment in payments)
        {
            var occurrences = stored[payment.Id].ToList();
            foreach (var date in payment.Unresolved(occurrences, today.AddDays(-1)).ToList())
            {
                if ((occurrences.FirstOrDefault(o => o.DueDate == date)?.AmountCents ?? payment.AmountCents) is not { } amount)
                {
                    continue;
                }

                var paidBy = payment.OwnerUserId ?? payment.ResponsibleUserId ?? viewer.UserId;
                var occurrence = Record(db, payment, occurrences, date, amount, date, paidBy, viewer.UserId, null, now);
                Log(activity, payment, viewer, $"pagou «{payment.Name}» ({Euros(amount)})");
                expenses |= occurrence.ExpenseId is not null;
                confirmed++;
                changed.Add(payment);
            }
        }

        await db.SaveChangesAsync(ct);
        foreach (var payment in changed.DistinctBy(p => p.OwnerUserId))
        {
            await NotifyAsync(notifier, payment, ct, expenses);
        }

        return Results.Ok(new { Confirmed = confirmed });
    }

    private static async Task<IResult> Skip(
        Guid householdId, Guid paymentId, DateOnly date, ClaimsPrincipal principal, KubicoDbContext db, ActivityLog activity,
        HouseholdAccess access, HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        var (viewer, payment, occurrences, error) = await FindAsync(householdId, paymentId, principal, db, access, v => v.CanPay, ct);
        if (error is not null)
        {
            return error;
        }

        if (await NotPayableAsync(db, payment!, occurrences!, date, clock, ct) is { } refused)
        {
            return refused;
        }

        var occurrence = Occurrence(db, payment!, occurrences!, date);
        occurrence.Status = OccurrenceStatus.Skipped;
        occurrence.RecordedByUserId = viewer.UserId;
        occurrence.UpdatedAt = clock.GetUtcNow();
        db.Touch(payment!);
        Log(activity, payment!, viewer, $"saltou o pagamento «{payment!.Name}» de {date:dd/MM}");
        await db.SaveChangesAsync(ct);
        await NotifyAsync(notifier, payment, ct);
        return Results.NoContent();
    }

    /// <summary>Volta a ficar por pagar; a despesa que o pagamento criou sai na mesma gravação.</summary>
    private static async Task<IResult> Undo(
        Guid householdId, Guid paymentId, DateOnly date, ClaimsPrincipal principal, KubicoDbContext db, ActivityLog activity,
        HouseholdAccess access, HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        var (viewer, payment, occurrences, error) = await FindAsync(householdId, paymentId, principal, db, access, v => v.CanPay, ct);
        if (error is not null)
        {
            return error;
        }

        var occurrence = occurrences!.FirstOrDefault(o => o.DueDate == date);
        if (occurrence is null || occurrence.Status == OccurrenceStatus.Open)
        {
            // Já estava desfeito (um pedido repetido): nada a fazer.
            return Results.NoContent();
        }

        var expenseId = occurrence.ExpenseId;
        if (expenseId is not null && await db.Expenses.SingleOrDefaultAsync(e => e.Id == expenseId, ct) is { } expense)
        {
            db.Expenses.Remove(expense);
        }

        occurrence.Status = OccurrenceStatus.Open;
        (occurrence.PaidOn, occurrence.PaidByUserId, occurrence.RecordedByUserId) = (null, null, null);
        (occurrence.ExpenseId, occurrence.RequestId) = (null, null);
        occurrence.UpdatedAt = clock.GetUtcNow();
        db.Touch(payment!);
        Log(activity, payment!, viewer, $"voltou a pôr por pagar «{payment!.Name}» de {date:dd/MM}");
        await db.SaveChangesAsync(ct);
        await NotifyAsync(notifier, payment, ct, expenses: expenseId is not null);
        return Results.NoContent();
    }

    /// <summary>Marca como pago e, se for dividido com mais alguém, cria a despesa. Grava-se com o próximo <c>SaveChanges</c>.</summary>
    private static PaymentOccurrence Record(
        KubicoDbContext db, RecurringPayment payment, List<PaymentOccurrence> occurrences, DateOnly date, int amount, DateOnly paidOn,
        Guid paidBy, Guid actor, Guid? requestId, DateTimeOffset now)
    {
        var occurrence = Occurrence(db, payment, occurrences, date);
        occurrence.Status = OccurrenceStatus.Paid;
        (occurrence.AmountCents, occurrence.PaidOn, occurrence.PaidByUserId) = (amount, paidOn, paidBy);
        (occurrence.RecordedByUserId, occurrence.RequestId, occurrence.UpdatedAt) = (actor, requestId, now);
        // Um pagamento pessoal nunca cria despesa: a casa toda a veria.
        if (payment.OwnerUserId is null && payment.SplitWith.Any(id => id != paidBy))
        {
            var expense = new Expense
            {
                HouseholdId = payment.HouseholdId, Description = payment.Name, AmountCents = amount, PaidByUserId = paidBy, Date = paidOn,
                Shares = ExpenseMath.SplitEqually(amount, payment.SplitWith), CreatedByUserId = actor, CreatedAt = now, UpdatedAt = now,
                Category = Kubico.Domain.Budget.SpendingCategories.From(payment.Category).ToString(),
            };
            db.Expenses.Add(expense);
            occurrence.ExpenseId = expense.Id;
        }

        db.Touch(payment);
        return occurrence;
    }

    /// <summary>A linha deste vencimento, criada se ainda não existir.</summary>
    private static PaymentOccurrence Occurrence(
        KubicoDbContext db, RecurringPayment payment, List<PaymentOccurrence> occurrences, DateOnly date)
    {
        var occurrence = occurrences.FirstOrDefault(o => o.DueDate == date);
        if (occurrence is null)
        {
            occurrence = new PaymentOccurrence { HouseholdId = payment.HouseholdId, PaymentId = payment.Id, DueDate = date };
            occurrences.Add(occurrence);
            db.PaymentOccurrences.Add(occurrence);
        }

        return occurrence;
    }

    /// <summary>Já está pago: o mesmo pedido recebe a mesma resposta; outro recebe 409.</summary>
    private static IResult? Repeated(
        RecurringPayment payment, IReadOnlyCollection<PaymentOccurrence> occurrences, DateOnly date, Guid? requestId) =>
        occurrences.FirstOrDefault(o => o.DueDate == date && o.Status == OccurrenceStatus.Paid) is not { } paid ? null
            : requestId is not null && paid.RequestId == requestId ? Results.Ok(ToPaid(payment, occurrences, paid))
            : Results.Problem(title: AlreadyPaid, statusCode: StatusCodes.Status409Conflict);

    /// <summary>Só se mexe no que está por resolver: o que já venceu, os próximos 60 dias, ou o próximo vencimento.</summary>
    private static async Task<IResult?> NotPayableAsync(
        KubicoDbContext db, RecurringPayment payment, List<PaymentOccurrence> occurrences, DateOnly date, TimeProvider clock, CancellationToken ct)
    {
        if (occurrences.Any(o => o.DueDate == date && o.Status != OccurrenceStatus.Open))
        {
            return Results.Problem(title: AlreadyPaid, statusCode: StatusCodes.Status409Conflict);
        }

        var today = await TodayAsync(db, payment.HouseholdId, clock, ct);
        return payment.Unresolved(occurrences, today.AddDays(HorizonDays)).Contains(date) || payment.Next(occurrences, today) == date
            ? null
            : Results.Problem(title: "Esse vencimento não faz parte deste pagamento.", statusCode: StatusCodes.Status404NotFound);
    }

    private static async Task<(PaymentViewer Viewer, RecurringPayment? Payment, List<PaymentOccurrence>? Occurrences, IResult? Error)> FindAsync(
        Guid householdId, Guid paymentId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        Func<PaymentViewer, Func<RecurringPayment, bool>> allowed, CancellationToken ct, bool ended = false)
    {
        var (viewer, error) = await RequireAsync(principal.GetUserId(), householdId, ModuleAccess.View, access, ct);
        if (error is not null)
        {
            return (viewer, null, null, error);
        }

        var payment = await db.RecurringPayments.SingleOrDefaultAsync(p => p.Id == paymentId && p.HouseholdId == householdId, ct);
        if (payment is null || !viewer.Sees(payment) || payment.ArchivedAt is not null && !ended)
        {
            return (viewer, null, null, Results.NotFound());
        }

        if (!allowed(viewer)(payment))
        {
            return (viewer, null, null, Results.Problem(
                title: "Só quem trata deste pagamento, ou quem gere as Despesas, o pode mudar.", statusCode: StatusCodes.Status403Forbidden));
        }

        return (viewer, payment, await db.PaymentOccurrences.Where(o => o.PaymentId == paymentId).ToListAsync(ct), null);
    }

    private static async Task<IResult?> InvalidAsync(KubicoDbContext db, Guid householdId, SavePaymentRequest request, CancellationToken ct)
    {
        if (string.IsNullOrWhiteSpace(request.Name))
        {
            return Invalid("Name", "Dá um nome ao pagamento.");
        }

        if (SensitiveText.IsIn(request.Name) || SensitiveText.IsIn(request.Notes))
        {
            return Invalid("Notes", "Não guardes aqui IBAN, números de cartão, PIN nem palavras-passe: o Kubico só lembra, não paga.");
        }

        if (!SupportedDates.IsSupported(request.NextDue) || !SupportedDates.IsSupported(request.EndDate)
            || !SupportedDates.IsSupported(request.ContractEnd))
        {
            return Invalid("NextDue", SupportedDates.OutOfRangeMessage);
        }

        if (request.EndDate < request.NextDue)
        {
            return Invalid("EndDate", "O último pagamento não pode ser antes do próximo.");
        }

        if (!request.IsVariable && request.AmountCents is null)
        {
            return Invalid("AmountCents", "Indica o valor, ou diz que varia.");
        }

        var people = request.IsPersonal
            ? new List<Guid>()
            : [.. (request.SplitWith ?? []).Concat(request.ResponsibleUserId is { } who ? [who] : []).Distinct()];
        if (!await AreMembersAsync(db, householdId, people, ct))
        {
            return Invalid("SplitWith", "Quem trata e quem divide têm de ser adultos da casa.");
        }

        return null;
    }

    /// <summary>Todos são da casa (e nenhum é criança: não veem dinheiro).</summary>
    private static async Task<bool> AreMembersAsync(KubicoDbContext db, Guid householdId, IReadOnlyCollection<Guid> people, CancellationToken ct) =>
        people.Count == 0 || await db.Memberships.CountAsync(
            m => m.HouseholdId == householdId && m.Role != HouseholdRole.Child && people.Contains(m.UserId), ct) == people.Count;

    private static void Apply(RecurringPayment payment, SavePaymentRequest request, DateTimeOffset now)
    {
        payment.Name = request.Name.Trim();
        payment.Category = request.Category;
        payment.AmountCents = request.AmountCents;
        payment.IsVariable = request.IsVariable;
        payment.Method = request.Method;
        payment.EndDate = request.EndDate;
        payment.ResponsibleUserId = payment.OwnerUserId is null ? request.ResponsibleUserId : null;
        payment.SplitWith = payment.OwnerUserId is null ? [.. (request.SplitWith ?? []).Distinct()] : [];
        payment.RemindDaysBefore = request.RemindDaysBefore;
        payment.ContractEnd = request.ContractEnd;
        payment.NoticeDays = request.ContractEnd is null ? 0 : request.NoticeDays;
        payment.IsTrial = request.ContractEnd is not null && request.IsTrial;
        payment.Notes = string.IsNullOrWhiteSpace(request.Notes) ? null : request.Notes.Trim();
        payment.UpdatedAt = now;
    }

    private static PaymentDto ToDto(RecurringPayment p, IReadOnlyCollection<PaymentOccurrence> occurrences, DateOnly today, PaymentViewer viewer)
    {
        var paid = occurrences.Where(o => o.Status == OccurrenceStatus.Paid).OrderByDescending(o => o.DueDate)
            .Select(o => o.AmountCents).Take(2).ToList();
        return new PaymentDto(
            p.Id, p.Name, p.Category, p.AmountCents, p.IsVariable, p.Method, p.IsAutomatic, p.Unit, p.Interval, p.Rule,
            p.ArchivedAt is null ? p.Next(occurrences, today) : null, p.EndDate, p.ResponsibleUserId, p.OwnerUserId is not null,
            p.SplitWith, p.RemindDaysBefore, p.ContractEnd, p.NoticeDays, p.IsTrial, p.DecideBy, p.Notes,
            paid.ElementAtOrDefault(0), paid.ElementAtOrDefault(1), p.YearlyCents(paid.ElementAtOrDefault(0)),
            p.ArchivedAt is not null, viewer.CanEdit(p));
    }

    private static PaidDto ToPaid(RecurringPayment payment, IReadOnlyCollection<PaymentOccurrence> occurrences, PaymentOccurrence paid) => new(
        payment.Id, paid.DueDate, paid.AmountCents!.Value, paid.PaidOn!.Value, paid.PaidByUserId!.Value,
        occurrences.Where(o => o.Status == OccurrenceStatus.Paid && o.DueDate < paid.DueDate).MaxBy(o => o.DueDate)?.AmountCents,
        paid.ExpenseId is null ? null : [.. ExpenseMath.SplitEqually(paid.AmountCents.Value, payment.SplitWith).Select(s => s.AmountCents)]);

    /// <summary>
    /// No histórico da casa só entra o que é da casa. Vê-o quem o fez e quem gere as Despesas: um convidado não fica a
    /// saber por ali o valor da renda.
    /// </summary>
    private static void Log(ActivityLog activity, RecurringPayment payment, PaymentViewer viewer, string summary)
    {
        if (payment.OwnerUserId is null)
        {
            activity.Capture(payment.HouseholdId, viewer.UserId, HouseholdModule.Expenses, summary, undoable: false,
                access: ModuleAccess.Participate, privateTo: viewer.UserId);
        }
    }

    private static async Task NotifyAsync(HouseholdNotifier notifier, RecurringPayment payment, CancellationToken ct, bool expenses = false)
    {
        await notifier.PaymentsChanged(payment.HouseholdId, payment.OwnerUserId, ct);
        if (expenses)
        {
            await notifier.ExpensesChanged(payment.HouseholdId, ct);
        }
    }

    private static IResult Invalid(string field, string message) =>
        Results.ValidationProblem(new Dictionary<string, string[]> { [field] = [message] });

    private static string Euros(int cents) => $"{cents / 100m:0.00} €";
}
