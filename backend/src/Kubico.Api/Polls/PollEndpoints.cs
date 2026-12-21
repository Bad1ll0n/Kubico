using System.ComponentModel.DataAnnotations;
using System.Security.Claims;
using Kubico.Api.Common;
using Kubico.Api.Notifications;
using Kubico.Api.Realtime;
using Kubico.Domain.Households;
using Kubico.Domain.Notifications;
using Kubico.Domain.Polls;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Polls;

public record PollVoteDto(Guid UserId, IReadOnlyList<int> Choices);

public record PollDto(
    Guid Id, Guid CreatedByUserId, string Question, IReadOnlyList<string> Options, bool MultipleChoice,
    DateTimeOffset? ClosesAt, bool IsOpen, DateTimeOffset CreatedAt, IReadOnlyList<PollVoteDto> Votes);

public record PollRequest(
    Guid? Id,
    [property: Required, StringLength(Poll.MaxQuestion)] string Question,
    [property: Required] List<string> Options,
    bool MultipleChoice = false,
    DateTimeOffset? ClosesAt = null);

/// <summary>As posições das respostas escolhidas; vazio tira o voto.</summary>
public record VoteRequest([property: Required] List<int> Choices);

/// <summary>
/// As votações rápidas da família ("O que jantamos?"). São de todos os membros da casa, como o mural: qualquer um
/// (crianças e convidados incluídos) pergunta e vota, e vê-se quem votou em quê. Fechar e apagar é de quem a criou e
/// dos adultos.
/// </summary>
public static class PollEndpoints
{
    /// <summary>Quantas fechadas se mostram.</summary>
    private const int ClosedShown = 30;

    public static RouteGroupBuilder MapPollEndpoints(this RouteGroupBuilder api)
    {
        var polls = api.MapGroup("/households/{householdId:guid}/polls")
            .WithTags("Polls")
            .RequireAuthorization();

        polls.MapGet("/", GetPolls);
        polls.MapPost("/", Create);
        polls.MapPut("/{pollId:guid}/vote", Vote);
        polls.MapPost("/{pollId:guid}/close", Close);
        polls.MapDelete("/{pollId:guid}", Delete);
        return api;
    }

    private static async Task<IResult> GetPolls(
        Guid householdId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access, TimeProvider clock,
        CancellationToken ct)
    {
        var (_, error) = await access.RequireMemberAsync(principal.GetUserId(), householdId, ct);
        if (error is not null)
        {
            return error;
        }

        var now = clock.GetUtcNow();
        var all = db.Polls.AsNoTracking().Include(p => p.Votes).Where(p => p.HouseholdId == householdId);
        var open = await all.Where(p => p.ClosedAt == null && (p.ClosesAt == null || p.ClosesAt > now))
            .OrderByDescending(p => p.CreatedAt).ThenBy(p => p.Id).ToListAsync(ct);
        var closed = await all.Where(p => p.ClosedAt != null || p.ClosesAt <= now)
            .OrderByDescending(p => p.CreatedAt).ThenBy(p => p.Id).Take(ClosedShown).ToListAsync(ct);
        return Results.Ok(open.Concat(closed).Select(p => ToDto(p, now)));
    }

    /// <summary>Para o Hoje: as abertas e o resultado das que fecharam no último dia.</summary>
    public static async Task<List<PollDto>> TodayForAsync(KubicoDbContext db, Guid householdId, DateTimeOffset now, CancellationToken ct)
    {
        var since = now.AddDays(-1);
        var polls = await db.Polls.AsNoTracking().Include(p => p.Votes)
            .Where(p => p.HouseholdId == householdId
                && ((p.ClosedAt == null && (p.ClosesAt == null || p.ClosesAt > since)) || p.ClosedAt > since))
            .OrderByDescending(p => p.CreatedAt).ThenBy(p => p.Id)
            .ToListAsync(ct);
        return [.. polls.OrderByDescending(p => p.IsOpen(now)).Select(p => ToDto(p, now))];
    }

