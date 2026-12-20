using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Common;

/// <summary>
/// Criar sem duplicar: quem cria pode mandar o id. Se a resposta se perdeu e o pedido se repete (ou chega duas vezes ao
/// mesmo tempo), devolve-se o que já existe em vez de criar outro evento, tarefa, despesa ou acerto.
/// </summary>
public static class CreateOnce
{
    /// <summary>A resposta a dar se já existe algo com este id; null se ainda não existe (ou não veio id).</summary>
    public static async Task<IResult?> FindAsync<T>(
        IQueryable<T> set, Guid? id, Guid householdId, Func<T, object> dto, CancellationToken ct)
        where T : class
    {
        if (id is not { } known
            || await set.AsNoTracking().SingleOrDefaultAsync(x => EF.Property<Guid>(x, "Id") == known, ct) is not { } existing)
        {
            return null;
        }

        return await set.AnyAsync(x => EF.Property<Guid>(x, "Id") == known && EF.Property<Guid>(x, "HouseholdId") == householdId, ct)
            ? Results.Ok(dto(existing))
            : Results.Problem(title: "Este pedido já foi usado noutra casa.", statusCode: StatusCodes.Status409Conflict);
    }

    /// <summary>Grava; se outro pedido igual chegou primeiro, devolve a resposta com o que ele criou.</summary>
    public static async Task<IResult?> SaveAsync<T>(
        KubicoDbContext db, IQueryable<T> set, Guid? id, Guid householdId, Func<T, object> dto, CancellationToken ct)
        where T : class
    {
        try
        {
            await db.SaveChangesAsync(ct);
            return null;
        }
        catch (DbUpdateException e) when (id is not null && ApiExceptionHandler.IsUniqueViolation(e))
        {
            db.ChangeTracker.Clear();
            if (await FindAsync(set, id, householdId, dto, ct) is { } first)
            {
                return first;
            }

            throw;
        }
    }
}
