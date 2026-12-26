using System.ComponentModel.DataAnnotations;
using System.Security.Claims;
using Kubico.Api.Activity;
using Kubico.Api.Common;
using Kubico.Api.Households;
using Kubico.Api.Realtime;
using Kubico.Api.Shopping;
using Kubico.Domain.Households;
using Kubico.Domain.Meals;
using Kubico.Domain.Shopping;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Meals;

public record PantryItemRequest(
    Guid? Id,
    [property: Required, StringLength(200)] string Name,
    PantryPlace Place,
    [property: StringLength(50)] string? Quantity = null,
    [property: StringLength(50)] string? Category = null,
    DateOnly? ExpiresOn = null,
    bool IsLow = false);

/// <summary>Várias coisas de uma vez: o que se trouxe das compras.</summary>
public record AddToPantryRequest([property: Required, MinLength(1), MaxLength(PantryEndpoints.MaxBatch)] IReadOnlyList<PantryItemRequest?> Items);

public record PantryToListRequest(Guid ListId, [property: Required, MinLength(1), MaxLength(PantryEndpoints.MaxBatch)] IReadOnlyList<Guid> Ids);

public record PantryItemDto(
    Guid Id, string Name, PantryPlace Place, string? Quantity, string? Category, DateOnly? ExpiresOn, bool IsLow, Guid? AddedByUserId);

/// <summary>Uma receita que gasta o que está a passar do prazo.</summary>
public record RecipeIdeaDto(Guid RecipeId, string Title, IReadOnlyList<string> Uses, IReadOnlyList<string> Missing);

public record PantryDto(IReadOnlyList<PantryItemDto> Items, IReadOnlyList<RecipeIdeaDto> Ideas);

/// <summary>
/// A despensa: o que há em casa, onde está, até quando serve e o que está a acabar. É da área Refeições: quem a vê, vê-a;
/// quem a usa põe, muda e tira. Muda muitas vezes ao dia, por isso não vai para o histórico (a app tem "Desfazer").
/// </summary>
public static class PantryEndpoints
{
    public const int MaxBatch = 100;

    /// <summary>No Hoje, o que acaba o prazo até daqui a estes dias.</summary>
    private const int TodayAhead = 2;

    /// <summary>E o que passou do prazo há pouco: depois disso, já não é novidade.</summary>
    private const int TodayBehind = 3;

    public static RouteGroupBuilder MapPantryEndpoints(this RouteGroupBuilder api)
    {
        var group = api.MapGroup("/households/{householdId:guid}/pantry")
            .WithTags("Meals")
            .RequireAuthorization();

        group.MapGet("/", GetPantry);
        group.MapPost("/", Add);
        group.MapPut("/{itemId:guid}", Update);
        group.MapDelete("/{itemId:guid}", Delete);
        group.MapPost("/to-list", ToList);
        return api;
    }

    private static async Task<IResult?> DeniedAsync(
        ClaimsPrincipal principal, Guid householdId, HouseholdModule module, ModuleAccess needed, HouseholdAccess access, CancellationToken ct) =>
        (await access.RequireAsync(principal.GetUserId(), householdId, module, needed, ct)).Item3;

    private static async Task<IResult> GetPantry(
        Guid householdId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access, TimeProvider clock, CancellationToken ct)
    {
        if (await DeniedAsync(principal, householdId, HouseholdModule.Meals, ModuleAccess.View, access, ct) is { } denied)
        {
            return denied;
        }

        var today = (await db.Households.AsNoTracking().SingleAsync(h => h.Id == householdId, ct)).Today(clock.GetUtcNow());
        var items = await db.PantryItems.AsNoTracking().Where(i => i.HouseholdId == householdId).ToListAsync(ct);
        var recipes = items.Any(i => i.ExpiresOn >= today && i.ExpiresOn <= today.AddDays(PantryMath.UseSoonDays))
            ? await db.Recipes.AsNoTracking().Where(r => r.HouseholdId == householdId).ToListAsync(ct)
            : [];
        return Results.Ok(new PantryDto(
            [.. Sorted(items).Select(ToDto)],
            [.. PantryMath.Ideas(recipes, items, today).Select(i => new RecipeIdeaDto(i.Recipe.Id, i.Recipe.Title, i.Uses, i.Missing))]));
    }

