using System.ComponentModel.DataAnnotations;
using System.Security.Claims;
using Kubico.Api.Activity;
using Kubico.Api.Common;
using Kubico.Api.Realtime;
using Kubico.Domain.Households;
using Kubico.Domain.Shopping;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Shopping;

/// <summary>Nova lista; com <c>Items</c> (de uma lista-modelo), nasce já com esses artigos, por essa ordem.</summary>
public record CreateShoppingListRequest(
    [property: Required, StringLength(100, MinimumLength = 1)] string Name,
    Guid? Id = null,
    [property: MaxLength(ListTemplate.MaxItems)] List<TemplateItemDto>? Items = null);

/// <summary>
/// Novo artigo. A app pode mandar o <c>Id</c> (gerado no telemóvel): assim, reenviar o mesmo pedido depois de
/// estar sem rede não duplica o artigo. Com <c>Barcode</c> (lido com a câmara), a casa fica a saber que nome dá
/// a esse produto.
/// </summary>
public record AddShoppingItemRequest(
    [property: Required, StringLength(200, MinimumLength = 1)] string Name,
    [property: StringLength(50)] string? Quantity = null,
    [property: StringLength(50)] string? Category = null,
    Guid? Id = null,
    [property: StringLength(14)] string? Barcode = null);

/// <summary>Atualização parcial: só os campos enviados (não nulos) são alterados.</summary>
public record UpdateShoppingItemRequest(
    [property: StringLength(200, MinimumLength = 1)] string? Name = null,
    [property: StringLength(50)] string? Quantity = null,
    [property: StringLength(50)] string? Category = null,
    bool? IsChecked = null);

public record ShoppingListDto(Guid Id, Guid HouseholdId, string Name, int ItemCount, int CheckedCount, int Position = 0);

/// <summary>A ordem nova: os ids pela ordem em que devem aparecer (os que faltarem ficam como estavam).</summary>
public record ReorderRequest([property: Required, MaxLength(1000)] List<Guid> Ids);

public record ShoppingItemDto(
    Guid Id,
    Guid ListId,
    string Name,
    string? Quantity,
    string? Category,
    bool IsChecked,
    Guid AddedByUserId,
    Guid? CheckedByUserId,
    DateTimeOffset CreatedAt,
    DateTimeOffset UpdatedAt,
    string? Barcode = null,
    int? Position = null);

public static class ShoppingEndpoints
{
    public static RouteGroupBuilder MapShoppingEndpoints(this RouteGroupBuilder api)
    {
        var lists = api.MapGroup("/households/{householdId:guid}/lists")
            .WithTags("Shopping")
            .RequireAuthorization();

        lists.MapGet("/", GetLists);
        lists.MapPost("/", CreateList);
        lists.MapDelete("/{listId:guid}", DeleteList);
        lists.MapPut("/order", ReorderLists);

        lists.MapGet("/{listId:guid}/items", GetItems);
        lists.MapPost("/{listId:guid}/items", AddItem);
        lists.MapPatch("/{listId:guid}/items/{itemId:guid}", UpdateItem);
        lists.MapDelete("/{listId:guid}/items/{itemId:guid}", DeleteItem);
        lists.MapPost("/{listId:guid}/items/clear-checked", ClearChecked);
        lists.MapPut("/{listId:guid}/items/order", ReorderItems);

        return api;
    }

    internal static async Task<IResult> GetLists(
        Guid householdId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access, CancellationToken ct)
    {
        var (_, _, error) = await access.RequireAsync(
            principal.GetUserId(), householdId, HouseholdModule.Shopping, ModuleAccess.View, ct);
        if (error is not null)
        {
            return error;
        }

        var lists = await db.ShoppingLists.AsNoTracking()
            .Where(l => l.HouseholdId == householdId)
            .OrderBy(l => l.Position)
            .ThenBy(l => l.Name)
            .Select(l => new ShoppingListDto(
                l.Id, l.HouseholdId, l.Name, l.Items.Count, l.Items.Count(i => i.IsChecked), l.Position))
            .ToListAsync(ct);

        return Results.Ok(lists);
    }

