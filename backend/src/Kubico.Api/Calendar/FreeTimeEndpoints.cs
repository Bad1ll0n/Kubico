using System.Security.Claims;
using Kubico.Api.Common;
using Kubico.Domain.Calendar;
using Kubico.Domain.Households;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Calendar;

/// <summary>Para quem, quanto tempo, em que dias (inclusive) e entre que horas do dia (meia-noite é o fim do dia).</summary>
public record FreeSlotsRequest(
    IReadOnlyList<Guid>? UserIds, int DurationMinutes, DateOnly From, DateOnly To, TimeOnly? Earliest = null, TimeOnly? Latest = null);

/// <summary>Livre de <c>StartsAt</c> até <c>FreeUntil</c> (pelo menos a duração pedida).</summary>
public record FreeSlotDto(DateTimeOffset StartsAt, DateTimeOffset FreeUntil);

/// <summary>
/// Tempo livre comum (fase 5G): até 5 horas em que as pessoas escolhidas estão livres, sem dizer o que ocupa as outras.
/// Um evento privado de outra pessoa não conta: se contasse, perguntar por ela dizia que está ocupada.
/// </summary>
public static class FreeTimeEndpoints
{
    public const int MaxDays = 31;

    public static RouteGroupBuilder MapFreeTimeEndpoints(this RouteGroupBuilder api)
    {
        api.MapPost("/households/{householdId:guid}/events/free-slots", FindSlots)
            .WithTags("Calendar")
            .RequireAuthorization();
        return api;
    }

    private static async Task<IResult> FindSlots(
        Guid householdId,
        FreeSlotsRequest request,
        ClaimsPrincipal principal,
        KubicoDbContext db,
        HouseholdAccess access,
        TimeProvider clock,
        CancellationToken ct)
    {
        var me = principal.GetUserId();
        var (_, _, error) = await access.RequireAsync(me, householdId, HouseholdModule.Calendar, ModuleAccess.View, ct);
        if (error is not null)
        {
            return error;
        }

        var earliest = request.Earliest ?? new TimeOnly(8, 0);
        var latest = request.Latest ?? new TimeOnly(22, 0);
        var errors = new Dictionary<string, string[]>();
        var people = (request.UserIds ?? []).ToHashSet();
        if (people.Count == 0
            || await db.Memberships.CountAsync(m => m.HouseholdId == householdId && people.Contains(m.UserId), ct) != people.Count)
        {
            errors["UserIds"] = ["Escolhe uma ou mais pessoas desta casa."];
        }

        if (request.DurationMinutes is < 15 or > 12 * 60)
        {
            errors["DurationMinutes"] = ["Escolhe uma duração entre 15 minutos e 12 horas."];
        }

        if (request.To < request.From || request.To.DayNumber - request.From.DayNumber >= MaxDays
            || !SupportedDates.IsSupported(request.From) || !SupportedDates.IsSupported(request.To))
        {
            errors["To"] = [$"Indica um intervalo de datas válido, com {MaxDays} dias no máximo."];
        }

        if (latest != TimeOnly.MinValue && latest <= earliest)
        {
            errors["Latest"] = ["O fim tem de ser depois do início."];
        }

        if (errors.Count > 0)
        {
            return Results.ValidationProblem(errors);
        }

        var zone = (await db.Households.AsNoTracking().SingleAsync(h => h.Id == householdId, ct)).TimeZone;
        // Uma margem de um dia de cada lado apanha as boleias e os eventos que passam a meia-noite.
        var (first, last) = (request.From.AddDays(-1), request.To.AddDays(1));
        var start = ZonedTime.StartOfDay(first, zone);
        var end = ZonedTime.StartOfDay(last.AddDays(1), zone);
        var events = await db.CalendarEvents.AsNoTracking()
            .VisibleTo(me)
            .Where(e => e.HouseholdId == householdId)
            .Where(e => (e.Recurrence != null && e.StartsAt < end && (e.RecurrenceEndDate == null || e.RecurrenceEndDate >= first))
                || (e.StartsAt < end && e.EndsAt > start))
            .ToListAsync(ct);
        var away = await db.MemberAbsences.AsNoTracking()
            .Where(a => a.HouseholdId == householdId && people.Contains(a.UserId) && a.StartDate <= request.To && a.EndDate >= request.From)
            .ToListAsync(ct);

        var busy = events.SelectMany(e => e.Occurrences(start, end, zone))
            .SelectMany(o => FreeTime.BusyTimes(o, people))
            .Concat(away.Select(a => new FreeSlot(ZonedTime.StartOfDay(a.StartDate, zone), ZonedTime.StartOfDay(a.EndDate.AddDays(1), zone))));
        var slots = FreeTime.Find(
            busy, request.From, request.To, earliest, latest, TimeSpan.FromMinutes(request.DurationMinutes), clock.GetUtcNow(), zone);
        return Results.Ok(slots.Select(s => new FreeSlotDto(s.Start, s.End)));
    }
}
