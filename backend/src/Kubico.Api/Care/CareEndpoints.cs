using System.ComponentModel.DataAnnotations;
using System.Globalization;
using System.Security.Claims;
using System.Security.Cryptography;
using System.Text.Json;
using Kubico.Api.Auth;
using Kubico.Api.Calendar;
using Kubico.Api.Common;
using Kubico.Api.Health;
using Kubico.Api.Households;
using Kubico.Api.Notifications;
using Kubico.Api.Realtime;
using Kubico.Domain.Calendar;
using Kubico.Domain.Care;
using Kubico.Domain.Chores;
using Kubico.Domain.Households;
using Kubico.Domain.Meals;
using Kubico.Domain.Notifications;
using Kubico.Infrastructure.Persistence;
using Microsoft.AspNetCore.DataProtection;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Care;

public record CareContactDto(
    [property: Required, StringLength(80)] string Name,
    [property: Required, StringLength(40)] string Phone);

/// <summary>O que é bom saber de uma criança: a que horas se deita, o que come, o que a acalma.</summary>
public record ChildNoteDto(Guid UserId, [property: StringLength(1000)] string? Text);

public record CareInfoDto(
    [property: StringLength(200)] string? Address = null,
    [property: StringLength(2000)] string? House = null,
    [property: MaxLength(6)] IReadOnlyList<CareContactDto>? Contacts = null,
    [property: MaxLength(20)] IReadOnlyList<ChildNoteDto>? Children = null);

/// <summary>Quem fica: alguém da casa (<c>CaregiverUserId</c>) ou só o nome.</summary>
public record SaveStayRequest(
    Guid? Id,
    Guid? CaregiverUserId,
    [property: StringLength(CareStay.MaxName)] string? CaregiverName,
    DateTimeOffset StartsAt,
    DateTimeOffset EndsAt,
    [property: Required, MaxLength(20)] IReadOnlyList<Guid> ChildIds,
    [property: StringLength(CareStay.MaxNotes)] string? Notes = null);

/// <summary><c>IsOpen</c>: a folha já se abre (para os adultos, sempre).</summary>
public record StayDto(
    Guid Id, Guid? CaregiverUserId, string CaregiverName, DateTimeOffset StartsAt, DateTimeOffset EndsAt,
    IReadOnlyList<Guid> ChildIds, string? Notes, bool IsOpen);

/// <summary><c>Info</c> é null para quem não a pode mudar.</summary>
public record CareDto(CareInfoDto? Info, IReadOnlyList<StayDto> Stays);

public record CareRoutineDto(string Title, ChoreTimeOfDay TimeOfDay, IReadOnlyList<string> Steps, string? Notes, DateOnly? DueDate);

public record CareChildDto(
    Guid UserId, string Name, string? Notes, HealthCard? Health, IReadOnlyList<MedicationDto> Medications,
    string? School, string? SchoolPhone, IReadOnlyList<CareRoutineDto> Routines);

public record CareEventDto(
    string Title, string? Location, string? Notes, DateTimeOffset? StartsAt, DateTimeOffset? EndsAt,
    IReadOnlyList<Guid> UserIds, Guid? DropOffUserId, Guid? PickUpUserId);

public record CareLessonsDto(Guid UserId, string Start, string End);

public record CareMealDto(MealSlot Slot, string Text);

public record CareDayDto(
    DateOnly Date, IReadOnlyList<CareEventDto> Events, IReadOnlyList<CareLessonsDto> School, IReadOnlyList<DoseDto> Doses,
    IReadOnlyList<CareMealDto> Meals);

/// <summary>A folha: tudo o que quem fica precisa, num só pedido.</summary>
public record CareSheetDto(StayDto Stay, CareInfoDto Info, IReadOnlyList<CareChildDto> Children, IReadOnlyList<CareDayDto> Days);

/// <summary>
/// "Fica com as crianças": quem fica, quando, e a folha com o que é preciso saber. Os adultos marcam e veem tudo. Quem
/// fica vê só a sua, desde a véspera até ao fim (404 fora disso, também aos outros convidados e às crianças). A folha
/// leva a saúde das crianças: pede sessão ativa e não vai para o histórico nem para os avisos.
/// </summary>
public static class CareEndpoints
{
    /// <summary>A folha mostra no máximo estes dias, a contar de hoje.</summary>
    private const int MaxSheetDays = 7;

    private const string Purpose = "Kubico.Care";

