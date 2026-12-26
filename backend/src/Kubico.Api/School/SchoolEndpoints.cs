using System.ComponentModel.DataAnnotations;
using System.Globalization;
using System.Security.Claims;
using Kubico.Api.Common;
using Kubico.Api.Households;
using Kubico.Api.Realtime;
using Kubico.Domain.Calendar;
using Kubico.Domain.Households;
using Kubico.Domain.School;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.School;

/// <summary>A escola, a turma e os contactos (pedido e resposta).</summary>
public record SchoolCardDto(
    [property: StringLength(100)] string? School = null,
    [property: StringLength(40)] string? ClassName = null,
    [property: StringLength(100)] string? Teacher = null,
    [property: StringLength(200)] string? TeacherContact = null,
    [property: StringLength(40)] string? SchoolPhone = null,
    [property: StringLength(1000)] string? Notes = null,
    DateOnly? PausedUntil = null);

/// <summary>Uma aula: "Monday", "08:30", "09:20".</summary>
public record LessonDto(
    DayOfWeek Day,
    string Start,
    string End,
    [property: Required, StringLength(SchoolLesson.MaxSubject)] string Subject,
    [property: StringLength(SchoolLesson.MaxRoom)] string? Room = null);

/// <summary>O horário inteiro de uma pessoa: substitui o que lá estava.</summary>
public record TimetableRequest([property: MaxLength(SchoolLesson.MaxPerWeek)] List<LessonDto> Lessons);

public record SchoolWorkRequest(
    Guid? Id,
    SchoolWorkKind Kind,
    [property: Required, StringLength(SchoolWork.MaxTitle)] string Title,
    DateOnly DueDate,
    [property: StringLength(SchoolLesson.MaxSubject)] string? Subject = null,
    [property: StringLength(SchoolWork.MaxNotes)] string? Notes = null,
    [property: StringLength(SchoolWork.MaxResult)] string? Result = null);

public record SchoolWorkDto(
    Guid Id, Guid UserId, SchoolWorkKind Kind, string? Subject, string Title, DateOnly DueDate, string? Notes, string? Result,
    DateTimeOffset? DoneAt, Guid CreatedByUserId, DateTimeOffset UpdatedAt);

/// <summary>A escola de uma pessoa, como a vê quem pede.</summary>
public record StudentDto(
    Guid UserId, bool CanEdit, SchoolCardDto? Card, IReadOnlyList<LessonDto> Lessons, IReadOnlyList<SchoolWorkDto> Work);

/// <summary>A escola no Hoje: as aulas de hoje e o que falta fazer nos próximos dias, por pessoa.</summary>
public record SchoolTodayDto(Guid UserId, IReadOnlyList<LessonDto> Lessons, IReadOnlyList<SchoolWorkDto> Work);

/// <summary>
/// A escola: o horário, os trabalhos de casa, os testes, o que é preciso levar e os contactos. Não é uma área com
/// permissões: é de cada pessoa. Cada um vê a sua; os adultos veem e mudam a das crianças; ninguém vê a de outro
/// adulto (404). As crianças não mudam o horário nem os contactos, mas juntam trabalhos (e só mudam os que juntaram)
/// e marcam qualquer um como feito. Nada disto vai para o histórico.
/// </summary>
public static class SchoolEndpoints
{
    /// <summary>O que se mostra no ecrã: de há tantos dias para a frente.</summary>
    private const int PastDays = 60;

    /// <summary>No Hoje: o que é para os próximos dias, e o que ficou por fazer há pouco tempo.</summary>
    private const int TodayAhead = 7;
    private const int TodayLate = 7;