    private static async Task<IResult> CreateList(
        Guid householdId,
        CreateShoppingListRequest request,
        ClaimsPrincipal principal,
        KubicoDbContext db,
        ActivityLog activity,
        HouseholdAccess access,
        HouseholdNotifier notifier,
        TimeProvider clock,
        CancellationToken ct)
    {
        var (_, _, error) = await access.RequireAsync(
            principal.GetUserId(), householdId, HouseholdModule.Shopping, ModuleAccess.Manage, ct);
        if (error is not null)
        {
            return error;
        }

        if ((request.Items ?? []).Any(i => string.IsNullOrWhiteSpace(i.Name)))
        {
            return Results.ValidationProblem(new Dictionary<string, string[]> { ["Items"] = ["O nome é obrigatório."] });
        }

        // Repetir o pedido devolve a lista como está agora, com as contagens.
        var lists = db.ShoppingLists.Include(l => l.Items);
        if (await CreateOnce.FindAsync(lists, request.Id, householdId, l => ToDto(l), ct) is { } repeated)
        {
            return repeated;
        }

        var now = clock.GetUtcNow();
        var last = await db.ShoppingLists.Where(l => l.HouseholdId == householdId).MaxAsync(l => (int?)l.Position, ct);
        var list = new ShoppingList
        {
            Id = request.Id ?? Guid.NewGuid(),
            HouseholdId = householdId,
            Name = request.Name.Trim(),
            CreatedAt = now,
            Position = (last ?? -1) + 1,
        };
        db.ShoppingLists.Add(list);
        db.ShoppingItems.AddRange((request.Items ?? []).Select((item, index) => new ShoppingItem
        {
            ListId = list.Id,
            Name = item.Name.Trim(),
            Quantity = Clean(item.Quantity),
            Category = Clean(item.Category),
            Position = index,
            AddedByUserId = principal.GetUserId(),
            CreatedAt = now,
            UpdatedAt = now,
        }));
        activity.Capture(householdId, principal.GetUserId(), HouseholdModule.Shopping, $"criou a lista «{list.Name}»");
        if (await CreateOnce.SaveAsync(db, lists, request.Id, householdId, l => ToDto(l), ct) is { } raced)
        {
            return raced;
        }

        var dto = ToDto(list);
        await notifier.ShoppingListUpserted(householdId, dto, ct);

        return Results.Created($"/api/households/{householdId}/lists/{list.Id}", dto);
    }

    private static ShoppingListDto ToDto(ShoppingList l) =>
        new(l.Id, l.HouseholdId, l.Name, l.Items.Count, l.Items.Count(i => i.IsChecked), l.Position);

    private static async Task<IResult> DeleteList(
        Guid householdId,
        Guid listId,
        ClaimsPrincipal principal,
        KubicoDbContext db,
        ActivityLog activity,
        HouseholdAccess access,
        HouseholdNotifier notifier,
        CancellationToken ct)
    {
        var (_, _, error) = await access.RequireAsync(
            principal.GetUserId(), householdId, HouseholdModule.Shopping, ModuleAccess.Manage, ct);
        if (error is not null)
        {
            return error;
        }

        var list = await db.ShoppingLists.SingleOrDefaultAsync(l => l.Id == listId && l.HouseholdId == householdId, ct);
        if (list is null)
        {
            return Results.NotFound();
        }

        // Os artigos vão com a lista: carregam-se para o histórico os poder repor.
        await db.ShoppingItems.Where(i => i.ListId == listId).LoadAsync(ct);
        db.ShoppingLists.Remove(list);
        activity.Capture(householdId, principal.GetUserId(), HouseholdModule.Shopping, $"apagou a lista «{list.Name}»");
        await db.SaveChangesAsync(ct);
        await notifier.ShoppingListDeleted(householdId, listId, ct);

        return Results.NoContent();
    }

    private static async Task<IResult> GetItems(
        Guid householdId, Guid listId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access, CancellationToken ct)
    {
        var (_, _, error) = await access.RequireAsync(
            principal.GetUserId(), householdId, HouseholdModule.Shopping, ModuleAccess.View, ct);
        if (error is not null)
        {
            return error;
        }

        if (!await ListBelongsTo(db, listId, householdId, ct))
        {
            return Results.NotFound();
        }

        var items = await db.ShoppingItems.AsNoTracking()
            .Where(i => i.ListId == listId)
            .ToListAsync(ct);

        // Por comprar primeiro, agrupado por categoria; os comprados vão para o fim.
        var ordered = items
            .OrderBy(i => i.IsChecked)
            .ThenBy(i => i.Category ?? "￿", StringComparer.OrdinalIgnoreCase)
            .ThenBy(i => i.Position ?? int.MaxValue)
            .ThenBy(i => i.CreatedAt)
            .Select(ToDto)
            .ToList();

        return Results.Ok(ordered);
    }

