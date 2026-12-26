using System.ComponentModel.DataAnnotations;
using System.Security.Claims;
using Kubico.Api.Activity;
using Kubico.Api.Auth;
using Kubico.Api.Common;
using Kubico.Api.Realtime;
using Kubico.Domain.Households;
using Kubico.Domain.Meters;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Meters;

/// <summary>
/// <c>UnitPrice</c>: décimas de milésimo de euro por unidade. <c>NextDue</c>: a próxima data de leitura; null = sem lembrete.
/// </summary>
public record MeterRequest(
    Guid? Id,
    [property: Required, StringLength(Meter.MaxName)] string Name,
    MeterKind Kind,
    [property: Range(1, 3)] int Registers = 1,
    [property: Range(1, 1_000_000)] int? UnitPrice = null,
    [property: StringLength(60)] string? Reference = null,
    [property: StringLength(40)] string? Phone = null,
    [property: StringLength(500)] string? Notes = null,
    DateOnly? NextDue = null,
    [property: Range(1, 12)] int EveryMonths = 1);

public record ReadingRequest(
    Guid? Id, DateOnly Date, [property: Required, MinLength(1), MaxLength(3)] IReadOnlyList<int> Values, bool IsNewMeter = false);

public record ReadingDto(Guid Id, DateOnly Date, IReadOnlyList<int> Values, bool IsNewMeter, Guid? CreatedByUserId);

/// <summary><c>Days</c>: os dias do mês que as leituras cobrem. <c>CostCents</c>: uma estimativa, sem taxas nem potência.</summary>
public record MonthDto(DateOnly Month, decimal Amount, int Days, int? CostCents);

/// <summary>As leituras vêm da mais recente para trás; <c>UnusualPercent</c>: quanto a última está acima do habitual.</summary>
public record MeterDto(
    Guid Id, string Name, MeterKind Kind, int Registers, int? UnitPrice, string? Reference, string? Phone, string? Notes,
    DateOnly? NextDue, int EveryMonths, IReadOnlyList<ReadingDto> Readings, IReadOnlyList<MonthDto> Months, int? UnusualPercent);

/// <summary>Uma leitura por fazer, para o Hoje.</summary>
public record MeterDueDto(Guid Id, string Name, MeterKind Kind, DateOnly Due);

/// <summary>
/// Os contadores da água, da luz e do gás: as leituras, o gasto por mês e quando comunicar a próxima. São da área Despesas:
/// quem a vê, vê-os; quem a usa escreve leituras (e apaga as suas); quem a gere muda os contadores.
/// </summary>
public static class MeterEndpoints
{
    /// <summary>As leituras que se mostram de cada contador (as contas usam todas).</summary>
    private const int ShownReadings = 60;

    public static RouteGroupBuilder MapMeterEndpoints(this RouteGroupBuilder api)
    {
        var group = api.MapGroup("/households/{householdId:guid}/meters")
            .WithTags("Meters")
            .RequireAuthorization();

        group.MapGet("/", GetMeters);
        group.MapPost("/", CreateMeter);
        group.MapPut("/{meterId:guid}", UpdateMeter);
        group.MapDelete("/{meterId:guid}", DeleteMeter);
        group.MapPost("/{meterId:guid}/readings", CreateReading);
        group.MapDelete("/{meterId:guid}/readings/{readingId:guid}", DeleteReading);
        return api;
    }

    private static async Task<(ModuleAccess Level, IResult? Error)> RequireAsync(
        ClaimsPrincipal principal, Guid householdId, ModuleAccess needed, HouseholdAccess access, CancellationToken ct)
    {
        var (_, level, error) = await access.RequireAsync(principal.GetUserId(), householdId, HouseholdModule.Expenses, needed, ct);
        return (level, error);
    }

    private static async Task<DateOnly> TodayAsync(KubicoDbContext db, Guid householdId, TimeProvider clock, CancellationToken ct) =>
        (await db.Households.AsNoTracking().SingleAsync(h => h.Id == householdId, ct)).Today(clock.GetUtcNow());

