using System.ComponentModel.DataAnnotations;
using System.Security.Claims;
using Kubico.Api.Common;
using Kubico.Api.Households;
using Kubico.Api.Realtime;
using Kubico.Domain.Calendar;
using Kubico.Domain.Households;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Calendar;

/// <summary><c>Url</c>: ao mudar, null deixa o que lá está. <c>MemberUserId</c>: de quem são; null, da casa toda.</summary>
public record SaveOutsideCalendarRequest(
    [property: Required, StringLength(OutsideCalendar.MaxName, MinimumLength = 1)] string Name,
    [property: StringLength(OutsideCalendar.MaxUrl)] string? Url = null,
    Guid? MemberUserId = null,
    EventVisibility Visibility = EventVisibility.Household,
    Guid? Id = null);

/// <summary>O endereço nunca volta: é um segredo de quem o deu.</summary>
public record OutsideCalendarDto(
    Guid Id, string Name, Guid? MemberUserId, EventVisibility Visibility, bool CanEdit, bool CanHide, DateTimeOffset? ReadAt,
    DateTimeOffset? FailingSince, int Unsupported);

/// <summary>Uma ocorrência de fora no calendário. <c>Calendar</c> é null nos que só se veem como ocupados.</summary>
public record OutsideEventDto(
    string Title, string? Location, DateTimeOffset? StartsAt, DateTimeOffset? EndsAt, DateOnly? StartDate, DateOnly? EndDate,
    Guid? UserId, string? Calendar, bool IsBusy = false);

/// <summary>
/// Calendários de fora: seguir o endereço .ics da escola, do clube ou do trabalho. Ver é de quem vê o calendário; juntar
/// é de quem o gere (nunca as crianças). Um que não é da casa só o seu dono o vê na lista, muda ou apaga (404 aos
/// outros). Os pedidos que vão lá fora têm o limite por minuto dos convites.
/// </summary>
public static class OutsideCalendarEndpoints
{
    public static RouteGroupBuilder MapOutsideCalendarEndpoints(this RouteGroupBuilder api)
    {
        var group = api.MapGroup("/households/{householdId:guid}/outside-calendars").WithTags("Calendar").RequireAuthorization();
        group.MapGet("/", GetAll);
        group.MapPost("/", Create).RequireRateLimiting(RateLimits.Invites);
        group.MapPut("/{calendarId:guid}", Update).RequireRateLimiting(RateLimits.Invites);
        group.MapPost("/{calendarId:guid}/refresh", Refresh).RequireRateLimiting(RateLimits.Invites);
        group.MapDelete("/{calendarId:guid}", Delete);
        return api;
    }

    /// <summary>
    /// O que há de fora entre dois dias (inclusive), como esta pessoa o vê; <paramref name="viewer"/> a null é um ecrã que
    /// toda a casa vê. O único sítio que decide o que se mostra destes eventos.
    /// </summary>
    internal static async Task<List<OutsideEventDto>> BetweenAsync(
        KubicoDbContext db, Guid householdId, Guid? viewer, DateOnly first, DateOnly last, TimeZoneInfo zone, string language, CancellationToken ct)
    {
        var calendars = await VisibleAsync(db, householdId, viewer, ct);
        if (calendars.Count == 0)
        {
            return [];
        }

        var ids = calendars.Keys.ToList();
        var (from, to) = (ZonedTime.StartOfDay(first, zone), ZonedTime.StartOfDay(last.AddDays(1), zone));
        var events = await db.OutsideEvents.AsNoTracking()
            .Where(e => ids.Contains(e.CalendarId)
                && ((e.StartsAt < to && (e.EndsAt > from || e.StartsAt >= from)) || (e.StartDate <= last && e.EndDate >= first)))
            .ToListAsync(ct);
        return [.. events.OrderBy(e => e.StartDate is null).ThenBy(e => e.StartDate).ThenBy(e => e.StartsAt)
            .Select(e => ToDto(e, calendars[e.CalendarId], viewer, language))];
    }

    /// <summary>Os calendários de que esta pessoa vê alguma coisa, nem que seja só "Ocupado".</summary>
    private static Task<Dictionary<Guid, OutsideCalendar>> VisibleAsync(
        KubicoDbContext db, Guid householdId, Guid? viewer, CancellationToken ct) =>
        db.OutsideCalendars.AsNoTracking()
            .Where(c => c.HouseholdId == householdId
                && (c.Visibility != EventVisibility.Private || (viewer != null && c.OwnerUserId == viewer)))
            .ToDictionaryAsync(c => c.Id, ct);

