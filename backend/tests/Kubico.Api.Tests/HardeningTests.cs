using System.Net;
using System.Net.Http.Json;
using System.Text;
using Kubico.Api.Auth;
using Kubico.Api.Common;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.AspNetCore.Routing;
using Microsoft.Extensions.DependencyInjection;

namespace Kubico.Api.Tests;

/// <summary>
/// As portas da API, todas: os endpoints leem-se do próprio servidor, por isso um novo que se esqueça de pedir a sessão
/// ou de confirmar a casa falha aqui sem ninguém ter de escrever um teste para ele.
/// </summary>
public sealed class HardeningTests : IDisposable
{
    private readonly KubicoApiFactory _factory = new();

    /// <summary>O que se abre sem sessão, de propósito. Juntar aqui é uma decisão.</summary>
    private static readonly string[] Open =
    [
        "/api/auth/register", "/api/auth/login", "/api/auth/login/2fa", "/api/auth/refresh", "/api/auth/logout",
        "/api/auth/password/forgot", "/api/auth/password/reset", "/api/auth/child/profiles", "/api/auth/child/login",
        "/api/calendar-feeds/{token}.ics", "/api/calendar-sync/callback/", "/api/email/unsubscribe",
    ];

    [Fact]
    public async Task Without_a_session_only_the_known_doors_open()
    {
        var client = _factory.CreateClient();
        var wrong = new List<string>();
        foreach (var (method, route) in Endpoints())
        {
            if (Open.Any(o => route == o || (o.EndsWith('/') && route.StartsWith(o, StringComparison.Ordinal))))
            {
                continue;
            }

            var status = await SendAsync(client, method, route, Guid.NewGuid());
            if (status != HttpStatusCode.Unauthorized)
            {
                wrong.Add($"{method} {route}: {(int)status}");
            }
        }

        Assert.Empty(wrong);
    }

    [Fact]
    public async Task Someone_from_another_family_gets_nothing_from_any_household_endpoint()
    {
        var (owner, _) = await _factory.CreateUserAsync("Dona");
        var household = (await (await owner.PostAsJsonAsync("/api/households", new { name = "Casa da Dona" })).Content.ReadFromJsonAsync<Created>())!;
        var (stranger, _) = await _factory.CreateUserAsync("Estranho");
        (await stranger.PostAsJsonAsync("/api/households", new { name = "Outra casa" })).EnsureSuccessStatusCode();

        var wrong = new List<string>();
        var checkedCount = 0;
        foreach (var (method, route) in Endpoints().Where(e => e.Route.Contains("{householdId", StringComparison.Ordinal)))
        {
            checkedCount++;
            var status = await SendAsync(stranger, method, route, household.Id);

            // Um pedido com corpo pode ser recusado pela validação antes de chegar à casa (400); o resto é sempre 404.
            var hasBody = method is "POST" or "PUT" or "PATCH";
            if (status != HttpStatusCode.NotFound && !(hasBody && status == HttpStatusCode.BadRequest))
            {
                wrong.Add($"{method} {route}: {(int)status}");
            }
        }

        Assert.Empty(wrong);
        Assert.True(checkedCount > 100, $"Só se viram {checkedCount} endpoints.");
    }

