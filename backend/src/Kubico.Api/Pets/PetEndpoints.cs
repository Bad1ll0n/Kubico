using System.ComponentModel.DataAnnotations;
using System.Security.Claims;
using Kubico.Api.Activity;
using Kubico.Api.Common;
using Kubico.Api.Realtime;
using Kubico.Domain.Households;
using Kubico.Domain.Pets;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Pets;

public record PetRequest(
    Guid? Id,
    [property: Required, StringLength(Pet.MaxName)] string Name,
    PetSpecies Species,
    [property: StringLength(80)] string? Breed = null,
    DateOnly? BirthDate = null,
    [property: StringLength(40)] string? Chip = null,
    [property: StringLength(100)] string? VetName = null,
    [property: StringLength(40)] string? VetPhone = null,
    [property: StringLength(200)] string? Food = null,
    [property: StringLength(1000)] string? Notes = null,
    [property: Range(0, Pet.MaxMealsPerDay)] int MealsPerDay = 0);

public record PetCareRequest(
    Guid? Id,
    PetCareKind Kind,
    [property: Required, StringLength(PetCare.MaxTitle)] string Title,
    DateOnly NextDate,
    [property: Range(1, 365)] int? Every = null,
    PetCareUnit Unit = PetCareUnit.Month);

/// <summary>
/// Um cuidado feito. <c>Due</c> é a data que se via ao marcar: se entretanto outra pessoa o marcou, não se marca outra vez.
/// </summary>
public record CareDoneRequest(
    Guid? Id,
    DateOnly Due,
    DateOnly? Date = null,
    [property: Range(1, 2_000_000)] int? WeightGrams = null,
    [property: StringLength(PetRecord.MaxNotes)] string? Notes = null);

/// <summary>Um registo à parte (o peso, uma ida ao veterinário que não estava marcada).</summary>
public record PetRecordRequest(
    Guid? Id,
    PetCareKind Kind,
    [property: Required, StringLength(PetCare.MaxTitle)] string Title,
    DateOnly Date,
    [property: Range(1, 2_000_000)] int? WeightGrams = null,
    [property: StringLength(PetRecord.MaxNotes)] string? Notes = null);

public record PetCareDto(Guid Id, Guid PetId, PetCareKind Kind, string Title, DateOnly NextDate, int? Every, PetCareUnit Unit);

public record PetRecordDto(
    Guid Id, Guid PetId, PetCareKind Kind, string Title, DateOnly Date, int? WeightGrams, string? Notes, Guid CreatedByUserId);

public record PetMealDto(int Number, Guid UserId, DateTimeOffset At);

/// <summary>Um animal, com o que falta fazer (por data), o que já se fez (do mais recente) e as refeições de hoje.</summary>
public record PetDto(
    Guid Id, string Name, PetSpecies Species, string? Breed, DateOnly? BirthDate, string? Chip, string? VetName, string? VetPhone,
    string? Food, string? Notes, int MealsPerDay,
    IReadOnlyList<PetCareDto> Care, IReadOnlyList<PetRecordDto> Records, IReadOnlyList<PetMealDto> Meals);

/// <summary>
/// Os animais de estimação, com as permissões da área Casa: quem a vê, vê-os; quem a usa (também as crianças) marca que já
/// comeram; quem a gere muda os dados, os cuidados e o que se fez. As refeições e os pesos não vão para o histórico.
/// </summary>
public static class PetEndpoints
{
    /// <summary>No Hoje, os cuidados até daqui a estes dias (e os que ficaram por fazer).</summary>
    private const int TodayAhead = 7;

    /// <summary>Os registos que se mostram de cada animal.</summary>
    private const int MaxRecords = 100;