    /// <summary>Os eventos de fora que esta pessoa vê por inteiro (para a procura).</summary>
    internal static async Task<List<(OutsideEvent Event, OutsideCalendar Calendar)>> OpenEventsAsync(
        KubicoDbContext db, Guid householdId, Guid viewer, CancellationToken ct)
    {
        var calendars = (await VisibleAsync(db, householdId, viewer, ct)).Values.Where(c => c.IsOpenTo(viewer)).ToDictionary(c => c.Id);
        var ids = calendars.Keys.ToList();
        return [.. (await db.OutsideEvents.AsNoTracking().Where(e => ids.Contains(e.CalendarId) && e.Title != null).ToListAsync(ct))
            .Select(e => (e, calendars[e.CalendarId]))];
    }

    private static OutsideEventDto ToDto(OutsideEvent e, OutsideCalendar calendar, Guid? viewer, string language)
    {
        var open = calendar.IsOpenTo(viewer);
        var busy = !open || e.Title is null;
        return new OutsideEventDto(
            busy || e.Title == "Sem título" ? Texts.Translate(busy ? "Ocupado" : "Sem título", language) : e.Title!,
            open ? e.Location : null, e.StartsAt, e.EndsAt, e.StartDate, e.EndDate, calendar.MemberUserId,
            open ? calendar.Name : null, busy);
    }

    private static async Task<IResult> GetAll(
        Guid householdId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access, CancellationToken ct)
    {
        var me = principal.GetUserId();
        var (role, level, error) = await access.RequireAsync(me, householdId, HouseholdModule.Calendar, ModuleAccess.View, ct);
        return error ?? Results.Ok((await VisibleAsync(db, householdId, me, ct)).Values
            .Where(c => c.IsOpenTo(me))
            .OrderBy(c => c.Name, StringComparer.CurrentCultureIgnoreCase)
            .Select(c => ToDto(c, me, CanManage(role!.Value, level))));
    }

    private static async Task<IResult> Create(
        Guid householdId, SaveOutsideCalendarRequest request, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        OutsideCalendarService service, IOutsideCalendarReader reader, TimeProvider clock, CancellationToken ct)
    {
        var me = principal.GetUserId();
        if (await RequireManageAsync(me, householdId, access, ct) is { } error)
        {
            return error;
        }

        object Dto(OutsideCalendar c) => ToDto(c, me, true);
        var mine = db.OutsideCalendars.Where(c => c.Visibility == EventVisibility.Household || c.OwnerUserId == me);
        if (await CreateOnce.FindAsync(mine, request.Id, householdId, Dto, ct) is { } repeated)
        {
            return repeated;
        }

        if (await db.OutsideCalendars.CountAsync(c => c.HouseholdId == householdId, ct) >= OutsideCalendar.MaxPerHousehold)
        {
            return Results.Problem(title: $"Cada casa segue até {OutsideCalendar.MaxPerHousehold} calendários de fora.",
                statusCode: StatusCodes.Status409Conflict);
        }

        var calendar = new OutsideCalendar
        {
            Id = request.Id ?? Guid.NewGuid(), HouseholdId = householdId, Name = request.Name, CreatedByUserId = me, CreatedAt = clock.GetUtcNow(),
        };
        if (await ApplyAsync(calendar, request, me, db, ct) is { } invalid)
        {
            return invalid;
        }

        if (OutsideCalendarService.ParseUrl(request.Url) is not { } url)
        {
            return InvalidUrl();
        }

        try
        {
            // Lê-se antes de gravar: um endereço que não serve diz-se logo.
            calendar.ProtectedUrl = service.Protect(url);
            var text = await reader.ReadAsync(url, null, ct);
            db.OutsideCalendars.Add(calendar);
            await service.ApplyAsync(calendar, text, ct);
        }
        catch (OutsideCalendarException e)
        {
            return Unreadable(e);
        }
        catch (DbUpdateException e) when (request.Id is not null && ApiExceptionHandler.IsUniqueViolation(e))
        {
            db.ChangeTracker.Clear();
            if (await CreateOnce.FindAsync(mine, request.Id, householdId, Dto, ct) is { } first)
            {
                return first;
            }

            throw;
        }

        return Results.Created($"/api/households/{householdId}/outside-calendars/{calendar.Id}", Dto(calendar));
    }

    private static async Task<IResult> Update(
        Guid householdId, Guid calendarId, SaveOutsideCalendarRequest request, ClaimsPrincipal principal, KubicoDbContext db,
        HouseholdAccess access, OutsideCalendarService service, IOutsideCalendarReader reader, HouseholdNotifier notifier,
        CancellationToken ct)
    {
        var me = principal.GetUserId();
        var (calendar, error) = await FindAsync(householdId, calendarId, me, db, access, ct);
        if (error is not null)
        {
            return error;
        }

        if (await ApplyAsync(calendar!, request, me, db, ct) is { } invalid)
        {
            return invalid;
        }

        if (!string.IsNullOrWhiteSpace(request.Url))
        {
            if (OutsideCalendarService.ParseUrl(request.Url) is not { } url)
            {
                return InvalidUrl();
            }

            try
            {
                var text = await reader.ReadAsync(url, null, ct);
                (calendar!.ProtectedUrl, calendar.ContentHash) = (service.Protect(url), null);
                await service.ApplyAsync(calendar, text, ct);
            }
            catch (OutsideCalendarException e)
            {
                return Unreadable(e);
            }
        }

        await db.SaveChangesAsync(ct);
        // A casa toda: pode ter deixado de ver o que via.
        await notifier.OutsideCalendarsChanged(householdId, null);
        return Results.Ok(ToDto(calendar!, me, true));
    }

