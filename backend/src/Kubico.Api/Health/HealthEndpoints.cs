using System.ComponentModel.DataAnnotations;
using System.Globalization;
using System.Security.Claims;
using System.Text.Json;
using Kubico.Api.Auth;
using Kubico.Api.Common;
using Kubico.Api.Households;
using Kubico.Api.Realtime;
using Kubico.Domain.Health;
using Kubico.Domain.Households;
using Kubico.Infrastructure.Persistence;
using Microsoft.AspNetCore.DataProtection;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Health;

/// <summary>A ficha de saúde e o cartão de emergência (o que se mostra a um médico ou numa urgência).</summary>
public record HealthCard(
    [property: StringLength(10)] string? BloodType = null,
    [property: StringLength(500)] string? Allergies = null,
    [property: StringLength(500)] string? Conditions = null,
    [property: StringLength(100)] string? Doctor = null,
    [property: StringLength(40)] string? DoctorPhone = null,
    [property: StringLength(100)] string? EmergencyContact = null,
    [property: StringLength(40)] string? EmergencyPhone = null,
    [property: StringLength(40)] string? HealthNumber = null,
    [property: StringLength(1000)] string? Notes = null);

public record HealthCardRequest([property: Required] HealthCard Card, bool SharedWithAdults = false);

public record MedicationRequest(
    Guid? Id,
    [property: Required, StringLength(Medication.MaxName)] string Name,
    [property: StringLength(Medication.MaxDose)] string? Dose,
    IReadOnlyList<string> Times,
    DateOnly? StartDate = null,
    DateOnly? EndDate = null,
    [property: StringLength(Medication.MaxNotes)] string? Notes = null);

public record MedicationDto(
    Guid Id, Guid UserId, string Name, string? Dose, IReadOnlyList<string> Times, DateOnly StartDate, DateOnly? EndDate,
    string? Notes, DateTimeOffset UpdatedAt);

public record DoseDto(Guid MedicationId, Guid UserId, string Name, string? Dose, DateOnly Date, string Time, DateTimeOffset? TakenAt, Guid? TakenByUserId);

/// <summary>O que se vê da saúde de uma pessoa: a ficha (null se ainda não há), os medicamentos e as tomas de hoje.</summary>
public record PersonHealthDto(
    Guid UserId, HealthCard? Card, bool SharedWithAdults, bool CanEdit, IReadOnlyList<MedicationDto> Medications,
    IReadOnlyList<DoseDto> Today);

/// <summary>
/// Saúde e emergência: a ficha de cada pessoa (cifrada), os medicamentos com as horas e o "já tomou?". Não é uma área
/// com permissões: é de cada pessoa. Cada um vê e muda a sua; os adultos (administrador e adultos) veem e mudam a das
/// crianças, e veem a dos outros adultos só se eles a partilharem. Os convidados e as crianças só veem a sua (as
/// crianças não a mudam, mas marcam as tomas). Nada disto vai para o histórico nem para os avisos de quem não vê.
/// </summary>
public static class HealthEndpoints
{
    private const string Purpose = "Kubico.Health.Card";

    public static RouteGroupBuilder MapHealthEndpoints(this RouteGroupBuilder api)
    {
        var group = api.MapGroup("/households/{householdId:guid}/health")
            .WithTags("Health")
            .RequireAuthorization()
            .RequireActiveSession();

        group.MapGet("/", GetHealth);
        group.MapPut("/{userId:guid}/card", SaveCard);
        group.MapPost("/{userId:guid}/medications", CreateMedication);
        group.MapPut("/medications/{medicationId:guid}", UpdateMedication);
        group.MapDelete("/medications/{medicationId:guid}", DeleteMedication);
        group.MapPut("/medications/{medicationId:guid}/doses/{date}/{time}", (Guid householdId, Guid medicationId, string date, string time, ClaimsPrincipal p, KubicoDbContext db, HouseholdAccess a, HouseholdNotifier n, TimeProvider c, CancellationToken ct)
            => MarkDose(householdId, medicationId, date, time, true, p, db, a, n, c, ct));
        group.MapDelete("/medications/{medicationId:guid}/doses/{date}/{time}", (Guid householdId, Guid medicationId, string date, string time, ClaimsPrincipal p, KubicoDbContext db, HouseholdAccess a, HouseholdNotifier n, TimeProvider c, CancellationToken ct)
            => MarkDose(householdId, medicationId, date, time, false, p, db, a, n, c, ct));
        return api;
    }