    public static RouteGroupBuilder MapPetEndpoints(this RouteGroupBuilder api)
    {
        var group = api.MapGroup("/households/{householdId:guid}/pets")
            .WithTags("Pets")
            .RequireAuthorization();

        group.MapGet("/", GetPets);
        group.MapPost("/", CreatePet);
        group.MapPut("/{petId:guid}", UpdatePet);
        group.MapDelete("/{petId:guid}", DeletePet);
        group.MapPut("/{petId:guid}/meals/{number:int}", Feed);
        group.MapDelete("/{petId:guid}/meals/{number:int}", UndoFeed);
        group.MapPost("/{petId:guid}/care", CreateCare);
        group.MapPut("/care/{careId:guid}", UpdateCare);
        group.MapDelete("/care/{careId:guid}", DeleteCare);
        group.MapPost("/care/{careId:guid}/done", CompleteCare);
        group.MapPost("/{petId:guid}/records", CreateRecord);
        group.MapDelete("/records/{recordId:guid}", DeleteRecord);
        return api;
    }

    private static async Task<IResult?> DeniedAsync(
        ClaimsPrincipal principal, Guid householdId, ModuleAccess needed, HouseholdAccess access, CancellationToken ct) =>
        (await access.RequireAsync(principal.GetUserId(), householdId, HouseholdModule.Home, needed, ct)).Item3;

    private static async Task<DateOnly> TodayAsync(KubicoDbContext db, Guid householdId, TimeProvider clock, CancellationToken ct) =>
        (await db.Households.AsNoTracking().SingleAsync(h => h.Id == householdId, ct)).Today(clock.GetUtcNow());

    private static async Task<IResult> GetPets(
        Guid householdId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access, TimeProvider clock, CancellationToken ct)
    {
        if (await DeniedAsync(principal, householdId, ModuleAccess.View, access, ct) is { } denied)
        {
            return denied;
        }

        var today = await TodayAsync(db, householdId, clock, ct);
        var records = (await db.PetRecords.AsNoTracking().Where(r => r.HouseholdId == householdId).ToListAsync(ct)).ToLookup(r => r.PetId);
        return Results.Ok(await PetsAsync(db, householdId, today, DateOnly.MaxValue, id => records[id], ct));
    }

    /// <summary>
    /// Os animais no Hoje: os que comem a horas (com as refeições de hoje) e os que têm um cuidado por fazer até daqui a uma
    /// semana. Quem não tem nada fica de fora.
    /// </summary>
    public static async Task<List<PetDto>> TodayForAsync(KubicoDbContext db, Guid householdId, DateOnly today, CancellationToken ct) =>
        [.. (await PetsAsync(db, householdId, today, today.AddDays(TodayAhead), _ => [], ct)).Where(p => p.MealsPerDay > 0 || p.Care.Count > 0)];

    private static async Task<List<PetDto>> PetsAsync(
        KubicoDbContext db, Guid householdId, DateOnly today, DateOnly careUntil, Func<Guid, IEnumerable<PetRecord>> recordsOf, CancellationToken ct)
    {
        var pets = await db.Pets.AsNoTracking().Where(p => p.HouseholdId == householdId).ToListAsync(ct);
        if (pets.Count == 0)
        {
            return [];
        }

        var care = (await db.PetCares.AsNoTracking()
            .Where(c => c.HouseholdId == householdId && !c.IsFinished && c.NextDate <= careUntil).ToListAsync(ct)).ToLookup(c => c.PetId);
        var meals = (await db.PetMeals.AsNoTracking()
            .Where(m => m.HouseholdId == householdId && m.Date == today).ToListAsync(ct)).ToLookup(m => m.PetId);
        return [.. pets.OrderBy(p => p.CreatedAt).ThenBy(p => p.Id).Select(p => ToDto(
            p,
            care[p.Id].OrderBy(c => c.NextDate).ThenBy(c => c.Title).Select(ToDto),
            recordsOf(p.Id).OrderByDescending(r => r.Date).ThenByDescending(r => r.CreatedAt).Take(MaxRecords).Select(ToDto),
            meals[p.Id].Where(m => m.Number <= p.MealsPerDay).OrderBy(m => m.Number).Select(m => new PetMealDto(m.Number, m.UserId, m.At))))];
    }

