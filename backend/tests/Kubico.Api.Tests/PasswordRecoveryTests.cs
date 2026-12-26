using System.Net;
using System.Net.Http.Json;
using System.Text.RegularExpressions;
using Kubico.Api.Auth;
using Kubico.Domain.Users;
using Microsoft.AspNetCore.Mvc;

namespace Kubico.Api.Tests;

/// <summary>"Esqueci-me da palavra-passe": um código por email, que serve uma vez e termina as sessões.</summary>
public partial class PasswordRecoveryTests(KubicoApiFactory factory) : IClassFixture<KubicoApiFactory>
{
    private const string Password = "palavra-passe-segura";

    [Fact]
    public async Task The_code_from_the_email_sets_a_new_password_once_and_ends_every_session()
    {
        var email = $"{Guid.NewGuid():N}@kubico.test";
        var (_, auth) = await factory.CreateUserAsync("Mãe", email);
        var anonymous = factory.CreateClient();

        var asked = await anonymous.PostAsJsonAsync("/api/auth/password/forgot", new ForgotPasswordRequest($"  {email.ToUpperInvariant()} "), TestJson.Options);
        var code = CodeIn(await factory.Emails.WaitForAsync(email));

        var tooShort = await Reset(anonymous, email, code, "curta");
        var wrong = await Reset(anonymous, email, code == "00000000" ? "11111111" : "00000000", "nova-palavra-passe");
        var reset = await Reset(anonymous, email, code, "nova-palavra-passe");
        var again = await Reset(anonymous, email, code, "outra-palavra-passe");
        var changed = await factory.Emails.WaitForAsync(email, 2);

        var oldPassword = await Login(anonymous, email, Password);
        var newPassword = await Login(anonymous, email, "nova-palavra-passe");
        var oldSession = await anonymous.PostAsJsonAsync("/api/auth/refresh", new RefreshRequest(auth.RefreshToken), TestJson.Options);

        Assert.Equal(HttpStatusCode.Accepted, asked.StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, tooShort.StatusCode);
        Assert.Equal(PasswordRecoveryEndpoints.WrongCode, (await wrong.Content.ReadFromJsonAsync<ProblemDetails>())!.Title);
        Assert.Equal(HttpStatusCode.NoContent, reset.StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, again.StatusCode);
        Assert.Contains("acabou de mudar", changed.Body);
        Assert.Equal(HttpStatusCode.Unauthorized, oldPassword.StatusCode);
        Assert.Equal(HttpStatusCode.OK, newPassword.StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, oldSession.StatusCode);
    }

    [Fact]
    public async Task Nobody_learns_who_has_an_account_and_a_code_stops_after_five_wrong_tries()
    {
        var email = $"{Guid.NewGuid():N}@kubico.test";
        await factory.CreateUserAsync("Pai", email);
        var anonymous = factory.CreateClient();

        var unknown = await anonymous.PostAsJsonAsync("/api/auth/password/forgot", new ForgotPasswordRequest($"ninguem-{Guid.NewGuid():N}@kubico.test"), TestJson.Options);
        await anonymous.PostAsJsonAsync("/api/auth/password/forgot", new ForgotPasswordRequest(email), TestJson.Options);
        var code = CodeIn(await factory.Emails.WaitForAsync(email));
        var wrong = code == "00000000" ? "11111111" : "00000000";
        var tries = new List<HttpStatusCode>();
        for (var i = 0; i < PasswordReset.MaxAttempts; i++)
        {
            tries.Add((await Reset(anonymous, email, wrong, "nova-palavra-passe")).StatusCode);
        }

        var rightButTooLate = await Reset(anonymous, email, code, "nova-palavra-passe");

        Assert.Equal(HttpStatusCode.Accepted, unknown.StatusCode);
        Assert.All(tries, s => Assert.Equal(HttpStatusCode.BadRequest, s));
        Assert.Equal(HttpStatusCode.BadRequest, rightButTooLate.StatusCode);
    }

    [Fact]
    public async Task At_most_three_codes_an_hour_go_out_and_parallel_requests_do_not_pass_the_limit()
    {
        var email = $"{Guid.NewGuid():N}@kubico.test";
        await factory.CreateUserAsync("Avó", email);
        var anonymous = factory.CreateClient();

        var answers = await Task.WhenAll(Enumerable.Range(0, 6).Select(_ =>
            anonymous.PostAsJsonAsync("/api/auth/password/forgot", new ForgotPasswordRequest(email), TestJson.Options)));
        await factory.Emails.WaitForAsync(email);
        await Task.Delay(300);

        Assert.All(answers, a => Assert.Equal(HttpStatusCode.Accepted, a.StatusCode));
        Assert.InRange(factory.Emails.Sent.Count(m => m.To == email), 1, PasswordReset.PerHour);
    }

    [Fact]
    public async Task The_email_goes_in_the_persons_language_and_a_server_without_email_says_so()
    {
        var email = $"{Guid.NewGuid():N}@kubico.test";
        var (client, _) = await factory.CreateUserAsync("Kate", email);
        (await client.PutAsJsonAsync("/api/account/language", new { language = "en" }, TestJson.Options)).EnsureSuccessStatusCode();

        await factory.CreateClient().PostAsJsonAsync("/api/auth/password/forgot", new ForgotPasswordRequest(email), TestJson.Options);
        var sent = await factory.Emails.WaitForAsync(email);

        using var withoutEmail = factory.WithWebHostBuilder(b => b.UseSetting("Email:Smtp:Host", ""));
        var off = withoutEmail.CreateClient();
        off.DefaultRequestHeaders.AcceptLanguage.ParseAdd("en");
        var unavailable = await off.PostAsJsonAsync("/api/auth/password/forgot", new ForgotPasswordRequest(email), TestJson.Options);

        Assert.Equal("Recover your Kubico password", sent.Subject);
        Assert.StartsWith("Hi Kate!", sent.Body);
        Assert.Equal(HttpStatusCode.ServiceUnavailable, unavailable.StatusCode);
        Assert.StartsWith("Email recovery isn't set up", (await unavailable.Content.ReadFromJsonAsync<ProblemDetails>())!.Title);
    }

    private static string CodeIn(Kubico.Api.Common.EmailMessage email) => EightDigits().Match(email.Body).Value;

    private static Task<HttpResponseMessage> Reset(HttpClient client, string email, string code, string password) =>
        client.PostAsJsonAsync("/api/auth/password/reset", new ResetPasswordRequest(email, code, password), TestJson.Options);

    private static Task<HttpResponseMessage> Login(HttpClient client, string email, string password) =>
        client.PostAsJsonAsync("/api/auth/login", new LoginRequest(email, password), TestJson.Options);

    [GeneratedRegex(@"\b\d{8}\b")]
    private static partial Regex EightDigits();
}