    private static async Task<IResult> GetMeters(
        Guid householdId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access, TimeProvider clock, CancellationToken ct)
    {
        if ((await RequireAsync(principal, householdId, ModuleAccess.View, access, ct)).Error is { } denied)
        {
            return denied;
        }

        var today = await TodayAsync(db, householdId, clock, ct);
        var readings = (await db.MeterReadings.AsNoTracking().Where(r => r.HouseholdId == householdId).ToListAsync(ct)).ToLookup(r => r.MeterId);
        var meters = await db.Meters.AsNoTracking().Where(m => m.HouseholdId == householdId).ToListAsync(ct);
        return Results.Ok(meters.OrderBy(m => m.CreatedAt).ThenBy(m => m.Id).Select(m => ToDto(m, [.. readings[m.Id]], today)).ToList());
    }

    /// <summary>As leituras que estão na altura de fazer: do próprio dia até uma semana depois.</summary>
    public static async Task<List<MeterDueDto>> TodayForAsync(KubicoDbContext db, Guid householdId, DateOnly today, CancellationToken ct)
    {
        var meters = await db.Meters.AsNoTracking().Where(m => m.HouseholdId == householdId && m.FirstDue <= today).ToListAsync(ct);
        if (meters.Count == 0)
        {
            return [];
        }

        var since = today.AddMonths(-13);
        var readings = (await db.MeterReadings.AsNoTracking()
            .Where(r => r.HouseholdId == householdId && r.Date >= since).ToListAsync(ct)).ToLookup(r => r.MeterId);
        return [.. meters.Select(m => (Meter: m, Due: m.NextDue(readings[m.Id], today)!.Value))
            .Where(m => m.Due <= today && m.Due >= today.AddDays(-Meter.LateDays))
            .OrderBy(m => m.Due).ThenBy(m => m.Meter.CreatedAt)
            .Select(m => new MeterDueDto(m.Meter.Id, m.Meter.Name, m.Meter.Kind, m.Due))];
    }

    private static async Task<IResult> CreateMeter(
        Guid householdId, MeterRequest request, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        ActivityLog activity, HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        if ((await RequireAsync(principal, householdId, ModuleAccess.Manage, access, ct)).Error is { } denied)
        {
            return denied;
        }

        var today = await TodayAsync(db, householdId, clock, ct);
        object Dto(Meter m) => ToDto(m, [], today);
        if (await CreateOnce.FindAsync(db.Meters, request.Id, householdId, Dto, ct) is { } repeated)
        {
            return repeated;
        }

        if (await db.Meters.CountAsync(m => m.HouseholdId == householdId, ct) >= Meter.MaxPerHousehold)
        {
            return Results.Problem(title: "Já há 20 contadores nesta casa.", statusCode: StatusCodes.Status409Conflict);
        }

        var now = clock.GetUtcNow();
        var meter = new Meter
        {
            Id = request.Id ?? Guid.NewGuid(), HouseholdId = householdId, Name = "", CreatedByUserId = principal.GetUserId(),
            CreatedAt = now, ScheduleSetAt = now,
        };
        if (Apply(meter, request, meter.FirstDue, today, now) is { } invalid)
        {
            return invalid;
        }

        db.Meters.Add(meter);
        activity.Capture(householdId, principal.GetUserId(), HouseholdModule.Expenses, $"juntou o contador «{meter.Name}»", undoable: false);
        if (await CreateOnce.SaveAsync(db, db.Meters, request.Id, householdId, Dto, ct) is { } raced)
        {
            return raced;
        }

        await notifier.MetersChanged(householdId, ct);
        return Results.Created($"/api/households/{householdId}/meters/{meter.Id}", Dto(meter));
    }

    private static async Task<IResult> UpdateMeter(
        Guid householdId, Guid meterId, MeterRequest request, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        ActivityLog activity, HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        if ((await RequireAsync(principal, householdId, ModuleAccess.Manage, access, ct)).Error is { } denied)
        {
            return denied;
        }

        if (await FindAsync(db, householdId, meterId, ct) is not { } meter)
        {
            return Results.NotFound();
        }

        var today = await TodayAsync(db, householdId, clock, ct);
        var readings = await db.MeterReadings.AsNoTracking().Where(r => r.MeterId == meterId).ToListAsync(ct);
        if (Apply(meter, request, meter.NextDue(readings, today), today, clock.GetUtcNow()) is { } invalid)
        {
            return invalid;
        }

        activity.Capture(householdId, principal.GetUserId(), HouseholdModule.Expenses, $"mudou o contador «{meter.Name}»", undoable: false);
        await db.SaveChangesAsync(ct);
        await notifier.MetersChanged(householdId, ct);
        return Results.NoContent();
    }