    public static RouteGroupBuilder MapSchoolEndpoints(this RouteGroupBuilder api)
    {
        var group = api.MapGroup("/households/{householdId:guid}/school")
            .WithTags("School")
            .RequireAuthorization();

        group.MapGet("/", GetSchool);
        group.MapPut("/{userId:guid}/card", SaveCard);
        group.MapPut("/{userId:guid}/lessons", SaveLessons);
        group.MapPost("/{userId:guid}/work", CreateWork);
        group.MapPut("/work/{workId:guid}", UpdateWork);
        group.MapDelete("/work/{workId:guid}", DeleteWork);
        group.MapPut("/work/{workId:guid}/done", (Guid householdId, Guid workId, ClaimsPrincipal p, KubicoDbContext db, HouseholdAccess a, HouseholdNotifier n, TimeProvider c, CancellationToken ct)
            => MarkDone(householdId, workId, true, p, db, a, n, c, ct));
        group.MapDelete("/work/{workId:guid}/done", (Guid householdId, Guid workId, ClaimsPrincipal p, KubicoDbContext db, HouseholdAccess a, HouseholdNotifier n, TimeProvider c, CancellationToken ct)
            => MarkDone(householdId, workId, false, p, db, a, n, c, ct));
        return api;
    }

    /// <summary>De quem é que esta pessoa vê a escola (ela primeiro) e quais pode mudar.</summary>
    private sealed record Students(Guid Viewer, HouseholdRole Role, IReadOnlyList<Guid> Visible)
    {
        public bool CanSee(Guid person) => Visible.Contains(person);

        public bool CanEdit(Guid person) => CanSee(person) && Role is not HouseholdRole.Child;

        public bool CanChange(SchoolWork work) => CanEdit(work.UserId) || CanSee(work.UserId) && work.CreatedByUserId == Viewer;
    }

    private static async Task<Students> StudentsAsync(KubicoDbContext db, Guid householdId, Guid viewer, HouseholdRole role, CancellationToken ct)
    {
        var children = role.CanManageContent()
            ? await db.Memberships.AsNoTracking()
                .Where(m => m.HouseholdId == householdId && m.Role == HouseholdRole.Child && m.UserId != viewer)
                .OrderBy(m => m.User.DisplayName)
                .Select(m => m.UserId)
                .ToListAsync(ct)
            : [];
        return new Students(viewer, role, [viewer, .. children]);
    }

    /// <summary>De quem esta pessoa vê a escola: a sua e, para os adultos, a das crianças.</summary>
    internal static async Task<IReadOnlyList<Guid>> VisibleToAsync(
        KubicoDbContext db, Guid householdId, Guid viewer, HouseholdRole role, CancellationToken ct) =>
        (await StudentsAsync(db, householdId, viewer, role, ct)).Visible;

    private static async Task<(Students? Students, IResult? Error)> RequireAsync(
        Guid householdId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access, CancellationToken ct)
    {
        var me = principal.GetUserId();
        var (role, error) = await access.RequireMemberAsync(me, householdId, ct);
        return error is not null ? (null, error) : (await StudentsAsync(db, householdId, me, role!.Value, ct), null);
    }

    private static async Task<IResult> GetSchool(
        Guid householdId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access, TimeProvider clock, CancellationToken ct)
    {
        var (students, error) = await RequireAsync(householdId, principal, db, access, ct);
        if (error is not null)
        {
            return error;
        }

        var visible = students!.Visible;
        var household = await db.Households.AsNoTracking().SingleAsync(h => h.Id == householdId, ct);
        var since = household.Today(clock.GetUtcNow()).AddDays(-PastDays);
        var cards = await db.SchoolCards.AsNoTracking()
            .Where(c => c.HouseholdId == householdId && visible.Contains(c.UserId))
            .ToDictionaryAsync(c => c.UserId, ct);
        var lessons = await LessonsAsync(db, householdId, visible, ct);
        var work = await db.SchoolWorks.AsNoTracking()
            .Where(w => w.HouseholdId == householdId && visible.Contains(w.UserId) && w.DueDate >= since)
            .ToListAsync(ct);
        return Results.Ok(visible.Select(id => new StudentDto(
            id,
            students.CanEdit(id),
            cards.TryGetValue(id, out var card) ? ToDto(card) : null,
            [.. lessons.Where(l => l.UserId == id).Select(ToDto)],
            Sorted(work.Where(w => w.UserId == id)))).ToList());
    }