    /// <summary>O que se tem de gastar primeiro, para o Hoje.</summary>
    public static async Task<List<PantryItemDto>> TodayForAsync(KubicoDbContext db, Guid householdId, DateOnly today, CancellationToken ct)
    {
        var (from, until) = (today.AddDays(-TodayBehind), today.AddDays(TodayAhead));
        var items = await db.PantryItems.AsNoTracking()
            .Where(i => i.HouseholdId == householdId && i.ExpiresOn >= from && i.ExpiresOn <= until).ToListAsync(ct);
        return [.. Sorted(items).Select(ToDto)];
    }

    private static IEnumerable<PantryItem> Sorted(IEnumerable<PantryItem> items) =>
        items.OrderBy(i => i.ExpiresOn ?? DateOnly.MaxValue).ThenBy(i => i.Name, StringComparer.CurrentCultureIgnoreCase).ThenBy(i => i.Id);

    /// <summary>
    /// Põe na despensa. O que já lá está igual (nome, sítio e validade) não se repete: fica com a quantidade nova e deixa
    /// de estar a acabar. Repetir o pedido, com os mesmos ids, não muda nada.
    /// </summary>
    private static async Task<IResult> Add(
        Guid householdId, AddToPantryRequest request, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        if (await DeniedAsync(principal, householdId, HouseholdModule.Meals, ModuleAccess.Participate, access, ct) is { } denied)
        {
            return denied;
        }

        foreach (var item in request.Items)
        {
            if (Invalid(item) is { } invalid)
            {
                return invalid;
            }
        }

        // Duas pessoas a arrumar as mesmas compras: a segunda recebe 409 em vez de repetir tudo.
        await MemberEndpoints.LockHouseholdAsync(db, householdId, ct);
        var ids = request.Items.Select(i => i!.Id).OfType<Guid>().ToList();
        if (await db.PantryItems.AnyAsync(i => ids.Contains(i.Id) && i.HouseholdId != householdId, ct))
        {
            return Results.Problem(title: "Este pedido já foi usado noutra casa.", statusCode: StatusCodes.Status409Conflict);
        }

        var known = await db.PantryItems.Where(i => i.HouseholdId == householdId).ToListAsync(ct);
        var now = clock.GetUtcNow();
        foreach (var item in request.Items.OfType<PantryItemRequest>())
        {
            if (known.Exists(k => k.Id == item.Id))
            {
                continue;
            }

            var same = known.Find(k => k.Place == item.Place && k.ExpiresOn == item.ExpiresOn
                && ShoppingInsights.Key(k.Name) == ShoppingInsights.Key(item.Name));
            if (same is null)
            {
                if (known.Count >= PantryItem.MaxPerHousehold)
                {
                    return Results.Problem(title: "A despensa já tem 500 artigos.", statusCode: StatusCodes.Status409Conflict);
                }

                same = new PantryItem
                {
                    Id = item.Id ?? Guid.NewGuid(), HouseholdId = householdId, Name = "", AddedByUserId = principal.GetUserId(), CreatedAt = now,
                };
                db.PantryItems.Add(same);
                known.Add(same);
            }

            Apply(same, item with { Quantity = Clean(item.Quantity) ?? same.Quantity, Category = Clean(item.Category) ?? same.Category }, now);
        }

        await db.SaveChangesAsync(ct);
        await notifier.PantryChanged(householdId, ct);
        return Results.NoContent();
    }

    private static async Task<IResult> Update(
        Guid householdId, Guid itemId, PantryItemRequest request, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        if (await DeniedAsync(principal, householdId, HouseholdModule.Meals, ModuleAccess.Participate, access, ct) is { } denied)
        {
            return denied;
        }

        if (Invalid(request) is { } invalid)
        {
            return invalid;
        }

        if (await db.PantryItems.SingleOrDefaultAsync(i => i.Id == itemId && i.HouseholdId == householdId, ct) is not { } item)
        {
            return Results.NotFound();
        }

        Apply(item, request, clock.GetUtcNow());
        await db.SaveChangesAsync(ct);
        await notifier.PantryChanged(householdId, ct);
        return Results.NoContent();
    }