    public static RouteGroupBuilder MapCareEndpoints(this RouteGroupBuilder api)
    {
        var group = api.MapGroup("/households/{householdId:guid}/care")
            .WithTags("Care")
            .RequireAuthorization()
            .RequireActiveSession();
        group.MapGet("/", GetCare);
        group.MapPut("/info", SaveInfo);
        group.MapPost("/stays", CreateStay);
        group.MapPut("/stays/{stayId:guid}", UpdateStay);
        group.MapDelete("/stays/{stayId:guid}", DeleteStay);
        group.MapGet("/stays/{stayId:guid}/sheet", GetSheet);
        group.MapPost("/stays/{stayId:guid}/invite", InviteCaregiver);
        return api;
    }

    /// <summary>As crianças com que esta pessoa fica agora (desde a véspera até ao fim): vê a saúde delas e marca as tomas.</summary>
    public static async Task<HashSet<Guid>> ChildrenInCareOfAsync(
        KubicoDbContext db, Guid householdId, Guid userId, DateTimeOffset now, CancellationToken ct)
    {
        var opens = now + CareStay.OpensBefore;
        var stays = await db.CareStays.AsNoTracking()
            .Where(s => s.HouseholdId == householdId && s.CaregiverUserId == userId && s.StartsAt <= opens && s.EndsAt > now)
            .Select(s => s.ChildIds)
            .ToListAsync(ct);
        return [.. stays.SelectMany(ids => ids)];
    }

    /// <summary>Quem está mesmo a ficar com esta criança nesta altura (para os lembretes dos medicamentos).</summary>
    public static async Task<List<Guid>> CaregiversAtAsync(
        KubicoDbContext db, Guid householdId, Guid childId, DateTimeOffset at, CancellationToken ct) =>
        [.. (await db.CareStays.AsNoTracking()
                .Where(s => s.HouseholdId == householdId && s.CaregiverUserId != null && s.StartsAt <= at && s.EndsAt > at)
                .ToListAsync(ct))
            .Where(s => s.ChildIds.Contains(childId))
            .Select(s => s.CaregiverUserId!.Value)
            .Distinct()];

    /// <summary>Para o Hoje: as que já se podem abrir, da própria pessoa ou, para os adultos, todas.</summary>
    public static async Task<List<StayDto>> TodayForAsync(
        KubicoDbContext db, Guid householdId, Guid userId, HouseholdRole role, DateTimeOffset now, CancellationToken ct)
    {
        var opens = now + CareStay.OpensBefore;
        return [.. (await db.CareStays.AsNoTracking()
                .Where(s => s.HouseholdId == householdId && s.StartsAt <= opens && s.EndsAt > now)
                .OrderBy(s => s.StartsAt)
                .ToListAsync(ct))
            .Where(s => role.CanManageContent() || s.CaregiverUserId == userId)
            .Select(s => ToDto(s, null, now, role.CanManageContent()))];
    }

    private static async Task<IResult> GetCare(
        Guid householdId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        IDataProtectionProvider protection, TimeProvider clock, CancellationToken ct)
    {
        var me = principal.GetUserId();
        var (role, error) = await access.RequireMemberAsync(me, householdId, ct);
        if (error is not null)
        {
            return error;
        }

        var now = clock.GetUtcNow();
        var manages = role!.Value.CanManageContent();
        var stays = await db.CareStays.AsNoTracking()
            .Where(s => s.HouseholdId == householdId && s.EndsAt > now && (manages || s.CaregiverUserId == me))
            .OrderBy(s => s.StartsAt)
            .ToListAsync(ct);
        var protector = protection.CreateProtector(Purpose);
        return Results.Ok(new CareDto(
            manages ? await InfoAsync(db, householdId, protector, ct) : null,
            [.. stays.Select(s => ToDto(s, manages || s.IsOpen(now) ? protector : null, now, manages))]));
    }

