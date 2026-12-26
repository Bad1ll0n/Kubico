using Kubico.Domain.Households;
using Kubico.Domain.Payments;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Payments;

/// <summary>Como está um vencimento: ainda por vir, em atraso, a conferir (devia ter saído sozinho) ou pago.</summary>
public enum DueState
{
    Upcoming = 0,
    Overdue = 1,
    ToConfirm = 2,
    Paid = 3,
}

/// <summary>Um vencimento, com o que o Hoje e o calendário precisam para o mostrar sem pedir mais nada.</summary>
public record DuePaymentDto(
    Guid PaymentId,
    string Name,
    PaymentCategory Category,
    DateOnly DueDate,
    int? AmountCents,
    bool IsEstimate,
    DueState State,
    PaymentMethod Method,
    bool IsAutomatic,
    bool IsPersonal,
    Guid? ResponsibleUserId,
    bool HasReference,
    bool CanPay);

/// <summary>
/// Quem pede, para saber que pagamentos vê e em quais mexe. As crianças nunca chegam aqui, mesmo que a casa lhes abra as
/// Despesas; um pagamento pessoal é só do dono (nem o administrador o vê); um convidado só vê o que divide ou trata.
/// </summary>
public readonly record struct PaymentViewer(Guid UserId, HouseholdRole Role, ModuleAccess Level)
{
    public bool Sees(RecurringPayment p) =>
        p.OwnerUserId is { } owner
            ? owner == UserId
            : Role != HouseholdRole.Guest || p.ResponsibleUserId == UserId || p.CreatedByUserId == UserId || p.SplitWith.Contains(UserId);

    public bool CanEdit(RecurringPayment p) =>
        Sees(p) && Level >= ModuleAccess.Participate
        && (p.OwnerUserId is not null || Level >= ModuleAccess.Manage || p.CreatedByUserId == UserId);

    public bool CanPay(RecurringPayment p) =>
        CanEdit(p) || Sees(p) && Level >= ModuleAccess.Participate && p.ResponsibleUserId == UserId;
}

public static class PaymentQueries
{
    /// <summary>Os pagamentos da casa que esta pessoa pode ver, cada um com o que já se guardou dos seus vencimentos.</summary>
    public static async Task<List<(RecurringPayment Payment, List<PaymentOccurrence> Occurrences)>> LoadAsync(
        KubicoDbContext db, Guid householdId, PaymentViewer viewer, bool ended, CancellationToken ct)
    {
        var payments = (await db.RecurringPayments.AsNoTracking()
                .Where(p => p.HouseholdId == householdId && (p.OwnerUserId == null || p.OwnerUserId == viewer.UserId))
                .Where(p => ended || p.ArchivedAt == null)
                .ToListAsync(ct))
            .Where(viewer.Sees)
            .ToList();
        var ids = payments.Select(p => p.Id).ToList();
        var occurrences = (await db.PaymentOccurrences.AsNoTracking().Where(o => ids.Contains(o.PaymentId)).ToListAsync(ct))
            .ToLookup(o => o.PaymentId);
        return [.. payments.Select(p => (p, occurrences[p.Id].ToList()))];
    }

    public static DuePaymentDto Due(
        RecurringPayment p, IReadOnlyCollection<PaymentOccurrence> occurrences, DateOnly date, DateOnly today, PaymentViewer viewer)
    {
        var known = occurrences.FirstOrDefault(o => o.DueDate == date);
        var state = known?.Status == OccurrenceStatus.Paid ? DueState.Paid
            : date >= today ? DueState.Upcoming
            : p.IsAutomatic ? DueState.ToConfirm
            : DueState.Overdue;
        return new DuePaymentDto(
            p.Id, p.Name, p.Category, date, known?.AmountCents ?? p.AmountCents, p.IsVariable && known?.AmountCents is null, state,
            p.Method, p.IsAutomatic, p.OwnerUserId is not null, p.ResponsibleUserId,
            known?.ProtectedReference is not null && state != DueState.Paid, viewer.CanPay(p));
    }

    /// <summary>O que está por resolver até um dia (atrasos incluídos), por ordem; para o Hoje.</summary>
    public static async Task<List<DuePaymentDto>> UpToAsync(
        KubicoDbContext db, Guid householdId, PaymentViewer viewer, DateOnly today, DateOnly to, CancellationToken ct) =>
        [.. (await LoadAsync(db, householdId, viewer, ended: false, ct))
            .SelectMany(x => x.Payment.Unresolved(x.Occurrences, to).Select(d => Due(x.Payment, x.Occurrences, d, today, viewer)))
            .OrderBy(d => d.DueDate).ThenBy(d => d.Name, StringComparer.CurrentCultureIgnoreCase)];

    /// <summary>Os vencimentos de um intervalo, pagos incluídos; para o calendário.</summary>
    public static async Task<List<DuePaymentDto>> BetweenAsync(
        KubicoDbContext db, Guid householdId, PaymentViewer viewer, DateOnly today, DateOnly from, DateOnly to, CancellationToken ct) =>
        [.. (await LoadAsync(db, householdId, viewer, ended: false, ct))
            .SelectMany(x => x.Payment.Unresolved(x.Occurrences, to)
                .Concat(x.Occurrences.Where(o => o.Status == OccurrenceStatus.Paid && o.DueDate <= to).Select(o => o.DueDate))
                .Where(d => d >= from)
                .Select(d => Due(x.Payment, x.Occurrences, d, today, viewer)))
            .OrderBy(d => d.DueDate).ThenBy(d => d.Name, StringComparer.CurrentCultureIgnoreCase)];
}