    private static async Task<IResult> AddItem(
        Guid householdId,
        Guid listId,
        AddShoppingItemRequest request,
        ClaimsPrincipal principal,
        KubicoDbContext db,
        ActivityLog activity,
        HouseholdAccess access,
        HouseholdNotifier notifier,
        TimeProvider clock,
        CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var (_, _, error) = await access.RequireAsync(
            userId, householdId, HouseholdModule.Shopping, ModuleAccess.Participate, ct);
        if (error is not null)
        {
            return error;
        }

        // A lista (e o nome, para o histórico) numa só consulta.
        if (await ListNameIn(db, listId, householdId, ct) is not { } listName)
        {
            return Results.NotFound();
        }

        var barcode = Clean(request.Barcode);
        if (barcode is not null && !Barcodes.IsValid(barcode))
        {
            return Results.Problem(title: "Este código de barras não é válido.", statusCode: StatusCodes.Status400BadRequest);
        }

        if (request.Id is { } id && await db.ShoppingItems.AsNoTracking().SingleOrDefaultAsync(i => i.Id == id, ct) is { } existing)
        {
            // Pedido repetido (a app voltou a enviá-lo): devolve o artigo que já existe.
            return existing.ListId == listId
                ? Results.Ok(ToDto(existing))
                : Results.Problem(title: "Este artigo já existe noutra lista.", statusCode: StatusCodes.Status409Conflict);
        }

        var now = clock.GetUtcNow();
        var item = new ShoppingItem
        {
            Id = request.Id ?? Guid.NewGuid(),
            ListId = listId,
            Name = request.Name.Trim(),
            Quantity = Clean(request.Quantity),
            Category = Clean(request.Category),
            Barcode = barcode,
            AddedByUserId = userId,
            CreatedAt = now,
            UpdatedAt = now,
        };
        db.ShoppingItems.Add(item);
        if (barcode is not null)
        {
            await ProductEndpoints.RememberAsync(db, householdId, barcode, item.Name, item.Category, now, ct);
        }

        activity.Capture(
            householdId, userId, HouseholdModule.Shopping, $"pôs «{item.Name}» na lista «{listName}»",
            access: ModuleAccess.Participate);
        try
        {
            await db.SaveChangesAsync(ct);
        }
        catch (DbUpdateException e) when (request.Id is { } repeated && e is not DbUpdateConcurrencyException)
        {
            // O mesmo artigo chegou duas vezes ao mesmo tempo (a fila sem rede a reenviar): fica o que chegou primeiro.
            db.ChangeTracker.Clear();
            if (await db.ShoppingItems.AsNoTracking().SingleOrDefaultAsync(i => i.Id == repeated, ct) is not { } first)
            {
                throw;
            }

            return first.ListId == listId
                ? Results.Ok(ToDto(first))
                : Results.Problem(title: "Este artigo já existe noutra lista.", statusCode: StatusCodes.Status409Conflict);
        }

        var dto = ToDto(item);
        await notifier.ShoppingItemUpserted(householdId, dto, ct);
        await NotifyCountsAsync(db, notifier, householdId, listId, ct);

        return Results.Created($"/api/households/{householdId}/lists/{listId}/items/{item.Id}", dto);
    }

    private static async Task<IResult> UpdateItem(
        Guid householdId,
        Guid listId,
        Guid itemId,
        UpdateShoppingItemRequest request,
        ClaimsPrincipal principal,
        KubicoDbContext db,
        ActivityLog activity,
        HouseholdAccess access,
        HouseholdNotifier notifier,
        TimeProvider clock,
        CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var (_, _, error) = await access.RequireAsync(
            userId, householdId, HouseholdModule.Shopping, ModuleAccess.Participate, ct);
        if (error is not null)
        {
            return error;
        }

        var item = await FindItem(db, householdId, listId, itemId, ct);
        if (item is null)
        {
            return Results.NotFound();
        }

        if (request.Name is not null)
        {
            if (string.IsNullOrWhiteSpace(request.Name))
            {
                return Results.ValidationProblem(new Dictionary<string, string[]> { ["Name"] = ["O nome é obrigatório."] });
            }

            item.Name = request.Name.Trim();
        }

        if (request.Quantity is not null)
        {
            item.Quantity = Clean(request.Quantity);
        }

        if (request.Category is not null)
        {
            item.Category = Clean(request.Category);
        }

        var countsChange = request.IsChecked is { } isChecked && isChecked != item.IsChecked;
        if (countsChange)
        {
            item.IsChecked = request.IsChecked!.Value;
            item.CheckedByUserId = item.IsChecked ? userId : null;
        }

        item.UpdatedAt = clock.GetUtcNow();
        if (item.Barcode is not null && (request.Name is not null || request.Category is not null))
        {
            // Mudou o nome a um artigo lido com a câmara: da próxima vez já aparece assim.
            await ProductEndpoints.RememberAsync(db, householdId, item.Barcode, item.Name, item.Category, item.UpdatedAt, ct);
        }

        activity.Capture(householdId, userId, HouseholdModule.Shopping, request.IsChecked switch
        {
            true => $"marcou «{item.Name}» como comprado",
            false => $"desmarcou «{item.Name}»",
            _ => $"mudou «{item.Name}»",
        }, access: ModuleAccess.Participate);
        await db.SaveChangesAsync(ct);

        // O que se compra alimenta as sugestões e a ordem do supermercado (F4-22).
        if (countsChange)
        {
            await ShoppingInsightsEndpoints.RecordPurchaseAsync(db, householdId, item, userId, item.UpdatedAt, ct);
        }

        var dto = ToDto(item);
        await notifier.ShoppingItemUpserted(householdId, dto, ct);
        if (countsChange)
        {
            await NotifyCountsAsync(db, notifier, householdId, listId, ct);
        }

        return Results.Ok(dto);
    }