    private static async Task<IResult> SaveInfo(
        Guid householdId, CareInfoDto request, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, IDataProtectionProvider protection, TimeProvider clock, CancellationToken ct)
    {
        var (_, error) = await access.RequireMemberAsync(principal.GetUserId(), householdId, ct, r => r.CanManageContent());
        if (error is not null)
        {
            return error;
        }

        // Uma lista pode vir com elementos vazios (null): dão 400, nunca 500.
        if ((request.Contacts ?? []).Any(c => c is null || string.IsNullOrWhiteSpace(c.Name) || string.IsNullOrWhiteSpace(c.Phone)))
        {
            return Invalid("contacts", "Cada contacto precisa de um nome e de um telefone.");
        }

        var children = await ChildrenAsync(db, householdId, ct);
        var clean = new CareInfoDto(
            Clean(request.Address),
            Clean(request.House),
            [.. (request.Contacts ?? []).Select(c => new CareContactDto(c.Name.Trim(), c.Phone.Trim()))],
            [.. (request.Children ?? []).Where(c => c is not null && children.ContainsKey(c.UserId) && Clean(c.Text) is not null)
                .DistinctBy(c => c.UserId).Select(c => c with { Text = Clean(c.Text) })]);
        var info = await db.CareInfos.SingleOrDefaultAsync(i => i.HouseholdId == householdId, ct);
        if (info is null)
        {
            info = new CareInfo { HouseholdId = householdId };
            db.CareInfos.Add(info);
        }

        info.ProtectedData = protection.CreateProtector(Purpose).Protect(JsonSerializer.Serialize(clean));
        info.UpdatedAt = clock.GetUtcNow();
        await db.SaveChangesAsync(ct);
        await notifier.CareChanged(householdId, ct);
        return Results.Ok(clean);
    }

    private static async Task<IResult> CreateStay(
        Guid householdId, SaveStayRequest request, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, NotificationService notifications, IDataProtectionProvider protection, TimeProvider clock,
        CancellationToken ct)
    {
        var me = principal.GetUserId();
        var (role, error) = await access.RequireMemberAsync(me, householdId, ct, r => r.CanManageContent());
        if (error is not null)
        {
            return error;
        }

        var now = clock.GetUtcNow();
        var protector = protection.CreateProtector(Purpose);
        object Dto(CareStay s) => ToDto(s, protector, now, true);
        if (await CreateOnce.FindAsync(db.CareStays, request.Id, householdId, Dto, ct) is { } repeated)
        {
            return repeated;
        }

        if (await db.CareStays.CountAsync(s => s.HouseholdId == householdId && s.EndsAt > now, ct) >= CareStay.MaxUpcoming)
        {
            return Results.Problem(title: "Já há muitas marcações. Apaga as que não são precisas.", statusCode: StatusCodes.Status409Conflict);
        }

        var stay = new CareStay { Id = request.Id ?? Guid.NewGuid(), HouseholdId = householdId, CreatedByUserId = me, CreatedAt = now };
        if (await ApplyAsync(stay, request, role!.Value, db, protector, now, ct) is { } invalid)
        {
            return invalid;
        }

        db.CareStays.Add(stay);
        if (await CreateOnce.SaveAsync(db, db.CareStays, request.Id, householdId, Dto, ct) is { } raced)
        {
            return raced;
        }

        await TellCaregiverAsync(stay, me, db, notifications, ct);
        await notifier.CareChanged(householdId, ct);
        return Results.Created($"/api/households/{householdId}/care/stays/{stay.Id}", Dto(stay));
    }

    private static async Task<IResult> UpdateStay(
        Guid householdId, Guid stayId, SaveStayRequest request, ClaimsPrincipal principal, KubicoDbContext db,
        HouseholdAccess access, HouseholdNotifier notifier, NotificationService notifications,
        IDataProtectionProvider protection, TimeProvider clock, CancellationToken ct)
    {
        var me = principal.GetUserId();
        var (role, error) = await access.RequireMemberAsync(me, householdId, ct, r => r.CanManageContent());
        if (error is not null)
        {
            return error;
        }

        var stay = await db.CareStays.SingleOrDefaultAsync(s => s.Id == stayId && s.HouseholdId == householdId, ct);
        if (stay is null)
        {
            return Results.NotFound();
        }

        var before = (stay.CaregiverUserId, stay.StartsAt, stay.EndsAt);
        var now = clock.GetUtcNow();
        var protector = protection.CreateProtector(Purpose);
        if (await ApplyAsync(stay, request, role!.Value, db, protector, now, ct) is { } invalid)
        {
            return invalid;
        }

        await db.SaveChangesAsync(ct);
        if (before != (stay.CaregiverUserId, stay.StartsAt, stay.EndsAt))
        {
            await TellCaregiverAsync(stay, me, db, notifications, ct);
        }

        await notifier.CareChanged(householdId, ct);
        return Results.Ok(ToDto(stay, protector, now, true));
    }