    [Theory]
    [InlineData("12345678")]
    [InlineData("password")]
    [InlineData("Password123!")]
    [InlineData("Benfica1904")]
    [InlineData("aaaaaaaaaa")]
    [InlineData("qwertyuiop")]
    [InlineData("facil.pass")]
    [InlineData("Rita Lopes 1")]
    public async Task Easy_passwords_are_refused(string password)
    {
        var response = await _factory.CreateClient().PostAsJsonAsync(
            "/api/auth/register", new RegisterRequest("facil.pass@kubico.test", password, "Rita Lopes"));

        Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);
        Assert.Contains(PasswordRules.TooEasy, System.Text.RegularExpressions.Regex.Unescape(await response.Content.ReadAsStringAsync()));
    }

    [Theory]
    [InlineData("gato lua janela pão")]
    [InlineData("k7#mQ2xv")]
    [InlineData("casa-azul-no-monte")]
    public void Good_passwords_are_accepted(string password) =>
        Assert.False(PasswordRules.IsTooEasy(password, "rita@kubico.test", "Rita Lopes"));

    [Fact]
    public async Task A_huge_email_is_refused_before_it_is_remembered()
    {
        var response = await _factory.CreateClient().PostAsJsonAsync(
            "/api/auth/login", new LoginRequest(new string('a', 5000) + "@kubico.test", "x"));

        Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);
    }

    [Fact]
    public void Limits_count_the_whole_ipv6_network()
    {
        Assert.Equal(ClientAddress.Of(IPAddress.Parse("2001:db8:1:2::1")), ClientAddress.Of(IPAddress.Parse("2001:db8:1:2:ffff::9")));
        Assert.NotEqual(ClientAddress.Of(IPAddress.Parse("2001:db8:1:2::1")), ClientAddress.Of(IPAddress.Parse("2001:db8:1:3::1")));
        Assert.Equal("203.0.113.9", ClientAddress.Of(IPAddress.Parse("::ffff:203.0.113.9")));
    }

    [Fact]
    public async Task One_person_flooding_the_api_waits_and_the_others_do_not()
    {
        using var app = _factory.WithWebHostBuilder(b =>
            b.UseSetting("RateLimiting:Enabled", "true").UseSetting("RateLimiting:TotalPerMinute", "20"));
        var (first, _) = await _factory.CreateUserAsync("Apressado");
        var (second, _) = await _factory.CreateUserAsync("Calma");
        var flooding = app.CreateClient();
        flooding.DefaultRequestHeaders.Authorization = first.DefaultRequestHeaders.Authorization;
        var calm = app.CreateClient();
        calm.DefaultRequestHeaders.Authorization = second.DefaultRequestHeaders.Authorization;

        var statuses = new List<HttpStatusCode>();
        for (var i = 0; i < 45; i++)
        {
            statuses.Add((await flooding.GetAsync("/api/me")).StatusCode);
        }

        // 45 pedidos passam sempre do limite de 20, mesmo que o minuto mude a meio.
        Assert.Contains(HttpStatusCode.TooManyRequests, statuses);
        Assert.Equal(HttpStatusCode.OK, (await calm.GetAsync("/api/me")).StatusCode);
    }

    private sealed record Created(Guid Id);

    private IEnumerable<(string Method, string Route)> Endpoints() =>
        _factory.Services.GetServices<EndpointDataSource>().SelectMany(s => s.Endpoints).OfType<RouteEndpoint>()
            .Select(e => (Route: "/" + e.RoutePattern.RawText!.Trim('/'), Methods: e.Metadata.GetMetadata<HttpMethodMetadata>()?.HttpMethods))
            .Where(e => e.Route.StartsWith("/api/", StringComparison.Ordinal) && e.Methods is not null)
            .SelectMany(e => e.Methods!.Select(m => (m, e.Route)))
            .Distinct();

    private static async Task<HttpStatusCode> SendAsync(HttpClient client, string method, string route, Guid householdId)
    {
        var path = System.Text.RegularExpressions.Regex.Replace(route, @"\{([^}:]+)(:[^}]*)?\}", m => m.Groups[1].Value switch
        {
            "householdId" => householdId.ToString(),
            "date" => "2026-11-04",
            _ when m.Groups[2].Value.Contains("guid", StringComparison.Ordinal) => Guid.NewGuid().ToString(),
            _ => "1",
        });
        var hasBody = method is "POST" or "PUT" or "PATCH";
        var status = await TryAsync(hasBody ? new StringContent("{}", Encoding.UTF8, "application/json") : null);

        // As fotografias e os ficheiros vêm em multipart: a rota só se escolhe com esse tipo.
        return status == HttpStatusCode.UnsupportedMediaType
            ? await TryAsync(new MultipartFormDataContent
            {
                { new ByteArrayContent([1, 2, 3]), "photo", "f.jpg" },
                { new ByteArrayContent([1, 2, 3]), "file", "f.pdf" },
                { new StringContent(Guid.NewGuid().ToString()), "ownerId" },
            })
            : status;

        async Task<HttpStatusCode> TryAsync(HttpContent? content)
        {
            using var request = new HttpRequestMessage(new HttpMethod(method), path) { Content = content };
            using var response = await client.SendAsync(request);
            return response.StatusCode;
        }
    }

    public void Dispose() => _factory.Dispose();
}