    private static async Task<IResult> DeleteItem(
        Guid householdId,
        Guid listId,
        Guid itemId,
        ClaimsPrincipal principal,
        KubicoDbContext db,
        ActivityLog activity,
        HouseholdAccess access,
        HouseholdNotifier notifier,
        CancellationToken ct)
    {
        var (_, _, error) = await access.RequireAsync(
            principal.GetUserId(), householdId, HouseholdModule.Shopping, ModuleAccess.Participate, ct);
        if (error is not null)
        {
            return error;
        }

        // O artigo e o nome da lista (para o histórico) numa só consulta.
        var found = await db.ShoppingItems
            .Where(i => i.Id == itemId && i.ListId == listId && i.List.HouseholdId == householdId)
            .Select(i => new { Item = i, ListName = i.List.Name })
            .SingleOrDefaultAsync(ct);
        if (found is null)
        {
            return Results.NotFound();
        }

        var item = found.Item;
        activity.Capture(
            householdId, principal.GetUserId(), HouseholdModule.Shopping,
            $"tirou «{item.Name}» da lista «{found.ListName}»", access: ModuleAccess.Participate);
        db.ShoppingItems.Remove(item);
        await db.SaveChangesAsync(ct);
        await notifier.ShoppingItemDeleted(householdId, listId, itemId, ct);
        await NotifyCountsAsync(db, notifier, householdId, listId, ct);

        return Results.NoContent();
    }

    private static async Task<IResult> ClearChecked(
        Guid householdId,
        Guid listId,
        ClaimsPrincipal principal,
        KubicoDbContext db,
        ActivityLog activity,
        HouseholdAccess access,
        HouseholdNotifier notifier,
        CancellationToken ct)
    {
        var (_, _, error) = await access.RequireAsync(
            principal.GetUserId(), householdId, HouseholdModule.Shopping, ModuleAccess.Participate, ct);
        if (error is not null)
        {
            return error;
        }

        if (await ListNameIn(db, listId, householdId, ct) is not { } listName)
        {
            return Results.NotFound();
        }

        var checkedItems = await db.ShoppingItems.Where(i => i.ListId == listId && i.IsChecked).ToListAsync(ct);
        if (checkedItems.Count == 0)
        {
            return Results.Ok(new { Removed = 0 });
        }

        db.ShoppingItems.RemoveRange(checkedItems);
        activity.Capture(householdId, principal.GetUserId(), HouseholdModule.Shopping,
            $"limpou {checkedItems.Count} {(checkedItems.Count == 1 ? "artigo comprado" : "artigos comprados")} da lista «{listName}»",
            access: ModuleAccess.Participate);
        await db.SaveChangesAsync(ct);

        // Uma mensagem para todos os artigos (antes era uma por artigo) e outra com as contagens novas.
        await notifier.ShoppingItemsDeleted(householdId, listId, [.. checkedItems.Select(i => i.Id)], ct);
        await NotifyCountsAsync(db, notifier, householdId, listId, ct);

        return Results.Ok(new { Removed = checkedItems.Count });
    }

    /// <summary>O nome da lista, se for desta casa (null se não existir ou for de outra).</summary>
    private static Task<string?> ListNameIn(KubicoDbContext db, Guid listId, Guid householdId, CancellationToken ct) =>
        db.ShoppingLists.Where(l => l.Id == listId && l.HouseholdId == householdId).Select(l => (string?)l.Name).SingleOrDefaultAsync(ct);