    private static async Task<IResult> DeleteStay(
        Guid householdId, Guid stayId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, CancellationToken ct)
    {
        var (_, error) = await access.RequireMemberAsync(principal.GetUserId(), householdId, ct, r => r.CanManageContent());
        if (error is not null)
        {
            return error;
        }

        var stay = await db.CareStays.SingleOrDefaultAsync(s => s.Id == stayId && s.HouseholdId == householdId, ct);
        if (stay is null)
        {
            return Results.NotFound();
        }

        // O convite que se tenha feito para esta vez deixa de servir (em cascata).
        db.CareStays.Remove(stay);
        await db.SaveChangesAsync(ct);
        await notifier.CareChanged(householdId, ct);
        return Results.NoContent();
    }

    /// <summary>
    /// Um convite para quem fica e ainda não está na casa: entra como convidado, já ligado a esta vez, e o acesso à casa
    /// acaba com ela. Como todos os convites, só o faz quem administra. Pedir outra vez troca o anterior.
    /// </summary>
    private static async Task<IResult> InviteCaregiver(
        Guid householdId, Guid stayId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        TimeProvider clock, CancellationToken ct)
    {
        var me = principal.GetUserId();
        var (_, error) = await access.RequireMemberAsync(me, householdId, ct, r => r.CanManageMembers());
        if (error is not null)
        {
            return error;
        }

        var now = clock.GetUtcNow();
        var stay = await db.CareStays.SingleOrDefaultAsync(s => s.Id == stayId && s.HouseholdId == householdId, ct);
        if (stay is null || stay.EndsAt <= now)
        {
            return Results.NotFound();
        }

        if (stay.CaregiverUserId is not null)
        {
            return Results.Problem(title: "Quem fica já está na casa: não precisa de convite.", statusCode: StatusCodes.Status409Conflict);
        }

        db.Invites.RemoveRange(await db.Invites.Where(i => i.StayId == stayId).ToListAsync(ct));
        var invite = new Invite
        {
            HouseholdId = householdId,
            Code = HouseholdEndpoints.GenerateCode(),
            Role = HouseholdRole.Guest,
            CreatedByUserId = me,
            CreatedAt = now,
            ExpiresAt = stay.EndsAt < now.AddDays(30) ? stay.EndsAt : now.AddDays(30),
            MaxUses = 1,
            AccessUntil = stay.EndsAt,
            StayId = stay.Id,
        };
        db.Invites.Add(invite);
        await db.SaveChangesAsync(ct);
        return Results.Ok(HouseholdEndpoints.ToDto(invite));
    }

