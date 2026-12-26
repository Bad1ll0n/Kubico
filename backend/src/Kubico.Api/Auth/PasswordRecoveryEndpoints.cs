using System.ComponentModel.DataAnnotations;
using System.Security.Cryptography;
using System.Text;
using Kubico.Api.Common;
using Kubico.Domain.Users;
using Kubico.Infrastructure.Persistence;
using Microsoft.AspNetCore.Identity;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Options;

namespace Kubico.Api.Auth;

public record ForgotPasswordRequest([property: Required, EmailAddress, StringLength(256)] string Email);

public record ResetPasswordRequest(
    [property: Required, EmailAddress, StringLength(256)] string Email,
    [property: Required, StringLength(20)] string Code,
    [property: Required, StringLength(128, MinimumLength = 8)] string NewPassword);

/// <summary>
/// "Esqueci-me da palavra-passe": <c>POST /auth/password/forgot</c> manda um código de 8 algarismos para o email da
/// conta (a resposta é sempre a mesma, haja ou não conta), e <c>POST /auth/password/reset</c> troca o código por uma
/// palavra-passe nova, termina todas as sessões e avisa por email. A verificação em dois passos continua a pedir-se ao
/// entrar. Os perfis de criança não têm email: o PIN muda-o um adulto.
/// </summary>
public static class PasswordRecoveryEndpoints
{
    public const string WrongCode = "O código não é válido ou já expirou. Pede um novo.";
    public const string Unavailable = "A recuperação por email ainda não está ligada neste servidor. Fala com quem gere o Kubico.";

    public static RouteGroupBuilder MapPasswordRecoveryEndpoints(this RouteGroupBuilder api)
    {
        var group = api.MapGroup("/auth/password").WithTags("Auth");

        group.MapPost("/forgot", async (
            ForgotPasswordRequest request,
            KubicoDbContext db,
            EmailOutbox outbox,
            IOptions<EmailOptions> email,
            TimeProvider clock,
            CancellationToken ct) =>
        {
            if (!email.Value.Enabled)
            {
                return Results.Problem(title: Unavailable, statusCode: StatusCodes.Status503ServiceUnavailable);
            }

            var address = request.Email.Trim().ToLowerInvariant();
            var now = clock.GetUtcNow();
            var user = await db.Users.SingleOrDefaultAsync(u => u.Email == address, ct);
            if (user is not null
                && await db.PasswordResets.CountAsync(r => r.UserId == user.Id && r.CreatedAt > now.AddHours(-1), ct) < PasswordReset.PerHour)
            {
                var code = RandomNumberGenerator.GetInt32(0, 100_000_000).ToString("D8");
                var reset = new PasswordReset { UserId = user.Id, CodeHash = "", CreatedAt = now, ExpiresAt = now + PasswordReset.Lifetime };
                reset.CodeHash = Hash(reset.Id, code);
                db.PasswordResets.Add(reset);

                // A conta faz de cadeado: dois pedidos ao mesmo tempo não passam o limite por hora.
                db.Touch(user);
                try
                {
                    await db.SaveChangesAsync(ct);
                    var language = Texts.Normalize(user.Language);
                    outbox.Enqueue(new EmailMessage(
                        address,
                        Texts.Translate("Recuperar a palavra-passe do Kubico", language),
                        Texts.Format(language, CodeEmail, user.DisplayName, code, (int)PasswordReset.Lifetime.TotalMinutes)));
                }
                catch (DbUpdateConcurrencyException)
                {
                    // O outro pedido já mandou um código; a resposta é a mesma (não diz que a conta existe).
                }
            }

            return Results.Accepted();
        }).RequireRateLimiting(RateLimits.Recovery);

        group.MapPost("/reset", async (
            ResetPasswordRequest request,
            HttpContext http,
            KubicoDbContext db,
            IPasswordHasher<User> hasher,
            SessionService sessions,
            LoginThrottle throttle,
            EmailOutbox outbox,
            TimeProvider clock,
            CancellationToken ct) =>
        {
            var address = request.Email.Trim().ToLowerInvariant();
            var now = clock.GetUtcNow();

            // Antes de gastar o código: quem escolhe uma fácil tenta outra com o mesmo.
            if (PasswordRules.Check(request.NewPassword, address, null, nameof(request.NewPassword)) is { } easy)
            {
                return easy;
            }

            var reset = await db.PasswordResets.AsNoTracking()
                .Where(r => r.User.Email == address && r.UsedAt == null && r.ExpiresAt > now)
                .OrderByDescending(r => r.CreatedAt)
                .FirstOrDefaultAsync(ct);

            // Cada tentativa reserva-se antes de comparar: pedidos em paralelo não passam das 5.
            if (reset is null
                || await db.PasswordResets
                    .Where(r => r.Id == reset.Id && r.UsedAt == null && r.Attempts < PasswordReset.MaxAttempts)
                    .ExecuteUpdateAsync(s => s.SetProperty(r => r.Attempts, r => r.Attempts + 1), ct) == 0
                || !CryptographicOperations.FixedTimeEquals(
                    Encoding.ASCII.GetBytes(Hash(reset.Id, request.Code.Trim())), Encoding.ASCII.GetBytes(reset.CodeHash))
                || await db.PasswordResets
                    .Where(r => r.Id == reset.Id && r.UsedAt == null)
                    .ExecuteUpdateAsync(s => s.SetProperty(r => r.UsedAt, now), ct) == 0)
            {
                return Results.Problem(title: WrongCode, statusCode: StatusCodes.Status400BadRequest);
            }

            var user = await db.Users.SingleAsync(u => u.Id == reset.UserId, ct);
            user.PasswordHash = hasher.HashPassword(user, request.NewPassword);
            await db.SaveChangesAsync(ct);
            await db.PasswordResets.Where(r => r.UserId == user.Id && r.Id != reset.Id).ExecuteDeleteAsync(ct);
            await sessions.SignOutEverywhereAsync(user.Id, ct, resetCalendarFeeds: false);
            throttle.Succeeded(AuthEndpoints.ThrottleKey(address, http));

            var language = Texts.Normalize(user.Language);
            outbox.Enqueue(new EmailMessage(
                address,
                Texts.Translate("A tua palavra-passe do Kubico mudou", language),
                Texts.Format(language, ChangedEmail, user.DisplayName)));
            return Results.NoContent();
        }).RequireRateLimiting(RateLimits.Recovery);

        return api;
    }

    public const string CodeEmail =
        "Olá, {0}!\n\nO teu código para escolher uma palavra-passe nova no Kubico é:\n\n{1}\n\n" +
        "Serve uma só vez, durante {2} minutos. Se não foste tu a pedir, ignora este email: a tua palavra-passe continua a mesma.\n\nKubico";

    public const string ChangedEmail =
        "Olá, {0}!\n\nA palavra-passe da tua conta Kubico acabou de mudar, e terminámos a sessão em todos os aparelhos.\n\n" +
        "Se não foste tu, pede já um código novo em «Esqueceste-te da palavra-passe?» e escolhe outra.\n\nKubico";

    private static string Hash(Guid id, string code) =>
        Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes($"{id:N}:{code}")));
}