    private static async Task<IResult> CreatePet(
        Guid householdId, PetRequest request, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        ActivityLog activity, HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        if (await DeniedAsync(principal, householdId, ModuleAccess.Manage, access, ct) is { } denied)
        {
            return denied;
        }

        if (await CreateOnce.FindAsync(db.Pets, request.Id, householdId, p => ToDto(p, [], [], []), ct) is { } repeated)
        {
            return repeated;
        }

        if (await db.Pets.CountAsync(p => p.HouseholdId == householdId, ct) >= Pet.MaxPerHousehold)
        {
            return Results.Problem(title: "Já há 30 animais nesta casa.", statusCode: StatusCodes.Status409Conflict);
        }

        var now = clock.GetUtcNow();
        var pet = new Pet
        {
            Id = request.Id ?? Guid.NewGuid(), HouseholdId = householdId, CreatedByUserId = principal.GetUserId(), CreatedAt = now,
        };
        if (Apply(pet, request, await TodayAsync(db, householdId, clock, ct), now) is { } invalid)
        {
            return invalid;
        }

        db.Pets.Add(pet);
        activity.Capture(householdId, principal.GetUserId(), HouseholdModule.Home, $"juntou o animal «{pet.Name}»", undoable: false);
        if (await CreateOnce.SaveAsync(db, db.Pets, request.Id, householdId, p => ToDto(p, [], [], []), ct) is { } raced)
        {
            return raced;
        }

        await notifier.PetsChanged(householdId, ct);
        return Results.Created($"/api/households/{householdId}/pets/{pet.Id}", ToDto(pet, [], [], []));
    }

    private static async Task<IResult> UpdatePet(
        Guid householdId, Guid petId, PetRequest request, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        ActivityLog activity, HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        if (await DeniedAsync(principal, householdId, ModuleAccess.Manage, access, ct) is { } denied)
        {
            return denied;
        }

        if (await FindPetAsync(db, householdId, petId, ct) is not { } pet)
        {
            return Results.NotFound();
        }

        if (Apply(pet, request, await TodayAsync(db, householdId, clock, ct), clock.GetUtcNow()) is { } invalid)
        {
            return invalid;
        }

        activity.Capture(householdId, principal.GetUserId(), HouseholdModule.Home, $"mudou os dados de «{pet.Name}»", undoable: false);
        await db.SaveChangesAsync(ct);
        await notifier.PetsChanged(householdId, ct);
        return Results.NoContent();
    }

    private static async Task<IResult> DeletePet(
        Guid householdId, Guid petId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        ActivityLog activity, HouseholdNotifier notifier, CancellationToken ct)
    {
        if (await DeniedAsync(principal, householdId, ModuleAccess.Manage, access, ct) is { } denied)
        {
            return denied;
        }

        if (await FindPetAsync(db, householdId, petId, ct) is not { } pet)
        {
            return Results.NotFound();
        }

        // Os cuidados, os registos e as refeições vão em cascata.
        db.Pets.Remove(pet);
        activity.Capture(householdId, principal.GetUserId(), HouseholdModule.Home, $"tirou o animal «{pet.Name}»", undoable: false);
        await db.SaveChangesAsync(ct);
        await notifier.PetsChanged(householdId, ct);
        return Results.NoContent();
    }

    /// <summary>Já comeu. Se outra pessoa marcou primeiro, fica o dela (e a resposta diz quem foi).</summary>
    private static async Task<IResult> Feed(
        Guid householdId, Guid petId, int number, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        if (await DeniedAsync(principal, householdId, ModuleAccess.Participate, access, ct) is { } denied)
        {
            return denied;
        }

        if (await FindPetAsync(db, householdId, petId, ct) is not { } pet || number < 1 || number > pet.MealsPerDay)
        {
            return Results.NotFound();
        }

        var today = await TodayAsync(db, householdId, clock, ct);
        var first = db.PetMeals.AsNoTracking().Where(m => m.PetId == petId && m.Date == today && m.Number == number);
        if (await first.SingleOrDefaultAsync(ct) is { } given)
        {
            return Results.Ok(new PetMealDto(given.Number, given.UserId, given.At));
        }

        var meal = new PetMeal
        {
            PetId = petId, Date = today, Number = number, HouseholdId = householdId, UserId = principal.GetUserId(), At = clock.GetUtcNow(),
        };
        db.PetMeals.Add(meal);
        try
        {
            await db.SaveChangesAsync(ct);
        }
        catch (DbUpdateException e) when (ApiExceptionHandler.IsUniqueViolation(e))
        {
            db.ChangeTracker.Clear();
            var other = await first.SingleAsync(ct);
            return Results.Ok(new PetMealDto(other.Number, other.UserId, other.At));
        }

        await notifier.PetsChanged(householdId, ct);
        return Results.Ok(new PetMealDto(meal.Number, meal.UserId, meal.At));
    }