    private static async Task<IResult> DeleteMeter(
        Guid householdId, Guid meterId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        ActivityLog activity, HouseholdNotifier notifier, CancellationToken ct)
    {
        if ((await RequireAsync(principal, householdId, ModuleAccess.Manage, access, ct)).Error is { } denied)
        {
            return denied;
        }

        if (await FindAsync(db, householdId, meterId, ct) is not { } meter)
        {
            return Results.NotFound();
        }

        // As leituras vão em cascata.
        db.Meters.Remove(meter);
        activity.Capture(householdId, principal.GetUserId(), HouseholdModule.Expenses, $"tirou o contador «{meter.Name}»", undoable: false);
        await db.SaveChangesAsync(ct);
        await notifier.MetersChanged(householdId, ct);
        return Results.NoContent();
    }

    private static async Task<IResult> CreateReading(
        Guid householdId, Guid meterId, ReadingRequest request, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        ActivityLog activity, HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        if ((await RequireAsync(principal, householdId, ModuleAccess.Participate, access, ct)).Error is { } denied)
        {
            return denied;
        }

        if (await FindAsync(db, householdId, meterId, ct) is not { } meter)
        {
            return Results.NotFound();
        }

        if (await CreateOnce.FindAsync(db.MeterReadings, request.Id, householdId, ToDto, ct) is { } repeated)
        {
            return repeated;
        }

        if (request.Values.Count != meter.Registers || request.Values.Any(v => v is < 0 or > MeterReading.MaxValue))
        {
            return Invalid("values", "Escreve os números do contador, só a parte inteira.");
        }

        if (!SupportedDates.IsSupported(request.Date) || request.Date > await TodayAsync(db, householdId, clock, ct))
        {
            return Invalid("date", "O dia da leitura não pode ser no futuro.");
        }

        var readings = await db.MeterReadings.AsNoTracking().Where(r => r.MeterId == meterId).ToListAsync(ct);
        if (readings.Any(r => r.Date == request.Date))
        {
            return Results.Problem(title: "Já há uma leitura desse dia.", statusCode: StatusCodes.Status409Conflict);
        }

        if (readings.Count >= Meter.MaxReadings)
        {
            return Results.Problem(title: "Este contador já tem 1000 leituras.", statusCode: StatusCodes.Status409Conflict);
        }

        var reading = new MeterReading
        {
            Id = request.Id ?? Guid.NewGuid(), MeterId = meterId, HouseholdId = householdId, Date = request.Date,
            IsNewMeter = request.IsNewMeter, CreatedByUserId = principal.GetUserId(), CreatedAt = clock.GetUtcNow(),
        };
        reading.Set(request.Values);
        if (readings.Where(r => r.Date < reading.Date).MaxBy(r => r.Date) is { } before && !reading.Follows(before))
        {
            return Conflict("reading-lower", $"É menos do que a leitura de {before.Date:dd/MM/yyyy}. Confirma os números.");
        }

        if (readings.Where(r => r.Date > reading.Date).MinBy(r => r.Date) is { } after && !after.Follows(reading))
        {
            return Conflict("reading-higher", $"É mais do que a leitura de {after.Date:dd/MM/yyyy}. Confirma os números.");
        }

        db.MeterReadings.Add(reading);
        db.Touch(meter);
        activity.Capture(householdId, principal.GetUserId(), HouseholdModule.Expenses, $"escreveu a leitura de «{meter.Name}»", undoable: false);
        try
        {
            if (await CreateOnce.SaveAsync(db, db.MeterReadings, request.Id, householdId, ToDto, ct) is { } raced)
            {
                return raced;
            }
        }
        catch (DbUpdateConcurrencyException)
        {
            // O mesmo pedido chegou duas vezes: a resposta do primeiro serve. Outra leitura ao mesmo tempo dá 409.
            db.ChangeTracker.Clear();
            if (await CreateOnce.FindAsync(db.MeterReadings, request.Id, householdId, ToDto, ct) is { } first)
            {
                return first;
            }

            throw;
        }

        await notifier.MetersChanged(householdId, ct);
        return Results.Created($"/api/households/{householdId}/meters/{meterId}/readings/{reading.Id}", ToDto(reading));
    }

