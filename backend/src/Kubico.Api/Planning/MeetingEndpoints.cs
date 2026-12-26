using System.ComponentModel.DataAnnotations;
using System.Security.Claims;
using Kubico.Api.Calendar;
using Kubico.Api.Chores;
using Kubico.Api.Common;
using Kubico.Api.Meals;
using Kubico.Api.Realtime;
using Kubico.Domain.Calendar;
using Kubico.Domain.Households;
using Kubico.Domain.Planning;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Planning;

public record MeetingRecordDto(DateOnly WeekOf, string? Notes, DateTimeOffset FinishedAt);

/// <summary>
/// Tudo o que se vê na reunião, de <c>From</c> (hoje) a <c>To</c> (domingo da semana que se prepara). As áreas que quem
/// pede não vê vêm a null.
/// </summary>
public record MeetingDto(
    DateOnly WeekOf, DateOnly From, DateOnly To, DayOfWeek? RemindOn, TimeOnly? RemindAt, MeetingRecordDto? Done,
    MeetingRecordDto? Previous, int? ChoresDone, object? Chores, object? Calendar, object? Meals, object? Payments,
    object? Responsibilities);

public record FinishMeetingRequest(DateOnly WeekOf, [property: StringLength(WeeklyMeeting.MaxNotes)] string? Notes);

/// <summary>O dia e a hora do lembrete; os dois a null desligam-no.</summary>
public record MeetingReminderRequest(DayOfWeek? Day, TimeOnly? At);

/// <summary>
/// A reunião da semana: cinco minutos dos adultos para verem o que ficou e a semana que vem. Costuma ver-se em conjunto
/// num só ecrã: como no painel de cozinha, os eventos privados e os pagamentos pessoais de quem lá tem a sessão não
/// entram.
/// </summary>
public static class MeetingEndpoints
{
    public static RouteGroupBuilder MapMeetingEndpoints(this RouteGroupBuilder api)
    {
        var group = api.MapGroup("/households/{householdId:guid}/meeting")
            .WithTags("Planning")
            .RequireAuthorization();
        group.MapGet("/", Get);
        group.MapPut("/", Finish);
        group.MapPut("/reminder", SaveReminder);
        return api;
    }

    private static async Task<IResult> Get(
        Guid householdId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access, TimeProvider clock, HttpContext http,
        CancellationToken ct)
    {
        var (role, error) = await access.RequireMemberAsync(principal.GetUserId(), householdId, ct, r => r.CanManageContent());
        if (error is not null)
        {
            return error;
        }

        var now = clock.GetUtcNow();
        var household = await db.Households.AsNoTracking().SingleAsync(h => h.Id == householdId, ct);
        var today = household.Today(now);
        var week = WeeklyMeeting.WeekFor(today);
        var to = week.AddDays(6);
        var records = await db.WeeklyMeetings.AsNoTracking()
            .Where(m => m.HouseholdId == householdId && m.WeekOf <= week)
            .OrderByDescending(m => m.WeekOf).Take(2).ToListAsync(ct);

        var chores = await ChoreEndpoints.GetChores(householdId, null, principal, db, access, ct);
        var calendar = await CalendarEndpoints.GetCalendar(
            householdId, today, to, principal, db, access, clock, http, ct, CalendarEndpoints.HouseholdAudience);
        var meals = await MealEndpoints.GetPlan(householdId, today, to, principal, db, access, ct);
        var (viewer, paymentsError) = await Payments.PaymentEndpoints.RequireAsync(
            principal.GetUserId(), householdId, ModuleAccess.View, access, ct);
        var payments = paymentsError is not null
            ? null
            : await Payments.PaymentQueries.UpToAsync(db, householdId, viewer with { UserId = Guid.Empty }, today, to, ct);
        var since = ZonedTime.StartOfDay(today.AddDays(-6), household.TimeZone);
        int? done = await access.GetAccessAsync(householdId, role!.Value, HouseholdModule.Chores, ct) < ModuleAccess.View
            ? null
            : await db.ChoreCompletions.CountAsync(
                c => c.Chore.HouseholdId == householdId && c.CompletedAt >= since && c.RejectedAt == null, ct);
        var responsibilities = await ResponsibilityEndpoints.Get(householdId, principal, db, access, clock, ct);

        return Results.Ok(new MeetingDto(
            week, today, to, household.MeetingDay, household.MeetingAt,
            ToDto(records.FirstOrDefault(m => m.WeekOf == week)), ToDto(records.FirstOrDefault(m => m.WeekOf < week)),
            done, Value(chores), Value(calendar), Value(meals), payments, Value(responsibilities)));
    }