    private static async Task<IResult> GetSheet(
        Guid householdId, Guid stayId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        IDataProtectionProvider protection, TimeProvider clock, CancellationToken ct)
    {
        var me = principal.GetUserId();
        var (role, error) = await access.RequireMemberAsync(me, householdId, ct);
        if (error is not null)
        {
            return error;
        }

        var now = clock.GetUtcNow();
        var manages = role!.Value.CanManageContent();
        var stay = await db.CareStays.AsNoTracking().SingleOrDefaultAsync(s => s.Id == stayId && s.HouseholdId == householdId, ct);
        if (stay is null || !(manages || (stay.CaregiverUserId == me && stay.IsOpen(now))))
        {
            return Results.NotFound();
        }

        var household = await db.Households.AsNoTracking().SingleAsync(h => h.Id == householdId, ct);
        var zone = household.TimeZone;
        var protector = protection.CreateProtector(Purpose);
        var info = await InfoAsync(db, householdId, protector, ct);
        var names = await ChildrenAsync(db, householdId, ct);
        var children = stay.ChildIds.Where(names.ContainsKey).ToList();

        var today = household.Today(now);
        var first = household.Today(stay.StartsAt) is var start && start > today ? start : today;
        // Acabar à meia-noite não conta o dia seguinte.
        var last = household.Today(stay.EndsAt.AddTicks(-1));
        last = last > first.AddDays(MaxSheetDays - 1) ? first.AddDays(MaxSheetDays - 1) : last;

        var medications = await db.Medications.AsNoTracking()
            .Where(m => m.HouseholdId == householdId && children.Contains(m.UserId)).OrderBy(m => m.Name).ToListAsync(ct);
        var health = await db.HealthProfiles.AsNoTracking()
            .Where(h => h.HouseholdId == householdId && children.Contains(h.UserId)).ToDictionaryAsync(h => h.UserId, ct);
        var schools = await db.SchoolCards.AsNoTracking()
            .Where(c => c.HouseholdId == householdId && children.Contains(c.UserId)).ToDictionaryAsync(c => c.UserId, ct);
        var lessons = await db.SchoolLessons.AsNoTracking()
            .Where(l => l.HouseholdId == householdId && children.Contains(l.UserId)).ToListAsync(ct);
        var chores = (await db.Chores.AsNoTracking()
                .Where(c => c.HouseholdId == householdId && c.ArchivedAt == null && c.CompletedAt == null
                    && c.AssigneeUserId != null && (c.DueDate == null || c.DueDate <= last))
                .ToListAsync(ct))
            .Where(c => children.Contains(c.AssigneeUserId!.Value))
            .OrderBy(c => c.TimeOfDay).ThenBy(c => c.DueDate).ThenBy(c => c.Title)
            .ToLookup(c => c.AssigneeUserId!.Value);

        // Um ecrã que se mostra a outra pessoa: nem o que é só de alguém, nem os "ocupados".
        var (from, to) = (ZonedTime.StartOfDay(first, zone), ZonedTime.StartOfDay(last.AddDays(1), zone));
        var occurrences = (await db.CalendarEvents.AsNoTracking()
                .VisibleTo(null)
                .Where(e => e.HouseholdId == householdId)
                .Where(e => (e.Recurrence != null && (e.RecurrenceEndDate == null || e.RecurrenceEndDate >= first))
                    || (e.StartsAt < to && e.EndsAt > from) || (e.StartDate <= last && e.EndDate >= first))
                .ToListAsync(ct))
            .Where(e => CalendarVisibility.SightOf(e, null) == EventSight.Full
                && (e.ParticipantUserIds.Count == 0 || e.ParticipantUserIds.Any(children.Contains)))
            .SelectMany(e => e.Occurrences(from, to, zone))
            .Where(o => o.Start < stay.EndsAt && o.End > stay.StartsAt)
            .OrderByDescending(o => o.IsAllDay).ThenBy(o => o.Start)
            .ToList();

        var meals = await db.MealPlan.AsNoTracking()
            .Where(m => m.HouseholdId == householdId && m.Date >= first && m.Date <= last).ToListAsync(ct);
        var recipeIds = meals.Select(m => m.RecipeId).OfType<Guid>().ToList();
        var recipes = await db.Recipes.AsNoTracking().Where(r => r.HouseholdId == householdId && recipeIds.Contains(r.Id))
            .ToDictionaryAsync(r => r.Id, r => r.Title, ct);
        var holidays = PortugueseHolidays.Between(first, last).Select(h => h.Date).ToHashSet();

        var days = new List<CareDayDto>();
        for (var day = first; day <= last; day = day.AddDays(1))
        {
            var (dayStart, dayEnd) = (ZonedTime.StartOfDay(day, zone), ZonedTime.StartOfDay(day.AddDays(1), zone));
            var doses = (await HealthEndpoints.DosesOnAsync(db, medications, day, ct)).Where(d =>
                ZonedTime.ToInstant(day.ToDateTime(TimeOnly.ParseExact(d.Time, "HH:mm", CultureInfo.InvariantCulture)), zone) is var at
                && at >= stay.StartsAt && at < stay.EndsAt);
            var school = holidays.Contains(day)
                ? []
                : lessons.Where(l => l.Day == day.DayOfWeek && !(schools.GetValueOrDefault(l.UserId)?.PausedUntil >= day))
                    .GroupBy(l => l.UserId)
                    .Select(g => new CareLessonsDto(g.Key, Time(g.Min(l => l.StartTime)), Time(g.Max(l => l.EndTime))));
            days.Add(new CareDayDto(
                day,
                [.. occurrences.Where(o => o.Start < dayEnd && o.End > dayStart).Select(o => new CareEventDto(
                    o.Event.Title, o.Event.Location, o.Event.Notes, o.IsAllDay ? null : o.Start, o.IsAllDay ? null : o.End,
                    [.. o.Event.ParticipantUserIds.Where(children.Contains)], o.Event.DropOffUserId, o.Event.PickUpUserId))],
                [.. school],
                [.. doses],
                [.. meals.Where(m => m.Date == day).OrderBy(m => m.Slot)
                    .Select(m => new CareMealDto(m.Slot, (m.RecipeId is { } id ? recipes.GetValueOrDefault(id) : null) ?? m.Text ?? ""))
                    .Where(m => m.Text.Length > 0)]));
        }

        return Results.Ok(new CareSheetDto(
            ToDto(stay, protector, now, manages),
            info with { Children = null },
            [.. children.Select(id => new CareChildDto(
                id,
                names[id],
                info.Children?.FirstOrDefault(c => c.UserId == id)?.Text,
                health.TryGetValue(id, out var card) ? HealthEndpoints.Read(protection, card.ProtectedData) : null,
                [.. medications.Where(m => m.UserId == id && (m.EndDate == null || m.EndDate >= first) && m.StartDate <= last).Select(HealthEndpoints.ToDto)],
                schools.GetValueOrDefault(id)?.School,
                schools.GetValueOrDefault(id)?.SchoolPhone,
                [.. chores[id].Take(20).Select(c => new CareRoutineDto(c.Title, c.TimeOfDay, c.Steps, c.Notes, c.DueDate))]))],
            days));
    }

