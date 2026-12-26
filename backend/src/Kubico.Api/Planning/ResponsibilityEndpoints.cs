using System.ComponentModel.DataAnnotations;
using System.Security.Claims;
using Kubico.Api.Common;
using Kubico.Api.Notifications;
using Kubico.Api.Realtime;
using Kubico.Domain.Households;
using Kubico.Domain.Notifications;
using Kubico.Domain.Planning;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Planning;

/// <summary>
/// Um assunto. <c>Id</c> só nos que a família escreveu. <c>OwnerGetsAlerts</c>: se os avisos vão só para quem trata dele
/// (null nos assuntos que não têm avisos). <c>IsRelevant</c>: false quando a casa ainda não tem nada disto (sem animais).
/// </summary>
public record ResponsibilityDto(
    ResponsibilityTopic Topic, Guid? Id, string? Title, Guid? UserId, bool? OwnerGetsAlerts, bool IsRelevant);

/// <summary>O que cada adulto leva: os assuntos e as tarefas feitas nos últimos 30 dias (null para quem não vê as Tarefas).</summary>
public record LoadDto(Guid UserId, int Topics, int? ChoresDone);

public record ResponsibilitiesDto(IReadOnlyList<ResponsibilityDto> Topics, IReadOnlyList<LoadDto> People);

public record AssignRequest(Guid? UserId);

public record OtherTopicRequest(Guid? Id, [property: Required, StringLength(Responsibility.MaxTitle)] string Title, Guid? UserId = null);

/// <summary>
/// "Quem trata do quê": cada assunto da casa com uma pessoa que o tem por inteiro. Todos os membros veem; só os adultos
/// mudam. Os avisos do assunto passam a ir só para essa pessoa (<see cref="ResponsibilityRouting"/>).
/// </summary>
public static class ResponsibilityEndpoints
{
    public static RouteGroupBuilder MapResponsibilityEndpoints(this RouteGroupBuilder api)
    {
        var group = api.MapGroup("/households/{householdId:guid}/responsibilities")
            .WithTags("Planning")
            .RequireAuthorization();
        group.MapGet("/", Get);
        group.MapPut("/topics/{topic}", Assign);
        group.MapPost("/", Create);
        group.MapPut("/{id:guid}", Update);
        group.MapDelete("/{id:guid}", Delete);
        return api;
    }