    private static async Task<IResult> Refresh(
        Guid householdId, Guid calendarId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        OutsideCalendarService service, CancellationToken ct)
    {
        var me = principal.GetUserId();
        var (calendar, error) = await FindAsync(householdId, calendarId, me, db, access, ct);
        if (error is not null)
        {
            return error;
        }

        return await service.RefreshAsync(calendar!, ct) ? Results.Ok(ToDto(calendar!, me, true)) : Unreadable(new OutsideCalendarException());
    }

    private static async Task<IResult> Delete(
        Guid householdId, Guid calendarId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, CancellationToken ct)
    {
        var (calendar, error) = await FindAsync(householdId, calendarId, principal.GetUserId(), db, access, ct);
        if (error is not null)
        {
            return error;
        }

        var owner = calendar!.Visibility == EventVisibility.Private ? calendar.OwnerUserId : null;
        db.OutsideCalendars.Remove(calendar);
        await db.SaveChangesAsync(ct);
        await notifier.OutsideCalendarsChanged(householdId, owner);
        return Results.NoContent();
    }

    private static bool CanManage(HouseholdRole role, ModuleAccess level) => role is not HouseholdRole.Child && level >= ModuleAccess.Manage;

    private static async Task<IResult?> RequireManageAsync(Guid me, Guid householdId, HouseholdAccess access, CancellationToken ct)
    {
        var (role, _, error) = await access.RequireAsync(me, householdId, HouseholdModule.Calendar, ModuleAccess.Manage, ct);
        return error ?? (role is HouseholdRole.Child
            ? Results.Problem(title: "Pede a um adulto para juntar calendários de fora.", statusCode: StatusCodes.Status403Forbidden)
            : null);
    }

    private static async Task<(OutsideCalendar?, IResult?)> FindAsync(
        Guid householdId, Guid calendarId, Guid me, KubicoDbContext db, HouseholdAccess access, CancellationToken ct)
    {
        if (await RequireManageAsync(me, householdId, access, ct) is { } error)
        {
            return (null, error);
        }

        var calendar = await db.OutsideCalendars.SingleOrDefaultAsync(c => c.Id == calendarId && c.HouseholdId == householdId, ct);
        return calendar is null || !calendar.IsOpenTo(me) ? (null, Results.NotFound()) : (calendar, null);
    }

    private static async Task<IResult?> ApplyAsync(
        OutsideCalendar calendar, SaveOutsideCalendarRequest request, Guid me, KubicoDbContext db, CancellationToken ct)
    {
        var name = request.Name.Trim();
        if (name.Length == 0)
        {
            return Invalid("name", "Dá um nome ao calendário.");
        }

        var hidden = request.Visibility != EventVisibility.Household;
        if (hidden && calendar.CreatedByUserId != me)
        {
            return Results.Problem(title: "Só quem juntou este calendário o pode esconder.", statusCode: StatusCodes.Status403Forbidden);
        }

        // Um calendário só de alguém é dessa pessoa.
        var member = hidden ? me : request.MemberUserId;
        if (member is { } who && !await db.Memberships.AnyAsync(m => m.HouseholdId == calendar.HouseholdId && m.UserId == who, ct))
        {
            return Invalid("memberUserId", "Essa pessoa não está na casa.");
        }

        (calendar.Name, calendar.MemberUserId, calendar.Visibility, calendar.OwnerUserId) = (name, member, request.Visibility, hidden ? me : null);
        return null;
    }

    private static OutsideCalendarDto ToDto(OutsideCalendar c, Guid me, bool canManage) => new(
        c.Id, c.Name, c.MemberUserId, c.Visibility, canManage, canManage && c.CreatedByUserId == me, c.ReadAt, c.FailingSince, c.Unsupported);

    private static IResult InvalidUrl() => Invalid("url", "Cola o endereço completo do calendário (começa por https:// ou webcal://).");

    private static IResult Unreadable(OutsideCalendarException e) =>
        Results.Problem(title: e.Message, statusCode: StatusCodes.Status422UnprocessableEntity);

    private static IResult Invalid(string field, string message) =>
        Results.ValidationProblem(new Dictionary<string, string[]> { [field] = [message] });
}