    private static async Task<IResult> Create(
        Guid householdId, PollRequest request, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, NotificationService notifications, TimeProvider clock, CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var (_, error) = await access.RequireMemberAsync(userId, householdId, ct);
        if (error is not null)
        {
            return error;
        }

        var now = clock.GetUtcNow();
        if (await CreateOnce.FindAsync(db.Polls.Include(p => p.Votes), request.Id, householdId, p => ToDto(p, now), ct) is { } repeated)
        {
            return repeated;
        }

        if (string.IsNullOrWhiteSpace(request.Question))
        {
            return Invalid("question", "Escreve a pergunta.");
        }

        var options = request.Options.Where(o => !string.IsNullOrWhiteSpace(o)).Select(o => o.Trim()).ToList();
        if (options.Count is < Poll.MinOptions or > Poll.MaxOptions)
        {
            return Invalid("options", "Escreve entre 2 e 10 respostas.");
        }

        if (options.Any(o => o.Length > Poll.MaxOption))
        {
            return Invalid("options", "Cada resposta tem de ter no máximo 80 caracteres.");
        }

        if (options.Distinct(StringComparer.OrdinalIgnoreCase).Count() != options.Count)
        {
            return Invalid("options", "Há duas respostas iguais.");
        }

        if (request.ClosesAt is { } closes && (closes <= now || closes > now.AddDays(Poll.MaxDays)))
        {
            return Invalid("closesAt", "Escolhe um prazo até 30 dias.");
        }

        if (await db.Polls.CountAsync(p => p.HouseholdId == householdId && p.ClosedAt == null && (p.ClosesAt == null || p.ClosesAt > now), ct)
            >= Poll.MaxOpen)
        {
            return Results.Problem(
                title: "Já há 20 votações abertas. Fecha uma para começar outra.", statusCode: StatusCodes.Status409Conflict);
        }

        var poll = new Poll
        {
            Id = request.Id ?? Guid.NewGuid(), HouseholdId = householdId, CreatedByUserId = userId,
            Question = request.Question.Trim(), Options = options, MultipleChoice = request.MultipleChoice,
            ClosesAt = request.ClosesAt?.ToUniversalTime(), CreatedAt = now,
        };
        db.Polls.Add(poll);
        if (await CreateOnce.SaveAsync(db, db.Polls.Include(p => p.Votes), request.Id, householdId, p => ToDto(p, now), ct) is { } raced)
        {
            return raced;
        }

        await notifier.PollsChanged(householdId, ct);
        var name = await db.Users.AsNoTracking().Where(u => u.Id == userId).Select(u => u.DisplayName).SingleAsync(ct);
        await notifications.NotifyAsync(
            householdId, await MembersAsync(db, householdId, ct), userId, NotificationKind.PollOpened,
            $"{name} pergunta: {poll.Question}", string.Join(" · ", poll.Options), poll.Id, ct);
        return Results.Created($"/api/households/{householdId}/polls/{poll.Id}", ToDto(poll, now));
    }

    private static async Task<IResult> Vote(
        Guid householdId, Guid pollId, VoteRequest request, ClaimsPrincipal principal, KubicoDbContext db,
        HouseholdAccess access, HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var (poll, _, error) = await FindAsync(householdId, pollId, userId, db, access, ct);
        if (error is not null)
        {
            return error;
        }

        var now = clock.GetUtcNow();
        if (!poll!.IsOpen(now))
        {
            return Results.Problem(title: "Esta votação já fechou.", statusCode: StatusCodes.Status409Conflict);
        }

        var choices = request.Choices.Distinct().Order().ToList();
        if (choices.Any(c => c < 0 || c >= poll.Options.Count))
        {
            return Invalid("choices", "Escolhe uma das respostas.");
        }

        if (choices.Count > 1 && !poll.MultipleChoice)
        {
            return Invalid("choices", "Nesta votação escolhe-se só uma resposta.");
        }

        var mine = poll.Votes.SingleOrDefault(v => v.UserId == userId);
        if (choices.Count == 0)
        {
            if (mine is not null)
            {
                poll.Votes.Remove(mine);
            }
        }
        else if (mine is null)
        {
            // Uma linha por pessoa: dois pedidos ao mesmo tempo nunca dão dois votos (o segundo recebe 409).
            db.PollVotes.Add(new PollVote { PollId = poll.Id, UserId = userId, Choices = choices, VotedAt = now });
        }
        else
        {
            mine.Choices = choices;
            mine.VotedAt = now;
        }

        await db.SaveChangesAsync(ct);
        await notifier.PollsChanged(householdId, ct);
        return Results.Ok(ToDto(poll, now));
    }