    /// <summary>Acabou (ou foi para o lixo). Se outra pessoa já o tirou, está bem na mesma.</summary>
    private static async Task<IResult> Delete(
        Guid householdId, Guid itemId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, CancellationToken ct)
    {
        if (await DeniedAsync(principal, householdId, HouseholdModule.Meals, ModuleAccess.Participate, access, ct) is { } denied)
        {
            return denied;
        }

        if (await db.PantryItems.Where(i => i.Id == itemId && i.HouseholdId == householdId).ExecuteDeleteAsync(ct) > 0)
        {
            await notifier.PantryChanged(householdId, ct);
        }

        return Results.NoContent();
    }

    /// <summary>O que está a acabar vai para uma lista de compras (sem o que lá está por comprar).</summary>
    private static async Task<IResult> ToList(
        Guid householdId, PantryToListRequest request, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        ActivityLog activity, HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        if (await DeniedAsync(principal, householdId, HouseholdModule.Meals, ModuleAccess.View, access, ct) is { } denied)
        {
            return denied;
        }

        if (await DeniedAsync(principal, householdId, HouseholdModule.Shopping, ModuleAccess.Participate, access, ct) is { } noShopping)
        {
            return noShopping;
        }

        if (await db.ShoppingLists.AsNoTracking().SingleOrDefaultAsync(l => l.Id == request.ListId && l.HouseholdId == householdId, ct) is not { } list)
        {
            return Results.NotFound();
        }

        await MemberEndpoints.LockHouseholdAsync(db, householdId, ct);
        var pending = (await db.ShoppingItems.AsNoTracking().Where(i => i.ListId == list.Id && !i.IsChecked).Select(i => i.Name).ToListAsync(ct))
            .Select(ShoppingInsights.Key).ToHashSet();
        var now = clock.GetUtcNow();
        var userId = principal.GetUserId();
        // A quantidade é a que há em casa, não a que se quer comprar: não vai.
        var items = Sorted(await db.PantryItems.AsNoTracking().Where(i => i.HouseholdId == householdId && request.Ids.Contains(i.Id)).ToListAsync(ct))
            .Where(i => pending.Add(ShoppingInsights.Key(i.Name)))
            .Select(i => new ShoppingItem
            {
                ListId = list.Id, Name = i.Name, Category = i.Category, AddedByUserId = userId, CreatedAt = now, UpdatedAt = now,
            }).ToList();
        if (items.Count == 0)
        {
            return Results.Ok(new MealsToListDto(0, []));
        }

        db.ShoppingItems.AddRange(items);
        activity.Capture(householdId, userId, HouseholdModule.Shopping,
            $"pôs {items.Count} artigos da despensa na lista «{list.Name}»", undoable: false, access: ModuleAccess.Participate);
        await db.SaveChangesAsync(ct);
        foreach (var item in items)
        {
            await notifier.ShoppingItemUpserted(householdId, ShoppingEndpoints.ToDto(item), ct);
        }

        await ShoppingEndpoints.NotifyCountsAsync(db, notifier, householdId, list.Id, ct);
        return Results.Ok(new MealsToListDto(items.Count, [.. items.Select(i => i.Name)]));
    }

    private static IResult? Invalid(PantryItemRequest? request)
    {
        var error = request is null || string.IsNullOrWhiteSpace(request.Name) || request.Name.Length > 200
                || request.Quantity?.Length > 50 || request.Category?.Length > 50 ? ("name", "Escreve o nome do artigo.")
            : !SupportedDates.IsSupported(request.ExpiresOn) ? ("expiresOn", SupportedDates.OutOfRangeMessage)
            : ((string, string)?)null;
        return error is var (field, message)
            ? Results.ValidationProblem(new Dictionary<string, string[]> { [field] = [message] })
            : null;
    }

    private static void Apply(PantryItem item, PantryItemRequest request, DateTimeOffset now)
    {
        item.Name = request.Name.Trim();
        item.Place = request.Place;
        item.Quantity = Clean(request.Quantity);
        item.Category = Clean(request.Category);
        item.ExpiresOn = request.ExpiresOn;
        item.IsLow = request.IsLow;
        item.UpdatedAt = now;
    }

    private static string? Clean(string? text) => string.IsNullOrWhiteSpace(text) ? null : text.Trim();

    private static PantryItemDto ToDto(PantryItem i) => new(i.Id, i.Name, i.Place, i.Quantity, i.Category, i.ExpiresOn, i.IsLow, i.AddedByUserId);
}