    private static async Task<IResult> UndoFeed(
        Guid householdId, Guid petId, int number, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        if (await DeniedAsync(principal, householdId, ModuleAccess.Participate, access, ct) is { } denied)
        {
            return denied;
        }

        var today = await TodayAsync(db, householdId, clock, ct);
        if (await db.PetMeals.Where(m => m.HouseholdId == householdId && m.PetId == petId && m.Date == today && m.Number == number)
                .ExecuteDeleteAsync(ct) > 0)
        {
            await notifier.PetsChanged(householdId, ct);
        }

        return Results.NoContent();
    }

    private static async Task<IResult> CreateCare(
        Guid householdId, Guid petId, PetCareRequest request, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        if (await DeniedAsync(principal, householdId, ModuleAccess.Manage, access, ct) is { } denied)
        {
            return denied;
        }

        if (await FindPetAsync(db, householdId, petId, ct) is null)
        {
            return Results.NotFound();
        }

        if (await CreateOnce.FindAsync(db.PetCares, request.Id, householdId, c => ToDto(c), ct) is { } repeated)
        {
            return repeated;
        }

        if (await db.PetCares.CountAsync(c => c.PetId == petId && !c.IsFinished, ct) >= PetCare.MaxPerPet)
        {
            return Results.Problem(title: "Já há 50 cuidados marcados para este animal.", statusCode: StatusCodes.Status409Conflict);
        }

        var care = new PetCare { Id = request.Id ?? Guid.NewGuid(), PetId = petId, HouseholdId = householdId };
        if (Apply(care, request, clock.GetUtcNow()) is { } invalid)
        {
            return invalid;
        }

        db.PetCares.Add(care);
        if (await CreateOnce.SaveAsync(db, db.PetCares, request.Id, householdId, c => ToDto(c), ct) is { } raced)
        {
            return raced;
        }

        await notifier.PetsChanged(householdId, ct);
        return Results.Created($"/api/households/{householdId}/pets/care/{care.Id}", ToDto(care));
    }

    private static async Task<IResult> UpdateCare(
        Guid householdId, Guid careId, PetCareRequest request, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        if (await DeniedAsync(principal, householdId, ModuleAccess.Manage, access, ct) is { } denied)
        {
            return denied;
        }

        if (await FindCareAsync(db, householdId, careId, ct) is not { IsFinished: false } care)
        {
            return Results.NotFound();
        }

        // Com outra data, o último registo já não a repõe.
        care.LastRecordId = care.NextDate == request.NextDate ? care.LastRecordId : null;
        if (Apply(care, request, clock.GetUtcNow()) is { } invalid)
        {
            return invalid;
        }

        await db.SaveChangesAsync(ct);
        await notifier.PetsChanged(householdId, ct);
        return Results.NoContent();
    }

    private static async Task<IResult> DeleteCare(
        Guid householdId, Guid careId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, CancellationToken ct)
    {
        if (await DeniedAsync(principal, householdId, ModuleAccess.Manage, access, ct) is { } denied)
        {
            return denied;
        }

        if (await FindCareAsync(db, householdId, careId, ct) is not { } care)
        {
            return Results.NotFound();
        }

        // O que já se fez fica no registo do animal.
        db.PetCares.Remove(care);
        await db.SaveChangesAsync(ct);
        await notifier.PetsChanged(householdId, ct);
        return Results.NoContent();
    }

