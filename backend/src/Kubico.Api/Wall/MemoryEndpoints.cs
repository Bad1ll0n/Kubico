using System.Security.Claims;
using Kubico.Api.Common;
using Kubico.Domain.Households;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Wall;

/// <summary>Uma página do álbum, das mais recentes para trás (pelo dia em que aconteceram).</summary>
public record MemoryPageDto(IReadOnlyList<WallPostDto> Memories, bool HasMore);

/// <summary>
/// As memórias da família: o álbum com as fotografias do mural e as antigas que cada um junta com a data em que
/// aconteceram. São mensagens do mural (<see cref="Kubico.Domain.Wall.WallPost.MemoryDate"/>): juntam-se em
/// <c>POST /wall</c> com <c>happenedOn</c>, e as fotografias, reações e apagar são os mesmos pedidos. Como o mural,
/// são de todos os membros da casa.
/// </summary>
public static class MemoryEndpoints
{
    public const int PageSize = 60;

    /// <summary>Quantas se mostram no Hoje.</summary>
    private const int ShownToday = 10;

    public static RouteGroupBuilder MapMemoryEndpoints(this RouteGroupBuilder api)
    {
        api.MapGet("/households/{householdId:guid}/memories", GetMemories)
            .WithTags("Wall")
            .RequireAuthorization();
        return api;
    }

    private static async Task<IResult> GetMemories(
        Guid householdId, int? skip, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access, CancellationToken ct)
    {
        var (_, error) = await access.RequireMemberAsync(principal.GetUserId(), householdId, ct);
        if (error is not null)
        {
            return error;
        }

        var page = await db.WallPosts.AsNoTracking().Include(p => p.Reactions)
            .Where(p => p.HouseholdId == householdId && p.MemoryDate != null)
            .OrderByDescending(p => p.MemoryDate).ThenByDescending(p => p.CreatedAt).ThenBy(p => p.Id)
            .Skip(Math.Max(0, skip ?? 0)).Take(PageSize + 1)
            .ToListAsync(ct);
        return Results.Ok(new MemoryPageDto([.. page.Take(PageSize).Select(WallEndpoints.ToDto)], page.Count > PageSize));
    }

    /// <summary>As deste dia, há um mês, há seis meses e nos anos anteriores (as mais recentes primeiro).</summary>
    public static async Task<List<WallPostDto>> OnThisDayAsync(KubicoDbContext db, Guid householdId, DateOnly today, CancellationToken ct)
    {
        var days = DaysLike(today);
        var memories = await db.WallPosts.AsNoTracking().Include(p => p.Reactions)
            .Where(p => p.HouseholdId == householdId && p.MemoryDate != null && days.Contains(p.MemoryDate.Value))
            .OrderByDescending(p => p.MemoryDate).ThenBy(p => p.CreatedAt).ThenBy(p => p.Id)
            .Take(ShownToday)
            .ToListAsync(ct);
        return [.. memories.Select(WallEndpoints.ToDto)];
    }

    /// <summary>
    /// Os dias que hoje se lembram. O 29 de fevereiro lembra-se a 28 nos anos que não o têm; um mês sem este dia
    /// (há um mês de 31 de março) não conta.
    /// </summary>
    public static List<DateOnly> DaysLike(DateOnly today)
    {
        var days = new List<DateOnly>();
        foreach (var months in new[] { 1, 6 })
        {
            var before = today.AddMonths(-months);
            if (before.Day == today.Day)
            {
                days.Add(before);
            }
        }

        var leapToo = today is { Month: 2, Day: 28 } && !DateTime.IsLeapYear(today.Year);
        for (var year = today.Year - 1; year >= SupportedDates.FirstYear; year--)
        {
            if (today.Day <= DateTime.DaysInMonth(year, today.Month))
            {
                days.Add(new DateOnly(year, today.Month, today.Day));
            }

            if (leapToo && DateTime.IsLeapYear(year))
            {
                days.Add(new DateOnly(year, 2, 29));
            }
        }

        return days;
    }
}
