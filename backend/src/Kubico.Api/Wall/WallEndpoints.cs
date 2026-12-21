using System.Security.Claims;
using Kubico.Api.Common;
using Kubico.Api.Notifications;
using Kubico.Api.Realtime;
using Kubico.Domain.Chores;
using Kubico.Domain.Households;
using Kubico.Domain.Notifications;
using Kubico.Domain.Wall;
using Kubico.Infrastructure.Persistence;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Wall;

public record WallReactionDto(Guid UserId, string Emoji);

public record WallPostDto(
    Guid Id, Guid AuthorUserId, string? Text, bool HasPhoto, bool IsPinned, DateTimeOffset CreatedAt,
    IReadOnlyList<WallReactionDto> Reactions, DateOnly? MemoryDate = null, bool IsMemory = false);

/// <summary>Uma página do mural: os avisos fixados (só na primeira) e as mensagens, das mais recentes para trás.</summary>
public record WallPageDto(IReadOnlyList<WallPostDto> Pinned, IReadOnlyList<WallPostDto> Posts, bool HasMore);

public record PinRequest(bool Pinned);

public record ReactionRequest(string? Emoji);

/// <summary>
/// O mural da família: mensagens, fotografias e avisos fixados, com reações. É de todos os membros da casa
/// (crianças e convidados incluídos); fixar avisos e apagar as mensagens dos outros é para quem gere a casa
/// (administrador e adultos). As fotografias passam pelo mesmo tratamento das fotos de prova (tipo pelos bytes, sem
/// metadados, até 5 MB e 4096 píxeis) e só as vê quem é da casa.
/// </summary>
public static class WallEndpoints
{
    public const int PageSize = 30;

    public static RouteGroupBuilder MapWallEndpoints(this RouteGroupBuilder api)
    {
        var wall = api.MapGroup("/households/{householdId:guid}/wall")
            .WithTags("Wall")
            .RequireAuthorization();

        wall.MapGet("/", (Guid householdId, DateTimeOffset? before, ClaimsPrincipal p, KubicoDbContext db, HouseholdAccess a, CancellationToken ct)
            => GetWall(householdId, before, PageSize, p, db, a, ct));
        wall.MapPost("/", Create).DisableAntiforgery()
            .WithMetadata(new RequestSizeLimitAttribute(ChorePhoto.MaxBytes + 64 * 1024));
        wall.MapPut("/{postId:guid}/pin", Pin);
        wall.MapPut("/{postId:guid}/reaction", React);
        wall.MapDelete("/{postId:guid}", Delete);
        wall.MapGet("/{postId:guid}/photo", GetPhoto);
        return api;
    }

    public static async Task<IResult> GetWall(
        Guid householdId, DateTimeOffset? before, int limit, ClaimsPrincipal principal, KubicoDbContext db,
        HouseholdAccess access, CancellationToken ct)
    {
        var (_, error) = await access.RequireMemberAsync(principal.GetUserId(), householdId, ct);
        if (error is not null)
        {
            return error;
        }

        var all = db.WallPosts.AsNoTracking().Include(p => p.Reactions).Where(p => p.HouseholdId == householdId && !p.IsMemory);
        var pinned = before is null
            ? await all.Where(p => p.IsPinned).OrderByDescending(p => p.CreatedAt).ToListAsync(ct)
            : [];
        var query = all.Where(p => !p.IsPinned);
        if (before is { } cursor)
        {
            query = query.Where(p => p.CreatedAt < cursor);
        }

        var page = await query.OrderByDescending(p => p.CreatedAt).ThenBy(p => p.Id).Take(limit + 1).ToListAsync(ct);
        return Results.Ok(new WallPageDto(
            [.. pinned.Select(ToDto)], [.. page.Take(limit).Select(ToDto)], page.Count > limit));
    }