    /// <summary>Acaba a reunião (ou muda o que ficou escrito): uma por casa e por semana.</summary>
    private static async Task<IResult> Finish(
        Guid householdId, FinishMeetingRequest request, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        var (_, error) = await access.RequireMemberAsync(principal.GetUserId(), householdId, ct, r => r.CanManageContent());
        if (error is not null)
        {
            return error;
        }

        // A semana que se via no ecrã: a reunião pode acabar depois da meia-noite.
        var now = clock.GetUtcNow();
        var today = (await db.Households.AsNoTracking().SingleAsync(h => h.Id == householdId, ct)).Today(now);
        if (request.WeekOf != WeeklyMeeting.WeekFor(today) && request.WeekOf != WeeklyMeeting.WeekFor(today.AddDays(-1)))
        {
            return Results.Problem(title: "Esta reunião já é de outra semana. Volta a abri-la.", statusCode: StatusCodes.Status409Conflict);
        }

        var meeting = await db.WeeklyMeetings.SingleOrDefaultAsync(m => m.HouseholdId == householdId && m.WeekOf == request.WeekOf, ct);
        if (meeting is null)
        {
            meeting = new WeeklyMeeting { HouseholdId = householdId, WeekOf = request.WeekOf };
            db.WeeklyMeetings.Add(meeting);
        }

        meeting.Notes = string.IsNullOrWhiteSpace(request.Notes) ? null : request.Notes.Trim();
        meeting.FinishedByUserId = principal.GetUserId();
        meeting.FinishedAt = now;
        await db.SaveChangesAsync(ct);
        await notifier.PlanningChanged(householdId, ct);
        return Results.Ok(ToDto(meeting));
    }

    private static async Task<IResult> SaveReminder(
        Guid householdId, MeetingReminderRequest request, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        var (_, error) = await access.RequireMemberAsync(principal.GetUserId(), householdId, ct, r => r.CanManageContent());
        if (error is not null)
        {
            return error;
        }

        if (request.Day is null != request.At is null)
        {
            return Results.ValidationProblem(new Dictionary<string, string[]> { ["at"] = ["Escolhe o dia e a hora."] });
        }

        var household = await db.Households.SingleAsync(h => h.Id == householdId, ct);
        household.MeetingDay = request.Day;
        household.MeetingAt = request.At;
        household.MeetingSetAt = clock.GetUtcNow();
        await db.SaveChangesAsync(ct);
        await notifier.PlanningChanged(householdId, ct);
        return Results.NoContent();
    }

    /// <summary>Se a reunião está marcada para hoje e ainda não se fez.</summary>
    public static async Task<bool> IsDueTodayAsync(KubicoDbContext db, Household household, DateOnly today, CancellationToken ct)
    {
        var week = WeeklyMeeting.WeekFor(today);
        return household.MeetingDay == today.DayOfWeek
            && !await db.WeeklyMeetings.AnyAsync(m => m.HouseholdId == household.Id && m.WeekOf == week, ct);
    }

    private static MeetingRecordDto? ToDto(WeeklyMeeting? m) => m is null ? null : new(m.WeekOf, m.Notes, m.FinishedAt);

    private static object? Value(IResult result) =>
        result is IStatusCodeHttpResult { StatusCode: 200 } and IValueHttpResult { Value: var value } ? value : null;
}