    private static async Task<IResult?> ApplyAsync(
        CareStay stay, SaveStayRequest request, HouseholdRole role, KubicoDbContext db, IDataProtector protector,
        DateTimeOffset now, CancellationToken ct)
    {
        var (startsAt, endsAt) = (request.StartsAt.ToUniversalTime(), request.EndsAt.ToUniversalTime());
        if (endsAt <= startsAt || endsAt <= now || endsAt - startsAt > TimeSpan.FromDays(CareStay.MaxDays)
            || !SupportedDates.IsSupported(DateOnly.FromDateTime(startsAt.UtcDateTime))
            || !SupportedDates.IsSupported(DateOnly.FromDateTime(endsAt.UtcDateTime)))
        {
            return Invalid("endsAt", $"Escolhe um fim depois do início e de agora, até {CareStay.MaxDays} dias.");
        }

        var children = await ChildrenAsync(db, stay.HouseholdId, ct);
        var chosen = request.ChildIds.Distinct().ToList();
        if (chosen.Count == 0 || chosen.Any(id => !children.ContainsKey(id)))
        {
            return Invalid("childIds", "Escolhe com que crianças fica.");
        }

        var name = Clean(request.CaregiverName);
        var previousEnd = stay.EndsAt;
        if (request.CaregiverUserId is { } who)
        {
            var member = await db.Memberships.Include(m => m.User)
                .SingleOrDefaultAsync(m => m.HouseholdId == stay.HouseholdId && m.UserId == who, ct);
            if (member is null || member.Role is HouseholdRole.Child)
            {
                return Invalid("caregiverUserId", "Quem fica tem de ser um adulto da casa ou um convidado.");
            }

            name = member.User.DisplayName;
            // Prolongar o acesso de alguém é de quem administra; encurtar segue a marcação.
            if (member.AccessUntil is { } until && until < endsAt)
            {
                if (!role.CanManageMembers())
                {
                    return Results.Problem(title: "O acesso desta pessoa à casa acaba antes. Quem administra pode prolongá-lo.",
                        statusCode: StatusCodes.Status409Conflict);
                }

                member.AccessUntil = endsAt;
            }
            else if (member.AccessUntil is { } same && same == previousEnd && stay.CaregiverUserId == who)
            {
                member.AccessUntil = endsAt;
            }
        }

        if (name is null)
        {
            return Invalid("caregiverName", "Diz quem fica com as crianças.");
        }

        // Um convite por aceitar acompanha as horas novas.
        foreach (var invite in await db.Invites.Where(i => i.StayId == stay.Id).ToListAsync(ct))
        {
            invite.AccessUntil = endsAt;
            invite.ExpiresAt = invite.ExpiresAt == previousEnd || invite.ExpiresAt > endsAt ? endsAt : invite.ExpiresAt;
        }

        stay.CaregiverUserId = request.CaregiverUserId;
        stay.CaregiverName = name;
        stay.StartsAt = startsAt;
        stay.EndsAt = endsAt;
        stay.ChildIds = chosen;
        stay.ProtectedNotes = Clean(request.Notes) is { } notes ? protector.Protect(notes) : null;
        stay.UpdatedAt = now;
        return null;
    }