    private static async Task<IResult> Close(
        Guid householdId, Guid pollId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, NotificationService notifications, TimeProvider clock, CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var (poll, role, error) = await FindAsync(householdId, pollId, userId, db, access, ct);
        if (error is not null)
        {
            return error;
        }

        if (!CanManage(poll!, userId, role))
        {
            return Results.Problem(title: "Só quem criou a votação e os adultos a podem fechar.", statusCode: StatusCodes.Status403Forbidden);
        }

        var now = clock.GetUtcNow();
        if (poll!.ClosedAt is null)
        {
            await CloseAsync(db, notifications, notifier, poll, userId, now, ct);
        }

        return Results.Ok(ToDto(poll, now));
    }

    private static async Task<IResult> Delete(
        Guid householdId, Guid pollId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var (poll, role, error) = await FindAsync(householdId, pollId, userId, db, access, ct);
        if (error is not null)
        {
            return error;
        }

        if (!CanManage(poll!, userId, role))
        {
            return Results.Problem(title: "Só quem criou a votação e os adultos a podem apagar.", statusCode: StatusCodes.Status403Forbidden);
        }

        // Os votos vão em cascata; os avisos que falam dela também saem.
        await db.Notifications.Where(n => n.HouseholdId == householdId && n.EntityId == pollId).ExecuteDeleteAsync(ct);
        db.Polls.Remove(poll!);
        await db.SaveChangesAsync(ct);
        await notifier.PollsChanged(householdId, ct);
        return Results.NoContent();
    }

    /// <summary>
    /// Fecha e diz o resultado à casa (menos a quem a fechou). O fecho e os avisos gravam-se juntos, e a versão da
    /// votação deixa passar um só fecho: o resultado nunca sai duas vezes nem se perde.
    /// </summary>
    public static async Task<int> CloseAsync(
        KubicoDbContext db, NotificationService notifications, HouseholdNotifier notifier, Poll poll, Guid actorUserId,
        DateTimeOffset now, CancellationToken ct)
    {
        poll.ClosedAt = now;
        var created = await notifications.CreateAsync(
            poll.HouseholdId, await MembersAsync(db, poll.HouseholdId, ct), actorUserId, NotificationKind.PollClosed,
            $"Votação fechada: {poll.Question}", Result(poll), poll.Id);
        // Sem ninguém a avisar (uma casa com uma só pessoa), o fecho ainda está por gravar.
        await db.SaveChangesAsync(ct);
        await notifications.PublishAsync(created);
        await notifier.PollsChanged(poll.HouseholdId, ct);
        return created.Count;
    }

    private static string Result(Poll poll)
    {
        var (winners, votes) = poll.Winners();
        return winners.Count switch
        {
            0 => "Ninguém votou.",
            1 when votes == 1 => $"Ganhou «{winners[0]}», com 1 voto.",
            1 => $"Ganhou «{winners[0]}», com {votes} votos.",
            _ => $"Empate: {string.Join(", ", winners)}",
        };
    }

    private static bool CanManage(Poll poll, Guid userId, HouseholdRole role) =>
        poll.CreatedByUserId == userId || role.CanManageContent();

    private static async Task<(Poll? Poll, HouseholdRole Role, IResult? Error)> FindAsync(
        Guid householdId, Guid pollId, Guid userId, KubicoDbContext db, HouseholdAccess access, CancellationToken ct)
    {
        var (role, error) = await access.RequireMemberAsync(userId, householdId, ct);
        if (error is not null)
        {
            return (null, default, error);
        }

        var poll = await db.Polls.Include(p => p.Votes).SingleOrDefaultAsync(p => p.Id == pollId && p.HouseholdId == householdId, ct);
        return poll is null ? (null, default, Results.NotFound()) : (poll, role!.Value, null);
    }

    private static Task<List<Guid>> MembersAsync(KubicoDbContext db, Guid householdId, CancellationToken ct) =>
        db.Memberships.AsNoTracking().Where(m => m.HouseholdId == householdId).Select(m => m.UserId).ToListAsync(ct);

    private static PollDto ToDto(Poll p, DateTimeOffset now) => new(
        p.Id, p.CreatedByUserId, p.Question, p.Options, p.MultipleChoice, p.ClosesAt, p.IsOpen(now), p.CreatedAt,
        [.. p.Votes.OrderBy(v => v.VotedAt).ThenBy(v => v.UserId).Select(v => new PollVoteDto(v.UserId, v.Choices))]);

    private static IResult Invalid(string field, string message) =>
        Results.ValidationProblem(new Dictionary<string, string[]> { [field] = [message] });
}