    /// <summary>Quem está na casa e o que cada um pode fazer à saúde do outro.</summary>
    private sealed record People(Guid Viewer, HouseholdRole ViewerRole, Dictionary<Guid, HouseholdRole> Roles, HashSet<Guid> Shared, HashSet<Guid> InCare)
    {
        public bool CanSee(Guid person) =>
            person == Viewer
            // Quem fica com as crianças vê a saúde delas (sem a mudar) e marca as tomas, enquanto fica.
            || InCare.Contains(person) && Roles.GetValueOrDefault(person) is HouseholdRole.Child
            || Roles.TryGetValue(person, out var role) && ViewerRole.CanManageContent()
                && (role is HouseholdRole.Child || Shared.Contains(person));

        public bool CanEdit(Guid person) =>
            Roles.TryGetValue(person, out var role)
            && (person == Viewer ? role is not HouseholdRole.Child : ViewerRole.CanManageContent() && role is HouseholdRole.Child);
    }

    private static async Task<People> PeopleAsync(KubicoDbContext db, Guid householdId, Guid viewer, HouseholdRole role, DateTimeOffset now, CancellationToken ct)
    {
        var roles = await db.Memberships.AsNoTracking().Where(m => m.HouseholdId == householdId)
            .ToDictionaryAsync(m => m.UserId, m => m.Role, ct);
        var shared = await db.HealthProfiles.AsNoTracking()
            .Where(h => h.HouseholdId == householdId && h.SharedWithAdults)
            .Select(h => h.UserId)
            .ToListAsync(ct);
        return new People(viewer, role, roles, [.. shared], await Care.CareEndpoints.ChildrenInCareOfAsync(db, householdId, viewer, now, ct));
    }

    private static async Task<IResult> GetHealth(
        Guid householdId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        IDataProtectionProvider protection, TimeProvider clock, CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var (role, error) = await access.RequireMemberAsync(userId, householdId, ct);
        if (error is not null)
        {
            return error;
        }

        var people = await PeopleAsync(db, householdId, userId, role!.Value, clock.GetUtcNow(), ct);
        var visible = people.Roles.Keys.Where(people.CanSee).ToList();
        var profiles = await db.HealthProfiles.AsNoTracking()
            .Where(h => h.HouseholdId == householdId && visible.Contains(h.UserId))
            .ToDictionaryAsync(h => h.UserId, ct);
        var medications = await db.Medications.AsNoTracking()
            .Where(m => m.HouseholdId == householdId && visible.Contains(m.UserId))
            .OrderBy(m => m.Name)
            .ToListAsync(ct);
        var household = await db.Households.AsNoTracking().SingleAsync(h => h.Id == householdId, ct);
        var doses = await DosesOnAsync(db, medications, household.Today(clock.GetUtcNow()), ct);
        var protector = protection.CreateProtector(Purpose);

        // A própria pessoa primeiro, depois os outros pela ordem em que entraram.
        return Results.Ok(visible
            .OrderBy(id => id != userId)
            .Select(id => new PersonHealthDto(
                id,
                profiles.TryGetValue(id, out var profile) ? Read(protector, profile.ProtectedData) : null,
                profile?.SharedWithAdults ?? false,
                people.CanEdit(id),
                [.. medications.Where(m => m.UserId == id).Select(ToDto)],
                [.. doses.Where(d => d.UserId == id)]))
            .ToList());
    }

