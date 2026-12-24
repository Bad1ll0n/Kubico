using System.Security.Claims;
using Kubico.Api.Common;
using Kubico.Domain.Users;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Options;

namespace Kubico.Api.Notifications;

/// <summary>
/// O resumo semanal por email: pedir um exemplo e deixar de o receber a partir da ligação que vai em cada email (sem
/// sessão; liga-se nas preferências dos avisos).
/// </summary>
public static class WeeklyEmailEndpoints
{
    public static RouteGroupBuilder MapWeeklyEmailEndpoints(this RouteGroupBuilder api)
    {
        api.MapPost("/notifications/weekly-email/example", SendExample).WithTags("Notifications").RequireAuthorization();

        // Abrir a ligação só pergunta: há programas de email que abrem todas para as verificar. O POST é o botão da página
        // e o "anular subscrição" do próprio programa de email (RFC 8058).
        api.MapGet("/email/unsubscribe", AskToUnsubscribe).WithTags("Notifications").AllowAnonymous();
        api.MapPost("/email/unsubscribe", Unsubscribe).WithTags("Notifications").AllowAnonymous().DisableAntiforgery();
        return api;
    }

    private static async Task<IResult> SendExample(
        ClaimsPrincipal principal, HttpRequest request, KubicoDbContext db, WeeklyEmailService weekly, IOptions<EmailOptions> email,
        IConfiguration configuration, ILogger<WeeklyEmailService> logger, CancellationToken ct)
    {
        var userId = principal.GetUserId();
        if (!email.Value.Enabled)
        {
            return Results.Problem(title: "O email ainda não está ligado neste servidor.", statusCode: StatusCodes.Status503ServiceUnavailable);
        }

        if (!await db.Users.AnyAsync(u => u.Id == userId && u.Email != null, ct))
        {
            return Results.Problem(title: "Este perfil não tem email.", statusCode: StatusCodes.Status403Forbidden);
        }

        try
        {
            return await weekly.SendExampleAsync(userId, PublicUrls.BaseUrl(request, configuration), ct)
                ? Results.NoContent()
                : Results.Problem(title: "Já pediste vários exemplos hoje. Tenta amanhã.", statusCode: StatusCodes.Status429TooManyRequests);
        }
        catch (Exception e) when (e is System.Net.Mail.SmtpException or EmailRejectedException or TimeoutException)
        {
            logger.LogError("Um exemplo do resumo semanal não saiu: {Error}", e.GetType().Name);
            return Results.Problem(title: "O email não saiu. Tenta outra vez mais tarde.", statusCode: StatusCodes.Status502BadGateway);
        }
    }

    private static async Task<IResult> AskToUnsubscribe(
        string? token, HttpContext http, KubicoDbContext db, WeeklyEmailService weekly, CancellationToken ct)
    {
        if (await FindAsync(token, db, weekly, ct) is not { } user)
        {
            return Invalid(http);
        }

        var language = Texts.Normalize(user.Language);
        var button = $"""
            <form method="post">
            <button type="submit" value="connect">{WebPage.Html(Texts.Translate("Deixar de receber", language))}</button>
            </form>
            """;
        return WebPage.Show(language, "Deixar de receber o resumo semanal?",
            "Os outros avisos do Kubico ficam como estão. Podes voltar a ligá-lo nas preferências dos avisos.", 200, button);
    }

    private static async Task<IResult> Unsubscribe(
        string? token, HttpContext http, KubicoDbContext db, WeeklyEmailService weekly, CancellationToken ct)
    {
        if (await FindAsync(token, db, weekly, ct) is not { } user)
        {
            return Invalid(http);
        }

        await db.NotificationPreferences.Where(p => p.UserId == user.Id).ExecuteUpdateAsync(s => s.SetProperty(p => p.WeeklyEmail, false), ct);
        return WebPage.Show(Texts.Normalize(user.Language), "Já não recebes o resumo semanal",
            "Podes voltar a ligá-lo quando quiseres, nas preferências dos avisos do Kubico.", 200);
    }

    private static async Task<User?> FindAsync(string? token, KubicoDbContext db, WeeklyEmailService weekly, CancellationToken ct) =>
        weekly.ReadUnsubscribeToken(token) is { } id ? await db.Users.AsNoTracking().SingleOrDefaultAsync(u => u.Id == id, ct) : null;

    private static IResult Invalid(HttpContext http) => WebPage.Show(Texts.LanguageOf(http), "Pedido inválido",
        "Esta ligação não é válida. Podes desligar o resumo semanal nas preferências dos avisos do Kubico.", 400);
}