    private static async Task<IResult> Create(
        Guid householdId, [FromForm] Guid? id, [FromForm] string? text, [FromForm] bool? pinned,
        [FromForm] DateOnly? happenedOn, IFormFile? photo,
        ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access, HouseholdNotifier notifier,
        NotificationService notifications, TimeProvider clock, CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var (role, error) = await access.RequireMemberAsync(userId, householdId, ct);
        if (error is not null)
        {
            return error;
        }

        if (await CreateOnce.FindAsync(db.WallPosts.Include(p => p.Reactions), id, householdId, p => ToDto(p), ct) is { } repeated)
        {
            return repeated;
        }

        if (pinned == true && !role!.Value.CanManageContent())
        {
            return Results.Problem(title: "Só os adultos fixam avisos no mural.", statusCode: StatusCodes.Status403Forbidden);
        }

        var clean = string.IsNullOrWhiteSpace(text) ? null : text.Trim();
        if (clean is { Length: > WallPost.MaxText })
        {
            return Invalid("text", "A mensagem tem de ter no máximo 1000 caracteres.");
        }

        if (clean is null && photo is null)
        {
            return Invalid("text", "Escreve uma mensagem ou junta uma fotografia.");
        }

        var now = clock.GetUtcNow();
        var today = (await db.Households.AsNoTracking().SingleAsync(h => h.Id == householdId, ct)).Today(now);
        if (happenedOn is { } day && (!SupportedDates.IsSupported(day) || day > today))
        {
            return Invalid("happenedOn", "Escolhe o dia em que aconteceu.");
        }

        var isMemory = happenedOn is not null;
        if (isMemory && await db.WallPosts.CountAsync(
                p => p.HouseholdId == householdId && p.AuthorUserId == userId && p.IsMemory && p.CreatedAt > now.AddDays(-1), ct)
            >= WallPost.MaxMemoriesPerDay)
        {
            return Results.Problem(title: "Já juntaste muitas memórias hoje. Continua amanhã.", statusCode: StatusCodes.Status429TooManyRequests);
        }

        WallPhoto? stored = null;
        if (photo is not null)
        {
            if (photo.Length == 0 || photo.Length > ChorePhoto.MaxBytes)
            {
                return Invalid("photo", "A foto tem de ter no máximo 5 MB.");
            }

            var since = now.AddDays(-1);
            if (!isMemory && await db.WallPosts.CountAsync(
                    p => p.HouseholdId == householdId && p.AuthorUserId == userId && p.HasPhoto && !p.IsMemory && p.CreatedAt > since, ct)
                >= WallPost.MaxPhotosPerDay)
            {
                return Results.Problem(
                    title: "Já puseste muitas fotografias no mural hoje. Tenta amanhã.",
                    statusCode: StatusCodes.Status429TooManyRequests);
            }

            using var buffer = new MemoryStream();
            await photo.CopyToAsync(buffer, ct);
            var received = buffer.ToArray();
            if (ChorePhoto.DetectContentType(received) is not { } contentType
                || PhotoMetadata.Strip(received, contentType) is not { } data
                || PhotoMetadata.ReadSize(data, contentType) is not { Width: > 0, Height: > 0 } size)
            {
                return Invalid("photo", "Isto não parece uma foto (JPEG, PNG ou WebP).");
            }

            if (size.Width > PhotoMetadata.MaxSide || size.Height > PhotoMetadata.MaxSide)
            {
                return Invalid("photo", "A foto é grande demais (no máximo 4096 × 4096 píxeis).");
            }

            stored = new WallPhoto { ContentType = contentType, Data = data };
        }

        var post = new WallPost
        {
            Id = id ?? Guid.NewGuid(), HouseholdId = householdId, AuthorUserId = userId, Text = clean,
            HasPhoto = stored is not null, IsPinned = pinned == true && !isMemory, CreatedAt = now, UpdatedAt = now,
            IsMemory = isMemory, MemoryDate = happenedOn ?? (stored is null ? null : today),
        };
        db.WallPosts.Add(post);
        if (stored is not null)
        {
            stored.PostId = post.Id;
            db.WallPhotos.Add(stored);
        }

        if (await CreateOnce.SaveAsync(db, db.WallPosts.Include(p => p.Reactions), id, householdId, p => ToDto(p), ct) is { } raced)
        {
            return raced;
        }

        await notifier.WallChanged(householdId, ct);
        if (post.IsPinned)
        {
            await AnnounceAsync(db, notifications, post, userId, ct);
        }

        return Results.Created($"/api/households/{householdId}/wall/{post.Id}", ToDto(post));
    }

    private static async Task<IResult> Pin(
        Guid householdId, Guid postId, PinRequest request, ClaimsPrincipal principal, KubicoDbContext db,
        HouseholdAccess access, HouseholdNotifier notifier, NotificationService notifications, TimeProvider clock,
        CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var (_, error) = await access.RequireMemberAsync(userId, householdId, ct, role => role.CanManageContent());
        if (error is not null)
        {
            return error;
        }

        var post = await db.WallPosts.Include(p => p.Reactions)
            .SingleOrDefaultAsync(p => p.Id == postId && p.HouseholdId == householdId && !p.IsMemory, ct);
        if (post is null)
        {
            return Results.NotFound();
        }

        var announce = request.Pinned && !post.IsPinned;
        post.IsPinned = request.Pinned;
        post.UpdatedAt = clock.GetUtcNow();
        await db.SaveChangesAsync(ct);
        await notifier.WallChanged(householdId, ct);
        if (announce)
        {
            await AnnounceAsync(db, notifications, post, userId, ct);
        }

        return Results.Ok(ToDto(post));
    }