    internal static async Task<IResult> Get(
        Guid householdId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access, TimeProvider clock, CancellationToken ct)
    {
        var (role, error) = await access.RequireMemberAsync(principal.GetUserId(), householdId, ct);
        if (error is not null)
        {
            return error;
        }

        var now = clock.GetUtcNow();
        var today = (await db.Households.AsNoTracking().SingleAsync(h => h.Id == householdId, ct)).Today(now);
        var stored = await db.Responsibilities.AsNoTracking().Where(r => r.HouseholdId == householdId)
            .OrderBy(r => r.CreatedAt).ThenBy(r => r.Id).ToListAsync(ct);
        var members = await db.Memberships.AsNoTracking().Where(m => m.HouseholdId == householdId)
            .OrderBy(m => m.JoinedAt).ThenBy(m => m.UserId).Select(m => new { m.UserId, m.Role }).ToListAsync(ct);

        var topics = new List<ResponsibilityDto>();
        foreach (var topic in Enum.GetValues<ResponsibilityTopic>().Where(t => t != ResponsibilityTopic.Other))
        {
            var owner = stored.FirstOrDefault(r => r.Topic == topic)?.UserId;
            bool? alerts = null;
            if (ResponsibilityRouting.HasAlerts(topic))
            {
                alerts = false;
                if (owner is { } who)
                {
                    var usual = await UsualAsync(topic);
                    alerts = await ResponsibilityRouting.RouteAsync(db, householdId, topic, today, usual, ct) is [var only] && only == who;
                }
            }

            topics.Add(new(topic, null, null, owner, alerts, await IsRelevantAsync(topic)));
        }

        topics.AddRange(stored.Where(r => r.Topic == ResponsibilityTopic.Other)
            .Select(r => new ResponsibilityDto(r.Topic, r.Id, r.Title, r.UserId, null, true)));

        var seesChores = await access.GetAccessAsync(householdId, role!.Value, HouseholdModule.Chores, ct) >= ModuleAccess.View;
        var since = now.AddDays(-30);
        var done = !seesChores
            ? null
            : await db.ChoreCompletions.AsNoTracking()
                .Where(c => c.Chore.HouseholdId == householdId && c.CompletedAt >= since && c.RejectedAt == null)
                .GroupBy(c => c.UserId).Select(g => new { User = g.Key, Count = g.Count() })
                .ToListAsync(ct);
        var people = members.Where(m => m.Role.CanManageContent() || stored.Any(r => r.UserId == m.UserId))
            .Select(m => new LoadDto(
                m.UserId, stored.Count(r => r.UserId == m.UserId),
                done is null ? null : done.FirstOrDefault(d => d.User == m.UserId)?.Count ?? 0))
            .ToList();
        return Results.Ok(new ResponsibilitiesDto(topics, people));

        // Quem recebe os avisos do assunto quando ninguém trata dele.
        Task<List<Guid>> UsualAsync(ResponsibilityTopic topic) => topic switch
        {
            ResponsibilityTopic.School or ResponsibilityTopic.Health =>
                Task.FromResult(members.Where(m => m.Role.CanManageContent()).Select(m => m.UserId).ToList()),
            ResponsibilityTopic.Bills => access.MembersWithAsync(householdId, HouseholdModule.Expenses, ModuleAccess.Manage, ct),
            _ => access.MembersWithAsync(householdId, HouseholdModule.Home, ModuleAccess.Manage, ct),
        };

        async Task<bool> IsRelevantAsync(ResponsibilityTopic topic) => topic switch
        {
            ResponsibilityTopic.School => members.Any(m => m.Role is HouseholdRole.Child)
                || await db.SchoolLessons.AnyAsync(l => l.HouseholdId == householdId, ct),
            ResponsibilityTopic.Pets => await db.Pets.AnyAsync(p => p.HouseholdId == householdId, ct),
            ResponsibilityTopic.Car => await db.Appliances.AnyAsync(a => a.HouseholdId == householdId && a.FirstRegistration != null, ct),
            _ => true,
        };
    }

    private static async Task<IResult> Assign(
        Guid householdId, ResponsibilityTopic topic, AssignRequest request, ClaimsPrincipal principal, KubicoDbContext db,
        HouseholdAccess access, HouseholdNotifier notifier, NotificationService notifications, TimeProvider clock, CancellationToken ct)
    {
        var (_, error) = await access.RequireMemberAsync(principal.GetUserId(), householdId, ct, r => r.CanManageContent());
        if (error is not null)
        {
            return error;
        }

        if (!Enum.IsDefined(topic) || topic == ResponsibilityTopic.Other)
        {
            return Results.NotFound();
        }

        if (await InvalidPersonAsync(db, householdId, topic, request.UserId, ct) is { } invalid)
        {
            return invalid;
        }

        var now = clock.GetUtcNow();
        var row = await db.Responsibilities.SingleOrDefaultAsync(r => r.HouseholdId == householdId && r.Topic == topic, ct);
        if (row is null)
        {
            row = new Responsibility { HouseholdId = householdId, Topic = topic, CreatedAt = now };
            db.Responsibilities.Add(row);
        }

        return await SaveOwnerAsync(row, request.UserId, principal, db, notifier, notifications, now, ct);
    }