    private static async Task TellCaregiverAsync(
        CareStay stay, Guid actor, KubicoDbContext db, NotificationService notifications, CancellationToken ct)
    {
        if (stay.CaregiverUserId is not { } who)
        {
            return;
        }

        var zone = (await db.Households.AsNoTracking().SingleAsync(h => h.Id == stay.HouseholdId, ct)).TimeZone;
        var names = await ChildrenAsync(db, stay.HouseholdId, ct);
        string When(DateTimeOffset at) => TimeZoneInfo.ConvertTime(at, zone).ToString("dd/MM HH:mm", CultureInfo.InvariantCulture);
        await notifications.NotifyAsync(stay.HouseholdId, [who], actor, NotificationKind.CareStay,
            $"Ficas com: {string.Join(", ", stay.ChildIds.Select(id => names.GetValueOrDefault(id)).OfType<string>())}",
            $"{When(stay.StartsAt)} – {When(stay.EndsAt)}", stay.Id, ct);
    }

    private static Task<Dictionary<Guid, string>> ChildrenAsync(KubicoDbContext db, Guid householdId, CancellationToken ct) =>
        db.Memberships.AsNoTracking()
            .Where(m => m.HouseholdId == householdId && m.Role == HouseholdRole.Child)
            .Select(m => new { m.UserId, m.User.DisplayName })
            .ToDictionaryAsync(m => m.UserId, m => m.DisplayName, ct);

    private static async Task<CareInfoDto> InfoAsync(KubicoDbContext db, Guid householdId, IDataProtector protector, CancellationToken ct)
    {
        var data = await db.CareInfos.AsNoTracking().Where(i => i.HouseholdId == householdId).Select(i => i.ProtectedData).SingleOrDefaultAsync(ct);
        var empty = new CareInfoDto(null, null, [], []);
        if (data is null)
        {
            return empty;
        }

        try
        {
            return JsonSerializer.Deserialize<CareInfoDto>(protector.Unprotect(data)) ?? empty;
        }
        catch (Exception e) when (e is CryptographicException or JsonException)
        {
            return empty;
        }
    }

    /// <summary>Alguém sai da casa: deixa de ficar com as crianças ou, se é uma delas, sai das marcações e das notas. Grava-se com o resto.</summary>
    public static async Task ForgetMemberAsync(
        KubicoDbContext db, IDataProtectionProvider protection, Guid householdId, Guid userId, DateTimeOffset now, CancellationToken ct)
    {
        foreach (var stay in await db.CareStays.Where(s => s.HouseholdId == householdId).ToListAsync(ct))
        {
            if (stay.CaregiverUserId == userId)
            {
                (stay.CaregiverUserId, stay.UpdatedAt) = (null, now);
            }

            if (stay.ChildIds.Contains(userId))
            {
                stay.ChildIds = [.. stay.ChildIds.Where(id => id != userId)];
                if (stay.ChildIds.Count == 0)
                {
                    db.CareStays.Remove(stay);
                }
            }
        }

        var protector = protection.CreateProtector(Purpose);
        if (await InfoAsync(db, householdId, protector, ct) is { Children: { } notes } info && notes.Any(n => n.UserId == userId))
        {
            var row = await db.CareInfos.SingleAsync(i => i.HouseholdId == householdId, ct);
            row.ProtectedData = protector.Protect(JsonSerializer.Serialize(info with { Children = [.. notes.Where(n => n.UserId != userId)] }));
            row.UpdatedAt = now;
        }
    }

    /// <summary>As notas de uma marcação, decifradas (para a exportação de quem a fez).</summary>
    public static string? NotesOf(CareStay stay, IDataProtectionProvider protection) => Notes(stay, protection.CreateProtector(Purpose));

    private static string? Notes(CareStay stay, IDataProtector protector)
    {
        try
        {
            return stay.ProtectedNotes is { } text ? protector.Unprotect(text) : null;
        }
        catch (CryptographicException)
        {
            return null;
        }
    }

    private static StayDto ToDto(CareStay s, IDataProtector? protector, DateTimeOffset now, bool manages) => new(
        s.Id, s.CaregiverUserId, s.CaregiverName, s.StartsAt, s.EndsAt, s.ChildIds,
        protector is null ? null : Notes(s, protector), manages || s.IsOpen(now));

    private static string Time(TimeOnly time) => time.ToString("HH:mm", CultureInfo.InvariantCulture);

    private static string? Clean(string? text) => string.IsNullOrWhiteSpace(text) ? null : text.Trim();

    private static IResult Invalid(string field, string message) =>
        Results.ValidationProblem(new Dictionary<string, string[]> { [field] = [message] });
}