    /// <summary>A lista com as contagens de artigos (as mesmas do GET /lists).</summary>
    internal static Task<ShoppingListDto?> ListDtoAsync(KubicoDbContext db, Guid listId, CancellationToken ct) =>
        db.ShoppingLists.AsNoTracking()
            .Where(l => l.Id == listId)
            .Select(l => new ShoppingListDto(l.Id, l.HouseholdId, l.Name, l.Items.Count, l.Items.Count(i => i.IsChecked), l.Position))
            .SingleOrDefaultAsync(ct);

    /// <summary>
    /// Depois de mudar os artigos de uma lista: envia a lista com as contagens novas (<c>ShoppingListUpserted</c>),
    /// para as apps não terem de voltar a pedir todas as listas a cada artigo (P2).
    /// </summary>
    internal static async Task NotifyCountsAsync(
        KubicoDbContext db, HouseholdNotifier notifier, Guid householdId, Guid listId, CancellationToken ct)
    {
        if (await ListDtoAsync(db, listId, ct) is { } list)
        {
            await notifier.ShoppingListUpserted(householdId, list, ct);
        }
    }

    private static Task<bool> ListBelongsTo(KubicoDbContext db, Guid listId, Guid householdId, CancellationToken ct) =>
        db.ShoppingLists.AnyAsync(l => l.Id == listId && l.HouseholdId == householdId, ct);

    private static Task<ShoppingItem?> FindItem(
        KubicoDbContext db, Guid householdId, Guid listId, Guid itemId, CancellationToken ct) =>
        db.ShoppingItems.SingleOrDefaultAsync(
            i => i.Id == itemId && i.ListId == listId && i.List.HouseholdId == householdId, ct);

    private static string? Clean(string? value) =>
        string.IsNullOrWhiteSpace(value) ? null : value.Trim();

    internal static ShoppingItemDto ToDto(ShoppingItem i) => new(
        i.Id, i.ListId, i.Name, i.Quantity, i.Category, i.IsChecked,
        i.AddedByUserId, i.CheckedByUserId, i.CreatedAt, i.UpdatedAt, i.Barcode, i.Position);

    /// <summary>Arrastar as listas: a nova ordem das listas da casa (só quem gere as Compras).</summary>
    private static async Task<IResult> ReorderLists(
        Guid householdId,
        ReorderRequest request,
        ClaimsPrincipal principal,
        KubicoDbContext db,
        HouseholdAccess access,
        HouseholdNotifier notifier,
        CancellationToken ct)
    {
        var (_, _, error) = await access.RequireAsync(
            principal.GetUserId(), householdId, HouseholdModule.Shopping, ModuleAccess.Manage, ct);
        if (error is not null)
        {
            return error;
        }

        var ids = request.Ids.Distinct().ToList();
        var lists = await db.ShoppingLists.Where(l => l.HouseholdId == householdId && ids.Contains(l.Id)).ToListAsync(ct);
        foreach (var list in lists)
        {
            list.Position = ids.IndexOf(list.Id);
        }

        await db.SaveChangesAsync(ct);
        await notifier.ShoppingListsReordered(householdId, [.. ids.Where(id => lists.Any(l => l.Id == id))], ct);
        return Results.NoContent();
    }

    /// <summary>
    /// Arrastar os artigos: a ordem nova dentro da lista (quem usa as Compras). Os ids de fora da lista ignoram-se; os
    /// artigos que faltarem ficam como estavam. Uma só mensagem em tempo real (<c>ShoppingItemsReordered</c>).
    /// </summary>
    private static async Task<IResult> ReorderItems(
        Guid householdId,
        Guid listId,
        ReorderRequest request,
        ClaimsPrincipal principal,
        KubicoDbContext db,
        HouseholdAccess access,
        HouseholdNotifier notifier,
        TimeProvider clock,
        CancellationToken ct)
    {
        var (_, _, error) = await access.RequireAsync(
            principal.GetUserId(), householdId, HouseholdModule.Shopping, ModuleAccess.Participate, ct);
        if (error is not null)
        {
            return error;
        }

        if (!await ListBelongsTo(db, listId, householdId, ct))
        {
            return Results.NotFound();
        }

        var ids = request.Ids.Distinct().ToList();
        var items = await db.ShoppingItems.Where(i => i.ListId == listId && ids.Contains(i.Id)).ToListAsync(ct);
        var now = clock.GetUtcNow();
        foreach (var item in items)
        {
            item.Position = ids.IndexOf(item.Id);
            item.UpdatedAt = now;
        }

        await db.SaveChangesAsync(ct);
        await notifier.ShoppingItemsReordered(householdId, listId, [.. ids.Where(id => items.Any(i => i.Id == id))], ct);
        return Results.NoContent();
    }
}