    /// <summary>As tomas do dia dos medicamentos dados, por hora (para o Hoje e para a saúde).</summary>
    public static async Task<List<DoseDto>> DosesOnAsync(KubicoDbContext db, IReadOnlyList<Medication> medications, DateOnly day, CancellationToken ct)
    {
        var active = medications.Where(m => m.IsActiveOn(day)).ToList();
        var ids = active.Select(m => m.Id).ToList();
        var taken = await db.MedicationDoses.AsNoTracking()
            .Where(d => ids.Contains(d.MedicationId) && d.Date == day)
            .ToDictionaryAsync(d => (d.MedicationId, d.Time), ct);
        return active
            .SelectMany(m => m.TimesOfDay.Select(time => taken.TryGetValue((m.Id, time), out var dose)
                ? new DoseDto(m.Id, m.UserId, m.Name, m.Dose, day, Format(time), dose.TakenAt, dose.TakenByUserId)
                : new DoseDto(m.Id, m.UserId, m.Name, m.Dose, day, Format(time), null, null)))
            .OrderBy(d => d.Time)
            .ThenBy(d => d.Name)
            .ToList();
    }

    /// <summary>
    /// As tomas de hoje que são comigo, para o Hoje: as minhas e, para os adultos, as das crianças da casa (não as dos
    /// outros adultos, mesmo que partilhem a ficha) ou, para quem fica com elas, as dessas crianças.
    /// </summary>
    public static async Task<List<DoseDto>> TodayForAsync(
        KubicoDbContext db, Guid householdId, Guid userId, HouseholdRole role, DateOnly today, DateTimeOffset now, CancellationToken ct)
    {
        var children = role.CanManageContent()
            ? await db.Memberships.AsNoTracking()
                .Where(m => m.HouseholdId == householdId && m.Role == HouseholdRole.Child)
                .Select(m => m.UserId)
                .ToListAsync(ct)
            : [.. await Care.CareEndpoints.ChildrenInCareOfAsync(db, householdId, userId, now, ct)];
        var medications = await db.Medications.AsNoTracking()
            .Where(m => m.HouseholdId == householdId && (m.UserId == userId || children.Contains(m.UserId)))
            .ToListAsync(ct);
        return await DosesOnAsync(db, medications, today, ct);
    }

    private static async Task<IResult> SaveCard(
        Guid householdId, Guid userId, HealthCardRequest request, ClaimsPrincipal principal, KubicoDbContext db,
        HouseholdAccess access, HouseholdNotifier notifier, IDataProtectionProvider protection, TimeProvider clock,
        CancellationToken ct)
    {
        var me = principal.GetUserId();
        var (role, error) = await access.RequireMemberAsync(me, householdId, ct);
        if (error is not null)
        {
            return error;
        }

        var people = await PeopleAsync(db, householdId, me, role!.Value, clock.GetUtcNow(), ct);
        if (!people.CanSee(userId))
        {
            return Results.NotFound();
        }

        if (!people.CanEdit(userId))
        {
            return Forbidden();
        }

        var card = Clean(request.Card);
        var profile = await db.HealthProfiles.SingleOrDefaultAsync(h => h.HouseholdId == householdId && h.UserId == userId, ct);
        if (profile is null)
        {
            profile = new HealthProfile { HouseholdId = householdId, UserId = userId };
            db.HealthProfiles.Add(profile);
        }

        profile.ProtectedData = protection.CreateProtector(Purpose).Protect(JsonSerializer.Serialize(card));
        // Partilhar com os outros adultos é escolha de cada adulto (a das crianças, os adultos já a veem).
        profile.SharedWithAdults = people.Roles[userId] is not HouseholdRole.Child && request.SharedWithAdults;
        profile.UpdatedAt = clock.GetUtcNow();
        await db.SaveChangesAsync(ct);
        await notifier.HealthChanged(householdId, ct);
        return Results.Ok(card);
    }