    /// <summary>
    /// A escola no Hoje, minha e (para os adultos) das crianças: as aulas de hoje, exceto nas férias e nos feriados, e o
    /// que falta fazer até daqui a uma semana. Quem não tem nada fica de fora.
    /// </summary>
    public static async Task<List<SchoolTodayDto>> TodayForAsync(
        KubicoDbContext db, Guid householdId, Guid userId, HouseholdRole role, DateOnly today, CancellationToken ct)
    {
        var visible = (await StudentsAsync(db, householdId, userId, role, ct)).Visible;
        var from = today.AddDays(-TodayLate);
        var to = today.AddDays(TodayAhead);
        var work = await db.SchoolWorks.AsNoTracking()
            .Where(w => w.HouseholdId == householdId && visible.Contains(w.UserId) && w.DoneAt == null
                && w.DueDate >= from && w.DueDate <= to)
            .ToListAsync(ct);
        // Um teste que já passou não é um atraso.
        work.RemoveAll(w => w.Kind is SchoolWorkKind.Test && w.DueDate < today);

        var lessons = new List<SchoolLesson>();
        if (!PortugueseHolidays.Between(today, today).Any())
        {
            var paused = await db.SchoolCards.AsNoTracking()
                .Where(c => c.HouseholdId == householdId && c.PausedUntil >= today)
                .Select(c => c.UserId)
                .ToListAsync(ct);
            lessons = (await LessonsAsync(db, householdId, visible, ct))
                .Where(l => l.Day == today.DayOfWeek && !paused.Contains(l.UserId))
                .ToList();
        }

        return visible
            .Select(id => new SchoolTodayDto(
                id, [.. lessons.Where(l => l.UserId == id).Select(ToDto)], Sorted(work.Where(w => w.UserId == id))))
            .Where(s => s.Lessons.Count > 0 || s.Work.Count > 0)
            .ToList();
    }

    private static async Task<IResult> SaveCard(
        Guid householdId, Guid userId, SchoolCardDto request, ClaimsPrincipal principal, KubicoDbContext db,
        HouseholdAccess access, HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        var (students, error) = await RequireAsync(householdId, principal, db, access, ct);
        if ((error ?? Editable(students!, userId)) is { } refused)
        {
            return refused;
        }

        if (request.PausedUntil is { } until && !SupportedDates.IsSupported(until))
        {
            return Invalid("pausedUntil", "Escolhe uma data válida.");
        }

        var card = await db.SchoolCards.SingleOrDefaultAsync(c => c.HouseholdId == householdId && c.UserId == userId, ct);
        if (card is null)
        {
            card = new SchoolCard { HouseholdId = householdId, UserId = userId };
            db.SchoolCards.Add(card);
        }

        card.School = Clean(request.School);
        card.ClassName = Clean(request.ClassName);
        card.Teacher = Clean(request.Teacher);
        card.TeacherContact = Clean(request.TeacherContact);
        card.SchoolPhone = Clean(request.SchoolPhone);
        card.Notes = Clean(request.Notes);
        card.PausedUntil = request.PausedUntil;
        card.UpdatedAt = clock.GetUtcNow();
        await db.SaveChangesAsync(ct);
        await notifier.SchoolChanged(householdId, ct);
        return Results.Ok(ToDto(card));
    }