    private static async Task<IResult> CompleteCare(
        Guid householdId, Guid careId, CareDoneRequest request, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        ActivityLog activity, HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        if (await DeniedAsync(principal, householdId, ModuleAccess.Manage, access, ct) is { } denied)
        {
            return denied;
        }

        if (await CreateOnce.FindAsync(db.PetRecords, request.Id, householdId, r => ToDto(r), ct) is { } repeated)
        {
            return repeated;
        }

        if (await FindCareAsync(db, householdId, careId, ct) is not { } care)
        {
            return Results.NotFound();
        }

        if (care.IsFinished || care.NextDate != request.Due)
        {
            return Results.Problem(title: "Alguém já marcou isto como feito.", statusCode: StatusCodes.Status409Conflict);
        }

        var today = await TodayAsync(db, householdId, clock, ct);
        var date = request.Date ?? today;
        if (InvalidPast(date, today) is { } invalid)
        {
            return invalid;
        }

        var pet = (await FindPetAsync(db, householdId, care.PetId, ct))!;
        var now = clock.GetUtcNow();
        var record = new PetRecord
        {
            Id = request.Id ?? Guid.NewGuid(), PetId = care.PetId, HouseholdId = householdId, CareId = care.Id, PreviousDate = care.NextDate,
            Kind = care.Kind, Title = care.Title, Date = date, WeightGrams = request.WeightGrams, Notes = Clean(request.Notes),
            CreatedByUserId = principal.GetUserId(), CreatedAt = now,
        };
        db.PetRecords.Add(record);
        care.Complete(date);
        care.LastRecordId = record.Id;
        care.UpdatedAt = now;
        activity.Capture(householdId, principal.GetUserId(), HouseholdModule.Home, $"marcou «{care.Title}» como feito ({pet.Name})", undoable: false);
        if (await CreateOnce.SaveAsync(db, db.PetRecords, request.Id, householdId, r => ToDto(r), ct) is { } raced)
        {
            return raced;
        }

        await notifier.PetsChanged(householdId, ct);
        return Results.Created($"/api/households/{householdId}/pets/records/{record.Id}", ToDto(record));
    }

    private static async Task<IResult> CreateRecord(
        Guid householdId, Guid petId, PetRecordRequest request, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        if (await DeniedAsync(principal, householdId, ModuleAccess.Manage, access, ct) is { } denied)
        {
            return denied;
        }

        if (await FindPetAsync(db, householdId, petId, ct) is null)
        {
            return Results.NotFound();
        }

        if (await CreateOnce.FindAsync(db.PetRecords, request.Id, householdId, r => ToDto(r), ct) is { } repeated)
        {
            return repeated;
        }

        if (Clean(request.Title) is not { } title)
        {
            return Invalid("title", "Diz o que se fez.");
        }

        if (InvalidPast(request.Date, await TodayAsync(db, householdId, clock, ct)) is { } invalid)
        {
            return invalid;
        }

        var record = new PetRecord
        {
            Id = request.Id ?? Guid.NewGuid(), PetId = petId, HouseholdId = householdId, Kind = request.Kind, Title = title, Date = request.Date,
            WeightGrams = request.WeightGrams, Notes = Clean(request.Notes), CreatedByUserId = principal.GetUserId(), CreatedAt = clock.GetUtcNow(),
        };
        db.PetRecords.Add(record);
        if (await CreateOnce.SaveAsync(db, db.PetRecords, request.Id, householdId, r => ToDto(r), ct) is { } raced)
        {
            return raced;
        }

        await notifier.PetsChanged(householdId, ct);
        return Results.Created($"/api/households/{householdId}/pets/records/{record.Id}", ToDto(record));
    }