    private static async Task<IResult> CreateMedication(
        Guid householdId, Guid userId, MedicationRequest request, ClaimsPrincipal principal, KubicoDbContext db,
        HouseholdAccess access, HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        var me = principal.GetUserId();
        var (role, error) = await access.RequireMemberAsync(me, householdId, ct);
        if (error is not null)
        {
            return error;
        }

        var people = await PeopleAsync(db, householdId, me, role!.Value, clock.GetUtcNow(), ct);
        if (!people.CanSee(userId))
        {
            return Results.NotFound();
        }

        if (!people.CanEdit(userId))
        {
            return Forbidden();
        }

        if (await CreateOnce.FindAsync(db.Medications, request.Id, householdId, m => ToDto(m), ct) is { } repeated)
        {
            return repeated;
        }

        var household = await db.Households.AsNoTracking().SingleAsync(h => h.Id == householdId, ct);
        var now = clock.GetUtcNow();
        var medication = new Medication
        {
            Id = request.Id ?? Guid.NewGuid(), HouseholdId = householdId, UserId = userId, CreatedAt = now,
        };
        if (Apply(medication, request, household.Today(now)) is { } invalid)
        {
            return invalid;
        }

        medication.UpdatedAt = now;
        db.Medications.Add(medication);
        if (await CreateOnce.SaveAsync(db, db.Medications, request.Id, householdId, m => ToDto(m), ct) is { } raced)
        {
            return raced;
        }

        await notifier.HealthChanged(householdId, ct);
        return Results.Created($"/api/households/{householdId}/health/medications/{medication.Id}", ToDto(medication));
    }

    private static async Task<IResult> UpdateMedication(
        Guid householdId, Guid medicationId, MedicationRequest request, ClaimsPrincipal principal, KubicoDbContext db,
        HouseholdAccess access, HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        var (medication, people, error) = await FindAsync(householdId, medicationId, principal, db, access, clock, ct);
        if (error is not null)
        {
            return error;
        }

        if (!people!.CanEdit(medication!.UserId))
        {
            return Forbidden();
        }

        if (Apply(medication, request, medication.StartDate) is { } invalid)
        {
            return invalid;
        }

        medication.UpdatedAt = clock.GetUtcNow();
        await db.SaveChangesAsync(ct);
        await notifier.HealthChanged(householdId, ct);
        return Results.Ok(ToDto(medication));
    }

    private static async Task<IResult> DeleteMedication(
        Guid householdId, Guid medicationId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        var (medication, people, error) = await FindAsync(householdId, medicationId, principal, db, access, clock, ct);
        if (error is not null)
        {
            return error;
        }

        if (!people!.CanEdit(medication!.UserId))
        {
            return Forbidden();
        }

        db.Medications.Remove(medication);
        await db.SaveChangesAsync(ct);
        await notifier.HealthChanged(householdId, ct);
        return Results.NoContent();
    }

    /// <summary>"Já tomou": marca (ou desmarca) a toma desse dia e hora. A própria pessoa ou quem vê a ficha dela.</summary>
    private static async Task<IResult> MarkDose(
        Guid householdId, Guid medicationId, string dateText, string timeText, bool taken, ClaimsPrincipal principal,
        KubicoDbContext db, HouseholdAccess access, HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        var (medication, _, error) = await FindAsync(householdId, medicationId, principal, db, access, clock, ct);
        if (error is not null)
        {
            return error;
        }

        if (!DateOnly.TryParseExact(dateText, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var date)
            || ParseTime(timeText) is not { } time
            || !medication!.IsActiveOn(date)
            || !medication.TimesOfDay.Contains(time))
        {
            return Results.Problem(title: "Esta toma não existe.", statusCode: StatusCodes.Status404NotFound);
        }

        var household = await db.Households.AsNoTracking().SingleAsync(h => h.Id == householdId, ct);
        var now = clock.GetUtcNow();
        if (date > household.Today(now))
        {
            return Invalid("date", "Ainda não chegou o dia desta toma.");
        }

        var existing = await db.MedicationDoses.SingleOrDefaultAsync(d => d.MedicationId == medicationId && d.Date == date && d.Time == time, ct);
        if (taken && existing is null)
        {
            db.MedicationDoses.Add(new MedicationDose
            {
                MedicationId = medicationId, Date = date, Time = time, TakenAt = now, TakenByUserId = principal.GetUserId(),
            });
            try
            {
                await db.SaveChangesAsync(ct);
            }
            catch (DbUpdateException e) when (ApiExceptionHandler.IsUniqueViolation(e))
            {
                // Outra pessoa marcou ao mesmo tempo: fica a dela.
            }
        }
        else if (!taken && existing is not null)
        {
            db.MedicationDoses.Remove(existing);
            await db.SaveChangesAsync(ct);
        }

        await notifier.HealthChanged(householdId, ct);
        return Results.NoContent();
    }