    private static async Task<IResult> Create(
        Guid householdId, OtherTopicRequest request, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, NotificationService notifications, TimeProvider clock, CancellationToken ct)
    {
        var (_, error) = await access.RequireMemberAsync(principal.GetUserId(), householdId, ct, r => r.CanManageContent());
        if (error is not null)
        {
            return error;
        }

        if (await CreateOnce.FindAsync(db.Responsibilities, request.Id, householdId, ToDto, ct) is { } repeated)
        {
            return repeated;
        }

        if (await InvalidPersonAsync(db, householdId, ResponsibilityTopic.Other, request.UserId, ct) is { } invalid)
        {
            return invalid;
        }

        if (string.IsNullOrWhiteSpace(request.Title))
        {
            return Invalid("title", "Escreve o assunto.");
        }

        if (await db.Responsibilities.CountAsync(r => r.HouseholdId == householdId && r.Topic == ResponsibilityTopic.Other, ct)
            >= Responsibility.MaxOther)
        {
            return Results.Problem(title: "Já há 30 assuntos. Apaga um para juntar outro.", statusCode: StatusCodes.Status409Conflict);
        }

        var now = clock.GetUtcNow();
        var row = new Responsibility
        {
            Id = request.Id ?? Guid.NewGuid(), HouseholdId = householdId, Topic = ResponsibilityTopic.Other,
            Title = request.Title.Trim(), UserId = request.UserId, CreatedAt = now, UpdatedAt = now,
        };
        db.Responsibilities.Add(row);
        if (await CreateOnce.SaveAsync(db, db.Responsibilities, request.Id, householdId, ToDto, ct) is { } first)
        {
            return first;
        }

        await TellAsync(row, null, principal.GetUserId(), db, notifier, notifications, ct);
        return Results.Created($"/api/households/{householdId}/responsibilities/{row.Id}", ToDto(row));
    }

    private static async Task<IResult> Update(
        Guid householdId, Guid id, OtherTopicRequest request, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, NotificationService notifications, TimeProvider clock, CancellationToken ct)
    {
        var (_, error) = await access.RequireMemberAsync(principal.GetUserId(), householdId, ct, r => r.CanManageContent());
        if (error is not null)
        {
            return error;
        }

        if (await OtherAsync(db, householdId, id, ct) is not { } row)
        {
            return Results.NotFound();
        }

        if (string.IsNullOrWhiteSpace(request.Title))
        {
            return Invalid("title", "Escreve o assunto.");
        }

        if (await InvalidPersonAsync(db, householdId, ResponsibilityTopic.Other, request.UserId, ct) is { } invalid)
        {
            return invalid;
        }

        row.Title = request.Title.Trim();
        return await SaveOwnerAsync(row, request.UserId, principal, db, notifier, notifications, clock.GetUtcNow(), ct);
    }

    private static async Task<IResult> Delete(
        Guid householdId, Guid id, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access, HouseholdNotifier notifier,
        CancellationToken ct)
    {
        var (_, error) = await access.RequireMemberAsync(principal.GetUserId(), householdId, ct, r => r.CanManageContent());
        if (error is not null)
        {
            return error;
        }

        if (await OtherAsync(db, householdId, id, ct) is not { } row)
        {
            return Results.NotFound();
        }

        db.Responsibilities.Remove(row);
        await db.SaveChangesAsync(ct);
        await notifier.PlanningChanged(householdId, ct);
        return Results.NoContent();
    }

    private static Task<Responsibility?> OtherAsync(KubicoDbContext db, Guid householdId, Guid id, CancellationToken ct) =>
        db.Responsibilities.SingleOrDefaultAsync(
            r => r.Id == id && r.HouseholdId == householdId && r.Topic == ResponsibilityTopic.Other, ct);

    private static async Task<IResult> SaveOwnerAsync(
        Responsibility row, Guid? userId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdNotifier notifier,
        NotificationService notifications, DateTimeOffset now, CancellationToken ct)
    {
        var before = row.UserId;
        row.UserId = userId;
        row.UpdatedAt = now;
        await db.SaveChangesAsync(ct);
        await TellAsync(row, before, principal.GetUserId(), db, notifier, notifications, ct);
        return Results.Ok(ToDto(row));
    }

