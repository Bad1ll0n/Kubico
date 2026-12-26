using System.ComponentModel.DataAnnotations;
using System.Security.Claims;
using Kubico.Api.Common;
using Kubico.Api.Notifications;
using Kubico.Api.Realtime;
using Kubico.Domain.Households;
using Kubico.Domain.Notifications;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Households;

public record CheckInDto(Guid Id, Guid UserId, CheckInPlace Place, string? Label, DateTimeOffset CreatedAt);

public record CheckInRequest(Guid? Id, CheckInPlace Place, [property: StringLength(CheckIn.MaxLabel)] string? Label = null);

/// <summary>Pedir a alguém da casa que avise quando chegar (a um sítio, ou só "quando chegares").</summary>
public record AskToCheckInRequest(Guid UserId, [property: StringLength(CheckIn.MaxLabel)] string? Where = null);

/// <summary>
/// "Cheguei bem": cada membro avisa com um toque que chegou a casa, à escola, ao trabalho ou a outro sítio, e a casa
/// recebe o aviso. Não há localização nem seguimento (é a pessoa que diz); guarda-se 30 dias e a app mostra os de
/// hoje. Também se pode pedir a alguém que avise quando chegar.
/// </summary>
public static class CheckInEndpoints
{
    public static RouteGroupBuilder MapCheckInEndpoints(this RouteGroupBuilder api)
    {
        var group = api.MapGroup("/households/{householdId:guid}/check-ins")
            .WithTags("CheckIns")
            .RequireAuthorization();

        group.MapGet("/", GetToday);
        group.MapPost("/", Create);
        group.MapPost("/ask", Ask);
        return api;
    }

    /// <summary>A última chegada de hoje (no fuso da casa) de cada membro.</summary>
    public static async Task<IResult> GetToday(
        Guid householdId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access, TimeProvider clock,
        CancellationToken ct)
    {
        var (_, error) = await access.RequireMemberAsync(principal.GetUserId(), householdId, ct);
        if (error is not null)
        {
            return error;
        }

        var household = await db.Households.AsNoTracking().SingleAsync(h => h.Id == householdId, ct);
        var start = StartOfToday(household, clock.GetUtcNow());
        var today = await db.CheckIns.AsNoTracking()
            .Where(c => c.HouseholdId == householdId && c.CreatedAt >= start)
            .ToListAsync(ct);
        return Results.Ok(today
            .GroupBy(c => c.UserId)
            .Select(g => g.OrderByDescending(c => c.CreatedAt).First())
            .OrderByDescending(c => c.CreatedAt)
            .Select(ToDto)
            .ToList());
    }

    private static async Task<IResult> Create(
        Guid householdId, CheckInRequest request, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, NotificationService notifications, TimeProvider clock, CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var (_, error) = await access.RequireMemberAsync(userId, householdId, ct);
        if (error is not null)
        {
            return error;
        }

        if (await CreateOnce.FindAsync(db.CheckIns, request.Id, householdId, c => ToDto(c), ct) is { } repeated)
        {
            return repeated;
        }

        var label = string.IsNullOrWhiteSpace(request.Label) ? null : request.Label.Trim();
        if (request.Place == CheckInPlace.Other && label is null)
        {
            return Invalid("label", "Diz onde chegaste.");
        }

        var now = clock.GetUtcNow();
        if (await db.CheckIns.CountAsync(c => c.UserId == userId && c.HouseholdId == householdId && c.CreatedAt > now.AddDays(-1), ct)
            >= CheckIn.MaxPerDay)
        {
            return Results.Problem(title: "Já avisaste muitas vezes hoje.", statusCode: StatusCodes.Status429TooManyRequests);
        }

        var checkIn = new CheckIn
        {
            Id = request.Id ?? Guid.NewGuid(), HouseholdId = householdId, UserId = userId, Place = request.Place,
            Label = request.Place == CheckInPlace.Other ? label : null, CreatedAt = now,
        };
        db.CheckIns.Add(checkIn);
        if (await CreateOnce.SaveAsync(db, db.CheckIns, request.Id, householdId, c => ToDto(c), ct) is { } raced)
        {
            return raced;
        }

        await notifier.CheckInsChanged(householdId, ct);
        var name = await db.Users.AsNoTracking().Where(u => u.Id == userId).Select(u => u.DisplayName).SingleAsync(ct);
        var members = await db.Memberships.AsNoTracking().Where(m => m.HouseholdId == householdId).Select(m => m.UserId).ToListAsync(ct);
        await notifications.NotifyAsync(
            householdId, members, userId, NotificationKind.CheckIn, Arrived(name, checkIn), null, checkIn.Id, ct);
        return Results.Created($"/api/households/{householdId}/check-ins/{checkIn.Id}", ToDto(checkIn));
    }

    private static async Task<IResult> Ask(
        Guid householdId, AskToCheckInRequest request, ClaimsPrincipal principal, KubicoDbContext db,
        HouseholdAccess access, NotificationService notifications, CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var (_, error) = await access.RequireMemberAsync(userId, householdId, ct);
        if (error is not null)
        {
            return error;
        }

        if (request.UserId == userId
            || !await db.Memberships.AnyAsync(m => m.HouseholdId == householdId && m.UserId == request.UserId, ct))
        {
            return Invalid("userId", "Escolhe alguém da casa.");
        }

        var name = await db.Users.AsNoTracking().Where(u => u.Id == userId).Select(u => u.DisplayName).SingleAsync(ct);
        var where = string.IsNullOrWhiteSpace(request.Where) ? null : request.Where.Trim();
        await notifications.NotifyAsync(
            householdId, [request.UserId], userId, NotificationKind.CheckInRequested,
            where is null ? $"{name} pede-te para avisares quando chegares" : $"{name} pede-te para avisares quando chegares: {where}",
            "Toca em «Cheguei bem» no Hoje.", null, ct);
        return Results.NoContent();
    }

    /// <summary>O texto do aviso ("Rita chegou à escola").</summary>
    public static string Arrived(string name, CheckIn c) => c.Place switch
    {
        CheckInPlace.Home => $"{name} chegou a casa",
        CheckInPlace.School => $"{name} chegou à escola",
        CheckInPlace.Work => $"{name} chegou ao trabalho",
        _ => $"{name} chegou: {c.Label}",
    };

    /// <summary>A meia-noite de hoje na casa, em UTC.</summary>
    private static DateTimeOffset StartOfToday(Household household, DateTimeOffset now)
    {
        var local = household.Today(now).ToDateTime(TimeOnly.MinValue, DateTimeKind.Unspecified);
        return new DateTimeOffset(local, household.TimeZone.GetUtcOffset(local)).ToUniversalTime();
    }

    public static CheckInDto ToDto(CheckIn c) => new(c.Id, c.UserId, c.Place, c.Label, c.CreatedAt);

    private static IResult Invalid(string field, string message) =>
        Results.ValidationProblem(new Dictionary<string, string[]> { [field] = [message] });
}