    private static async Task<IResult> DeleteReading(
        Guid householdId, Guid meterId, Guid readingId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        ActivityLog activity, HouseholdNotifier notifier, CancellationToken ct)
    {
        var (level, denied) = await RequireAsync(principal, householdId, ModuleAccess.Participate, access, ct);
        if (denied is not null)
        {
            return denied;
        }

        var reading = await db.MeterReadings.SingleOrDefaultAsync(
            r => r.Id == readingId && r.MeterId == meterId && r.HouseholdId == householdId, ct);
        if (reading is null || await FindAsync(db, householdId, meterId, ct) is not { } meter)
        {
            return Results.NotFound();
        }

        if (level < ModuleAccess.Manage && reading.CreatedByUserId != principal.GetUserId())
        {
            return Results.Problem(title: "Só podes apagar as leituras que escreveste.", statusCode: StatusCodes.Status403Forbidden);
        }

        db.MeterReadings.Remove(reading);
        db.Touch(meter);
        activity.Capture(householdId, principal.GetUserId(), HouseholdModule.Expenses, $"apagou a leitura de «{meter.Name}» de {reading.Date:dd/MM/yyyy}", undoable: false);
        await db.SaveChangesAsync(ct);
        await notifier.MetersChanged(householdId, ct);
        return Results.NoContent();
    }

    /// <summary><paramref name="shown"/>: a próxima data que se via; só uma diferente recomeça as contas dos lembretes.</summary>
    private static IResult? Apply(Meter meter, MeterRequest request, DateOnly? shown, DateOnly today, DateTimeOffset now)
    {
        if (string.IsNullOrWhiteSpace(request.Name))
        {
            return Invalid("name", "Escreve o nome do contador.");
        }

        if (request.Registers > 1 && request.Kind is MeterKind.Water or MeterKind.Gas)
        {
            return Invalid("registers", "Só a luz tem mais do que um número.");
        }

        if (request.NextDue != shown || request.EveryMonths != meter.EveryMonths)
        {
            // Uma data de há muito não diz nada (e percorrê-la mês a mês custava).
            if (request.NextDue is { } due && (due < today.AddMonths(-1) || due > today.AddYears(2)))
            {
                return Invalid("nextDue", "Escolhe uma data de leitura daqui para a frente.");
            }

            meter.FirstDue = request.NextDue;
            meter.EveryMonths = request.EveryMonths;
            meter.ScheduleSetAt = now;
        }

        meter.Name = request.Name.Trim();
        meter.Kind = request.Kind;
        meter.Registers = request.Registers;
        meter.UnitPrice = request.UnitPrice;
        meter.Reference = Clean(request.Reference);
        meter.Phone = Clean(request.Phone);
        meter.Notes = Clean(request.Notes);
        meter.UpdatedAt = now;
        return null;
    }

    private static MeterDto ToDto(Meter m, List<MeterReading> readings, DateOnly today)
    {
        var periods = Consumption.Periods(readings);
        return new(
            m.Id, m.Name, m.Kind, m.Registers, m.UnitPrice, m.Reference, m.Phone, m.Notes, m.NextDue(readings, today), m.EveryMonths,
            [.. readings.OrderByDescending(r => r.Date).Take(ShownReadings).Select(ToDto)],
            [.. Consumption.ByMonth(periods).Select(c => new MonthDto(c.Month, c.Amount, c.Days, CostOf(c.Amount, m.UnitPrice)))],
            Consumption.UnusualPercent(periods));
    }

    private static int? CostOf(decimal amount, int? unitPrice) =>
        unitPrice is { } price ? (int)Math.Min(int.MaxValue, Math.Round(amount * price / 100)) : null;

    private static ReadingDto ToDto(MeterReading r) => new(r.Id, r.Date, r.Values, r.IsNewMeter, r.CreatedByUserId);

    private static Task<Meter?> FindAsync(KubicoDbContext db, Guid householdId, Guid id, CancellationToken ct) =>
        db.Meters.SingleOrDefaultAsync(m => m.Id == id && m.HouseholdId == householdId, ct);

    private static string? Clean(string? text) => string.IsNullOrWhiteSpace(text) ? null : text.Trim();

    private static IResult Conflict(string code, string title) => Results.Problem(
        title: title, statusCode: StatusCodes.Status409Conflict, extensions: new Dictionary<string, object?> { ["code"] = code });

    private static IResult Invalid(string field, string message) =>
        Results.ValidationProblem(new Dictionary<string, string[]> { [field] = [message] });
}