    /// <summary>Avisa quem ficou com o assunto (se não foi a própria pessoa a escolher) e a casa de que mudou.</summary>
    private static async Task TellAsync(
        Responsibility row, Guid? before, Guid actor, KubicoDbContext db, HouseholdNotifier notifier, NotificationService notifications,
        CancellationToken ct)
    {
        await notifier.PlanningChanged(row.HouseholdId, ct);
        if (row.UserId is { } owner && owner != before)
        {
            // O nome do assunto traduz-se na língua de quem recebe (os que a família escreveu ficam como estão).
            var language = await db.Users.Where(u => u.Id == owner).Select(u => u.Language).SingleAsync(ct);
            await notifications.NotifyAsync(row.HouseholdId, [owner], actor, NotificationKind.ResponsibilityAssigned,
                $"Ficaste a tratar de: {row.Title ?? Texts.Translate(Name(row.Topic), language)}", null, null, ct);
        }
    }

    public static string Name(ResponsibilityTopic topic) => topic switch
    {
        ResponsibilityTopic.School => "Escola",
        ResponsibilityTopic.Health => "Saúde",
        ResponsibilityTopic.Bills => "Contas",
        ResponsibilityTopic.Food => "Refeições e compras",
        ResponsibilityTopic.Home => "Casa e documentos",
        ResponsibilityTopic.Car => "Carro",
        ResponsibilityTopic.Pets => "Animais",
        _ => "Outro assunto",
    };

    /// <summary>
    /// Tem de ser da casa. A escola, a saúde, as contas, a casa e o carro são coisas de adultos; os animais, as refeições e os
    /// outros também podem ser de uma criança.
    /// </summary>
    private static async Task<IResult?> InvalidPersonAsync(
        KubicoDbContext db, Guid householdId, ResponsibilityTopic topic, Guid? userId, CancellationToken ct)
    {
        if (userId is null)
        {
            return null;
        }

        var role = await db.Memberships.Where(m => m.HouseholdId == householdId && m.UserId == userId)
            .Select(m => (HouseholdRole?)m.Role).SingleOrDefaultAsync(ct);
        return role is null
            ? Invalid("userId", "Essa pessoa não é da casa.")
            : !role.Value.CanManageContent() && topic is not (ResponsibilityTopic.Pets or ResponsibilityTopic.Food or ResponsibilityTopic.Other)
                ? Invalid("userId", "Este assunto tem de ser de um adulto.")
                : null;
    }

    private static ResponsibilityDto ToDto(Responsibility r) =>
        new(r.Topic, r.Topic == ResponsibilityTopic.Other ? r.Id : null, r.Title, r.UserId, null, true);

    private static IResult Invalid(string field, string message) =>
        Results.ValidationProblem(new Dictionary<string, string[]> { [field] = [message] });
}

/// <summary>
/// Para quem vão os avisos de um assunto: só para quem trata dele, se os podia receber e não está fora. Senão, para quem
/// os recebia antes: um aviso nunca se perde por causa de quem ficou com o assunto.
/// </summary>
public static class ResponsibilityRouting
{
    public static bool HasAlerts(ResponsibilityTopic topic) => topic is not (ResponsibilityTopic.Food or ResponsibilityTopic.Other);

    /// <param name="usual">Quem recebe quando ninguém trata do assunto.</param>
    /// <param name="couldAlso">Quem pode receber também, sem substituir os outros (uma criança que trata do cão).</param>
    public static async Task<List<Guid>> RouteAsync(
        KubicoDbContext db, Guid householdId, ResponsibilityTopic topic, DateOnly today, List<Guid> usual, CancellationToken ct,
        List<Guid>? couldAlso = null)
    {
        var owner = await db.Responsibilities.AsNoTracking()
            .Where(r => r.HouseholdId == householdId && r.Topic == topic).Select(r => r.UserId).SingleOrDefaultAsync(ct);
        if (owner is not { } one
            || await db.MemberAbsences.AnyAsync(
                a => a.HouseholdId == householdId && a.UserId == one && a.StartDate <= today && a.EndDate >= today, ct))
        {
            return usual;
        }

        return usual.Contains(one) ? [one] : couldAlso?.Contains(one) == true ? [.. usual, one] : usual;
    }
}