    private static async Task<IResult> SaveLessons(
        Guid householdId, Guid userId, TimetableRequest request, ClaimsPrincipal principal, KubicoDbContext db,
        HouseholdAccess access, HouseholdNotifier notifier, CancellationToken ct)
    {
        var (students, error) = await RequireAsync(householdId, principal, db, access, ct);
        if ((error ?? Editable(students!, userId)) is { } refused)
        {
            return refused;
        }

        var lessons = new List<SchoolLesson>();
        foreach (var l in request.Lessons ?? [])
        {
            if (Clean(l.Subject) is not { } subject)
            {
                return Invalid("lessons", "Diz a disciplina de cada aula.");
            }

            if (ParseTime(l.Start) is not { } start || ParseTime(l.End) is not { } end || end <= start)
            {
                return Invalid("lessons", "Uma aula acaba depois de começar.");
            }

            lessons.Add(new SchoolLesson
            {
                HouseholdId = householdId, UserId = userId, Day = l.Day, StartTime = start, EndTime = end, Subject = subject, Room = Clean(l.Room),
            });
        }

        lessons = [.. lessons.OrderBy(l => l.Day).ThenBy(l => l.StartTime)];
        if (lessons.Zip(lessons.Skip(1)).Any(p => p.First.Day == p.Second.Day && p.Second.StartTime < p.First.EndTime))
        {
            return Invalid("lessons", "Há duas aulas à mesma hora.");
        }

        await using (var transaction = await db.Database.BeginTransactionAsync(ct))
        {
            await db.SchoolLessons.Where(l => l.HouseholdId == householdId && l.UserId == userId).ExecuteDeleteAsync(ct);
            db.SchoolLessons.AddRange(lessons);
            await db.SaveChangesAsync(ct);
            await transaction.CommitAsync(ct);
        }

        await notifier.SchoolChanged(householdId, ct);
        return Results.Ok(lessons.Select(ToDto).ToList());
    }

    private static async Task<IResult> CreateWork(
        Guid householdId, Guid userId, SchoolWorkRequest request, ClaimsPrincipal principal, KubicoDbContext db,
        HouseholdAccess access, HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        var (students, error) = await RequireAsync(householdId, principal, db, access, ct);
        if (error is not null)
        {
            return error;
        }

        if (!students!.CanSee(userId))
        {
            return Results.NotFound();
        }

        // Só entre os desta pessoa: um id de outra não pode mostrar o que ela tem.
        var own = db.SchoolWorks.Where(w => w.UserId == userId);
        if (await CreateOnce.FindAsync(own, request.Id, householdId, w => ToDto(w), ct) is { } repeated)
        {
            return repeated;
        }

        var now = clock.GetUtcNow();
        var work = new SchoolWork
        {
            Id = request.Id ?? Guid.NewGuid(), HouseholdId = householdId, UserId = userId, CreatedByUserId = students.Viewer,
            CreatedAt = now, UpdatedAt = now,
        };
        if (Apply(work, request) is { } invalid)
        {
            return invalid;
        }

        db.SchoolWorks.Add(work);
        if (await CreateOnce.SaveAsync(db, own, request.Id, householdId, w => ToDto(w), ct) is { } raced)
        {
            return raced;
        }

        await notifier.SchoolChanged(householdId, ct);
        return Results.Created($"/api/households/{householdId}/school/work/{work.Id}", ToDto(work));
    }

    private static async Task<IResult> UpdateWork(
        Guid householdId, Guid workId, SchoolWorkRequest request, ClaimsPrincipal principal, KubicoDbContext db,
        HouseholdAccess access, HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        var (work, students, error) = await FindAsync(householdId, workId, principal, db, access, ct);
        if (error is not null)
        {
            return error;
        }

        if (!students!.CanChange(work!))
        {
            return Forbidden("Só mudas os trabalhos que juntaste.");
        }

        if (Apply(work!, request) is { } invalid)
        {
            return invalid;
        }

        work!.UpdatedAt = clock.GetUtcNow();
        await db.SaveChangesAsync(ct);
        await notifier.SchoolChanged(householdId, ct);
        return Results.Ok(ToDto(work));
    }

    private static async Task<IResult> DeleteWork(
        Guid householdId, Guid workId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, CancellationToken ct)
    {
        var (work, students, error) = await FindAsync(householdId, workId, principal, db, access, ct);
        if (error is not null)
        {
            return error;
        }

        if (!students!.CanChange(work!))
        {
            return Forbidden("Só mudas os trabalhos que juntaste.");
        }

        db.SchoolWorks.Remove(work!);
        await db.SaveChangesAsync(ct);
        await notifier.SchoolChanged(householdId, ct);
        return Results.NoContent();
    }

