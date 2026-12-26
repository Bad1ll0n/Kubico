using System.ComponentModel.DataAnnotations;
using System.Security.Claims;
using Kubico.Api.Activity;
using Kubico.Api.Common;
using Kubico.Domain.Households;
using Kubico.Domain.Shopping;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Shopping;

public record TemplateItemDto(
    [property: Required, StringLength(200, MinimumLength = 1)] string Name,
    [property: StringLength(50)] string? Quantity = null,
    [property: StringLength(50)] string? Category = null);

/// <summary>Um modelo: pronto (do Kubico, <c>Id</c> nulo) ou da casa.</summary>
public record ListTemplateDto(Guid? Id, string Name, IReadOnlyList<TemplateItemDto> Items);

/// <summary>Os modelos da casa primeiro, os prontos depois.</summary>
public record ListTemplatesDto(IReadOnlyList<ListTemplateDto> Mine, IReadOnlyList<ListTemplateDto> Ready);

/// <summary>Guarda uma lista da casa como modelo, com os artigos que tem agora (comprados ou não).</summary>
public record SaveListTemplateRequest(
    Guid? Id,
    [property: Required, StringLength(ListTemplate.MaxName, MinimumLength = 1)] string Name,
    Guid ListId);

/// <summary>
/// As listas-modelo (área Compras): os modelos prontos (<see cref="ReadyLists"/>) e os que a casa guardou a partir das
/// suas listas. Quem vê as Compras vê os modelos; guardar e apagar pede geri-las. Criar uma lista de um modelo é o
/// <c>POST /lists</c> com os artigos escolhidos.
/// </summary>
public static class ListTemplateEndpoints
{
    public static RouteGroupBuilder MapListTemplateEndpoints(this RouteGroupBuilder api)
    {
        var group = api.MapGroup("/households/{householdId:guid}/list-templates")
            .WithTags("Shopping")
            .RequireAuthorization();

        group.MapGet("/", GetTemplates);
        group.MapPost("/", SaveTemplate);
        group.MapDelete("/{templateId:guid}", DeleteTemplate);
        return api;
    }

    private static async Task<IResult> GetTemplates(
        Guid householdId, HttpContext http, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access, CancellationToken ct)
    {
        var (_, _, error) = await access.RequireAsync(
            principal.GetUserId(), householdId, HouseholdModule.Shopping, ModuleAccess.View, ct);
        if (error is not null)
        {
            return error;
        }

        var mine = await db.ListTemplates.AsNoTracking().Where(t => t.HouseholdId == householdId).ToListAsync(ct);
        return Results.Ok(new ListTemplatesDto(
            [.. mine.OrderBy(t => t.Name, StringComparer.CurrentCultureIgnoreCase).Select(ToDto)],
            ReadyLists.For(Texts.LanguageOf(http))));
    }

    private static async Task<IResult> SaveTemplate(
        Guid householdId, SaveListTemplateRequest request, ClaimsPrincipal principal, KubicoDbContext db, ActivityLog activity,
        HouseholdAccess access, TimeProvider clock, CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var (_, _, error) = await access.RequireAsync(userId, householdId, HouseholdModule.Shopping, ModuleAccess.Manage, ct);
        if (error is not null)
        {
            return error;
        }

        if (string.IsNullOrWhiteSpace(request.Name))
        {
            return Results.ValidationProblem(new Dictionary<string, string[]> { ["Name"] = ["O nome é obrigatório."] });
        }

        if (await CreateOnce.FindAsync(db.ListTemplates, request.Id, householdId, t => ToDto(t), ct) is { } repeated)
        {
            return repeated;
        }

        if (!await db.ShoppingLists.AnyAsync(l => l.Id == request.ListId && l.HouseholdId == householdId, ct))
        {
            return Results.NotFound();
        }

        var items = (await db.ShoppingItems.AsNoTracking().Where(i => i.ListId == request.ListId).ToListAsync(ct))
            .OrderBy(i => i.Category ?? "\uffff", StringComparer.OrdinalIgnoreCase)
            .ThenBy(i => i.Position ?? int.MaxValue)
            .ThenBy(i => i.CreatedAt)
            .DistinctBy(i => i.Name, StringComparer.OrdinalIgnoreCase)
            .Take(ListTemplate.MaxItems)
            .Select(i => new ListTemplateItem { Name = i.Name, Quantity = i.Quantity, Category = i.Category })
            .ToList();
        if (items.Count == 0)
        {
            return Results.Problem(title: "Esta lista está vazia: não há nada para guardar.", statusCode: StatusCodes.Status400BadRequest);
        }

        if (await db.ListTemplates.CountAsync(t => t.HouseholdId == householdId, ct) >= ListTemplate.MaxPerHousehold)
        {
            return Results.Problem(title: "Já há 50 modelos. Apaga um para guardar outro.", statusCode: StatusCodes.Status409Conflict);
        }

        var template = new ListTemplate
        {
            Id = request.Id ?? Guid.NewGuid(), HouseholdId = householdId, Name = request.Name.Trim(), Items = items,
            CreatedByUserId = userId, CreatedAt = clock.GetUtcNow(),
        };
        db.ListTemplates.Add(template);
        activity.Capture(householdId, userId, HouseholdModule.Shopping, $"guardou o modelo «{template.Name}»", undoable: false);
        if (await CreateOnce.SaveAsync(db, db.ListTemplates, request.Id, householdId, t => ToDto(t), ct) is { } raced)
        {
            return raced;
        }

        return Results.Created($"/api/households/{householdId}/list-templates/{template.Id}", ToDto(template));
    }

    private static async Task<IResult> DeleteTemplate(
        Guid householdId, Guid templateId, ClaimsPrincipal principal, KubicoDbContext db, ActivityLog activity,
        HouseholdAccess access, CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var (_, _, error) = await access.RequireAsync(userId, householdId, HouseholdModule.Shopping, ModuleAccess.Manage, ct);
        if (error is not null)
        {
            return error;
        }

        var template = await db.ListTemplates.SingleOrDefaultAsync(t => t.Id == templateId && t.HouseholdId == householdId, ct);
        if (template is null)
        {
            return Results.NotFound();
        }

        db.ListTemplates.Remove(template);
        activity.Capture(householdId, userId, HouseholdModule.Shopping, $"apagou o modelo «{template.Name}»", undoable: false);
        await db.SaveChangesAsync(ct);
        return Results.NoContent();
    }

    private static ListTemplateDto ToDto(ListTemplate t) =>
        new(t.Id, t.Name, [.. t.Items.Select(i => new TemplateItemDto(i.Name, i.Quantity, i.Category))]);
}