    private static async Task<IResult> React(
        Guid householdId, Guid postId, ReactionRequest request, ClaimsPrincipal principal, KubicoDbContext db,
        HouseholdAccess access, HouseholdNotifier notifier, TimeProvider clock, CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var (_, error) = await access.RequireMemberAsync(userId, householdId, ct);
        if (error is not null)
        {
            return error;
        }

        if (request.Emoji is { } emoji && !WallReaction.Allowed.Contains(emoji))
        {
            return Invalid("emoji", "Escolhe uma das reações da lista.");
        }

        var post = await db.WallPosts.Include(p => p.Reactions)
            .SingleOrDefaultAsync(p => p.Id == postId && p.HouseholdId == householdId, ct);
        if (post is null)
        {
            return Results.NotFound();
        }

        var mine = post.Reactions.SingleOrDefault(r => r.UserId == userId);
        if (request.Emoji is null)
        {
            if (mine is not null)
            {
                post.Reactions.Remove(mine);
            }
        }
        else if (mine is null)
        {
            var reaction = new WallReaction { PostId = post.Id, UserId = userId, Emoji = request.Emoji, CreatedAt = clock.GetUtcNow() };
            db.WallReactions.Add(reaction);
            post.Reactions.Add(reaction);
        }
        else
        {
            mine.Emoji = request.Emoji;
        }

        await db.SaveChangesAsync(ct);
        await notifier.WallChanged(householdId, ct);
        return Results.Ok(ToDto(post));
    }

    private static async Task<IResult> Delete(
        Guid householdId, Guid postId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HouseholdNotifier notifier, CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var (role, error) = await access.RequireMemberAsync(userId, householdId, ct);
        if (error is not null)
        {
            return error;
        }

        var post = await db.WallPosts.SingleOrDefaultAsync(p => p.Id == postId && p.HouseholdId == householdId, ct);
        if (post is null)
        {
            return Results.NotFound();
        }

        if (post.AuthorUserId != userId && !role!.Value.CanManageContent())
        {
            return Results.Problem(title: "Só podes apagar as tuas mensagens.", statusCode: StatusCodes.Status403Forbidden);
        }

        // A fotografia e as reações vão em cascata; os avisos de quem a recebeu como aviso fixado também saem.
        await db.Notifications.Where(n => n.HouseholdId == householdId && n.EntityId == postId).ExecuteDeleteAsync(ct);
        db.WallPosts.Remove(post);
        await db.SaveChangesAsync(ct);
        await notifier.WallChanged(householdId, ct);
        return Results.NoContent();
    }

    private static async Task<IResult> GetPhoto(
        Guid householdId, Guid postId, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        HttpContext http, CancellationToken ct)
    {
        var (_, error) = await access.RequireMemberAsync(principal.GetUserId(), householdId, ct);
        if (error is not null)
        {
            return error;
        }

        if (!await db.WallPosts.AnyAsync(p => p.Id == postId && p.HouseholdId == householdId && p.HasPhoto, ct))
        {
            return Results.NotFound();
        }

        // A fotografia de uma mensagem não muda: o id serve de ETag (e volta-se sempre a verificar quem pede).
        var etag = HttpCaching.ETagOf(postId);
        HttpCaching.PrivateWithETag(http, etag);
        if (HttpCaching.ClientHas(http, etag))
        {
            return Results.StatusCode(StatusCodes.Status304NotModified);
        }

        var photo = await db.WallPhotos.AsNoTracking().Where(p => p.PostId == postId)
            .Select(p => new { p.ContentType, p.Data }).SingleOrDefaultAsync(ct);
        return photo is null ? Results.NotFound() : Results.File(photo.Data, photo.ContentType);
    }

    /// <summary>Um aviso fixado chega a toda a casa (menos a quem o fixou).</summary>
    private static async Task AnnounceAsync(
        KubicoDbContext db, NotificationService notifications, WallPost post, Guid actorUserId, CancellationToken ct)
    {
        var members = await db.Memberships.AsNoTracking().Where(m => m.HouseholdId == post.HouseholdId)
            .Select(m => m.UserId).ToListAsync(ct);
        var author = await db.Users.AsNoTracking().Where(u => u.Id == post.AuthorUserId)
            .Select(u => u.DisplayName).SingleAsync(ct);
        var body = post.Text is { Length: > 140 } long_ ? long_[..140] + "…" : post.Text;
        await notifications.NotifyAsync(
            post.HouseholdId, members, actorUserId, NotificationKind.WallAnnouncement,
            $"Aviso no mural de {author}", body, post.Id, ct);
    }

    public static WallPostDto ToDto(WallPost p) => new(
        p.Id, p.AuthorUserId, p.Text, p.HasPhoto, p.IsPinned, p.CreatedAt,
        [.. p.Reactions.OrderBy(r => r.CreatedAt).Select(r => new WallReactionDto(r.UserId, r.Emoji))], p.MemoryDate, p.IsMemory);

    private static IResult Invalid(string field, string message) =>
        Results.ValidationProblem(new Dictionary<string, string[]> { [field] = [message] });
}