    private static async Task<(Medication?, People?, IResult?)> FindAsync(
        Guid householdId, Guid medicationId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        TimeProvider clock, CancellationToken ct)
    {
        var me = principal.GetUserId();
        var (role, error) = await access.RequireMemberAsync(me, householdId, ct);
        if (error is not null)
        {
            return (null, null, error);
        }

        var medication = await db.Medications.SingleOrDefaultAsync(m => m.Id == medicationId && m.HouseholdId == householdId, ct);
        var people = await PeopleAsync(db, householdId, me, role!.Value, clock.GetUtcNow(), ct);
        // Quem não vê a ficha não sabe que o medicamento existe.
        return medication is null || !people.CanSee(medication.UserId)
            ? (null, null, Results.NotFound())
            : (medication, people, null);
    }

    private static IResult? Apply(Medication medication, MedicationRequest request, DateOnly defaultStart)
    {
        var name = request.Name?.Trim();
        if (string.IsNullOrEmpty(name))
        {
            return Invalid("name", "Diz o nome do medicamento.");
        }

        var times = new List<TimeOnly>();
        foreach (var text in request.Times ?? [])
        {
            if (ParseTime(text) is not { } time)
            {
                return Invalid("times", "As horas escrevem-se como 08:00.");
            }

            times.Add(time);
        }

        times = [.. times.Distinct().Order()];
        if (times.Count is 0 or > Medication.MaxTimes)
        {
            return Invalid("times", "Escolhe entre 1 e 6 horas por dia.");
        }

        var start = request.StartDate ?? defaultStart;
        if (!SupportedDates.IsSupported(start) || request.EndDate is { } end && (!SupportedDates.IsSupported(end) || end < start))
        {
            return Invalid("endDate", "O fim não pode ser antes do início.");
        }

        medication.Name = name;
        medication.Dose = string.IsNullOrWhiteSpace(request.Dose) ? null : request.Dose.Trim();
        medication.Times = string.Join(',', times.Select(Format));
        medication.StartDate = start;
        medication.EndDate = request.EndDate;
        medication.Notes = string.IsNullOrWhiteSpace(request.Notes) ? null : request.Notes.Trim();
        return null;
    }

    private static HealthCard Clean(HealthCard c)
    {
        static string? T(string? s) => string.IsNullOrWhiteSpace(s) ? null : s.Trim();
        return new HealthCard(T(c.BloodType), T(c.Allergies), T(c.Conditions), T(c.Doctor), T(c.DoctorPhone),
            T(c.EmergencyContact), T(c.EmergencyPhone), T(c.HealthNumber), T(c.Notes));
    }

    /// <summary>A ficha decifrada (para a exportação da própria pessoa); null se não se consegue ler.</summary>
    public static HealthCard? Read(IDataProtectionProvider protection, string data) =>
        Read(protection.CreateProtector(Purpose), data);

    private static HealthCard? Read(IDataProtector protector, string data)
    {
        try
        {
            return JsonSerializer.Deserialize<HealthCard>(protector.Unprotect(data));
        }
        catch (Exception e) when (e is System.Security.Cryptography.CryptographicException or JsonException)
        {
            return null;
        }
    }

    private static TimeOnly? ParseTime(string? text) =>
        TimeOnly.TryParseExact(text, ["HH:mm", "H:mm"], CultureInfo.InvariantCulture, DateTimeStyles.None, out var time)
            ? new TimeOnly(time.Hour, time.Minute)
            : null;

    private static string Format(TimeOnly time) => time.ToString("HH:mm", CultureInfo.InvariantCulture);

    public static MedicationDto ToDto(Medication m) =>
        new(m.Id, m.UserId, m.Name, m.Dose, [.. m.TimesOfDay.Select(Format)], m.StartDate, m.EndDate, m.Notes, m.UpdatedAt);

    private static IResult Forbidden() =>
        Results.Problem(title: "Só a própria pessoa e os adultos que tratam dela mudam a ficha de saúde.", statusCode: StatusCodes.Status403Forbidden);

    private static IResult Invalid(string field, string message) =>
        Results.ValidationProblem(new Dictionary<string, string[]> { [field] = [message] });
}