    /// <summary>Apaga um registo; se foi o último de um cuidado (marcado por engano), o cuidado volta à data que tinha.</summary>
    private static async Task<IResult> DeleteRecord(
        Guid householdId, Guid recordId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        if (await DeniedAsync(principal, householdId, ModuleAccess.Manage, access, ct) is { } denied)
        {
            return denied;
        }

        if (await db.PetRecords.SingleOrDefaultAsync(r => r.Id == recordId && r.HouseholdId == householdId, ct) is not { } record)
        {
            return Results.NotFound();
        }

        if (record is { CareId: { } careId, PreviousDate: { } previous }
            && await FindCareAsync(db, householdId, careId, ct) is { } care && care.LastRecordId == record.Id)
        {
            care.NextDate = previous;
            care.IsFinished = false;
            care.LastRecordId = null;
            care.UpdatedAt = clock.GetUtcNow();
        }

        db.PetRecords.Remove(record);
        await db.SaveChangesAsync(ct);
        await notifier.PetsChanged(householdId, ct);
        return Results.NoContent();
    }

    private static Task<Pet?> FindPetAsync(KubicoDbContext db, Guid householdId, Guid petId, CancellationToken ct) =>
        db.Pets.SingleOrDefaultAsync(p => p.Id == petId && p.HouseholdId == householdId, ct);

    private static Task<PetCare?> FindCareAsync(KubicoDbContext db, Guid householdId, Guid careId, CancellationToken ct) =>
        db.PetCares.SingleOrDefaultAsync(c => c.Id == careId && c.HouseholdId == householdId, ct);

    private static IResult? Apply(Pet pet, PetRequest request, DateOnly today, DateTimeOffset now)
    {
        if (Clean(request.Name) is not { } name)
        {
            return Invalid("name", "Escreve o nome do animal.");
        }

        if (request.BirthDate is { } birth && InvalidPast(birth, today) is { } invalid)
        {
            return invalid;
        }

        pet.Name = name;
        pet.Species = request.Species;
        pet.Breed = Clean(request.Breed);
        pet.BirthDate = request.BirthDate;
        pet.Chip = Clean(request.Chip);
        pet.VetName = Clean(request.VetName);
        pet.VetPhone = Clean(request.VetPhone);
        pet.Food = Clean(request.Food);
        pet.Notes = Clean(request.Notes);
        pet.MealsPerDay = request.MealsPerDay;
        pet.UpdatedAt = now;
        return null;
    }

    private static IResult? Apply(PetCare care, PetCareRequest request, DateTimeOffset now)
    {
        if (Clean(request.Title) is not { } title)
        {
            return Invalid("title", "Diz o que é para fazer.");
        }

        if (!SupportedDates.IsSupported(request.NextDate))
        {
            return Invalid("nextDate", "Escolhe uma data válida.");
        }

        care.Kind = request.Kind;
        care.Title = title;
        care.NextDate = request.NextDate;
        care.Every = request.Every;
        care.Unit = request.Unit;
        care.UpdatedAt = now;
        return null;
    }

    private static IResult? InvalidPast(DateOnly date, DateOnly today) =>
        !SupportedDates.IsSupported(date) ? Invalid("date", "Escolhe uma data válida.")
        : date > today ? Invalid("date", "A data não pode ser no futuro.")
        : null;

    private static string? Clean(string? text) => string.IsNullOrWhiteSpace(text) ? null : text.Trim();

    private static PetDto ToDto(Pet p, IEnumerable<PetCareDto> care, IEnumerable<PetRecordDto> records, IEnumerable<PetMealDto> meals) =>
        new(p.Id, p.Name, p.Species, p.Breed, p.BirthDate, p.Chip, p.VetName, p.VetPhone, p.Food, p.Notes, p.MealsPerDay,
            [.. care], [.. records], [.. meals]);

    private static PetCareDto ToDto(PetCare c) => new(c.Id, c.PetId, c.Kind, c.Title, c.NextDate, c.Every, c.Unit);

    private static PetRecordDto ToDto(PetRecord r) =>
        new(r.Id, r.PetId, r.Kind, r.Title, r.Date, r.WeightGrams, r.Notes, r.CreatedByUserId);

    private static IResult Invalid(string field, string message) =>
        Results.ValidationProblem(new Dictionary<string, string[]> { [field] = [message] });
}