    private static async Task<IResult> MarkDone(
        Guid householdId, Guid workId, bool done, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        var (work, _, error) = await FindAsync(householdId, workId, principal, db, access, ct);
        if (error is not null)
        {
            return error;
        }

        if (done != (work!.DoneAt is not null))
        {
            work.DoneAt = done ? clock.GetUtcNow() : null;
            work.UpdatedAt = clock.GetUtcNow();
            await db.SaveChangesAsync(ct);
            await notifier.SchoolChanged(householdId, ct);
        }

        return Results.NoContent();
    }

    private static async Task<(SchoolWork?, Students?, IResult?)> FindAsync(
        Guid householdId, Guid workId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access, CancellationToken ct)
    {
        var (students, error) = await RequireAsync(householdId, principal, db, access, ct);
        if (error is not null)
        {
            return (null, null, error);
        }

        var work = await db.SchoolWorks.SingleOrDefaultAsync(w => w.Id == workId && w.HouseholdId == householdId, ct);
        return work is null || !students!.CanSee(work.UserId) ? (null, null, Results.NotFound()) : (work, students, null);
    }

    private static IResult? Editable(Students students, Guid userId) =>
        !students.CanSee(userId) ? Results.NotFound()
        : !students.CanEdit(userId) ? Forbidden("O horário e os contactos da escola são os adultos que mudam.")
        : null;

    private static IResult? Apply(SchoolWork work, SchoolWorkRequest request)
    {
        if (Clean(request.Title) is not { } title)
        {
            return Invalid("title", "Diz o que é para fazer.");
        }

        if (!SupportedDates.IsSupported(request.DueDate))
        {
            return Invalid("dueDate", "Escolhe uma data válida.");
        }

        work.Kind = request.Kind;
        work.Title = title;
        work.Subject = Clean(request.Subject);
        work.DueDate = request.DueDate;
        work.Notes = Clean(request.Notes);
        work.Result = request.Kind is SchoolWorkKind.Test ? Clean(request.Result) : null;
        return null;
    }

    private static Task<List<SchoolLesson>> LessonsAsync(KubicoDbContext db, Guid householdId, IReadOnlyList<Guid> people, CancellationToken ct) =>
        db.SchoolLessons.AsNoTracking()
            .Where(l => l.HouseholdId == householdId && people.Contains(l.UserId))
            .OrderBy(l => l.Day).ThenBy(l => l.StartTime)
            .ToListAsync(ct);

    private static List<SchoolWorkDto> Sorted(IEnumerable<SchoolWork> work) =>
        [.. work.OrderBy(w => w.DueDate).ThenBy(w => w.CreatedAt).ThenBy(w => w.Id).Select(ToDto)];

    private static string? Clean(string? text) => string.IsNullOrWhiteSpace(text) ? null : text.Trim();

    private static TimeOnly? ParseTime(string? text) =>
        TimeOnly.TryParseExact(text, ["HH:mm", "H:mm"], CultureInfo.InvariantCulture, DateTimeStyles.None, out var time) ? time : null;

    private static string Format(TimeOnly time) => time.ToString("HH:mm", CultureInfo.InvariantCulture);

    private static SchoolCardDto ToDto(SchoolCard c) =>
        new(c.School, c.ClassName, c.Teacher, c.TeacherContact, c.SchoolPhone, c.Notes, c.PausedUntil);

    private static LessonDto ToDto(SchoolLesson l) => new(l.Day, Format(l.StartTime), Format(l.EndTime), l.Subject, l.Room);

    private static SchoolWorkDto ToDto(SchoolWork w) =>
        new(w.Id, w.UserId, w.Kind, w.Subject, w.Title, w.DueDate, w.Notes, w.Result, w.DoneAt, w.CreatedByUserId, w.UpdatedAt);

    private static IResult Forbidden(string message) => Results.Problem(title: message, statusCode: StatusCodes.Status403Forbidden);

    private static IResult Invalid(string field, string message) =>
        Results.ValidationProblem(new Dictionary<string, string[]> { [field] = [message] });
}
