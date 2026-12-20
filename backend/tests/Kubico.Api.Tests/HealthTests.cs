using System.Net;
using System.Net.Http.Json;
using Microsoft.Extensions.DependencyInjection;

namespace Kubico.Api.Tests;

/// <summary>"Vivo" e "pronto" para o Docker e para um orquestrador (OPS-02, OPS-13).</summary>
public class HealthTests(KubicoApiFactory factory) : IClassFixture<KubicoApiFactory>
{
    [Theory]
    [InlineData("/health/live")]
    [InlineData("/health/ready")]
    [InlineData("/health")]
    public async Task The_health_endpoints_answer_without_signing_in(string path)
    {
        var response = await factory.CreateClient().GetAsync(path);

        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        Assert.Equal("Healthy", await response.Content.ReadAsStringAsync());
    }
}

/// <summary>O dia na casa, para a app (QA-11).</summary>
public class HouseholdOffsetTests(KubicoApiFactory factory) : IClassFixture<KubicoApiFactory>
{
    [Fact]
    public async Task The_household_says_its_current_offset_from_utc()
    {
        var (admin, _, household) = await Fase1.HouseholdAsync(factory);

        var dto = await admin.GetFromJsonAsync<Kubico.Api.Households.HouseholdDto>($"/api/households/{household}", TestJson.Options);
        var lisbon = TimeZoneInfo.FindSystemTimeZoneById("Europe/Lisbon").GetUtcOffset(factory.Clock.GetUtcNow());

        Assert.Equal((int)lisbon.TotalMinutes, dto!.UtcOffsetMinutes);
    }
}

/// <summary>Quem vigia de fora sabe quando um trabalho de fundo deixa de correr bem (QO-08).</summary>
public sealed class WorkerHealthTests : IDisposable
{
    private readonly KubicoApiFactory _factory = new();

    public void Dispose() => _factory.Dispose();

    [Fact]
    public async Task A_worker_that_stops_or_keeps_failing_turns_the_workers_check_red_without_taking_the_api_down()
    {
        var health = _factory.Services.GetRequiredService<Kubico.Api.Common.WorkerHealth>();
        var client = _factory.CreateClient();
        health.Expect(Kubico.Api.Common.WorkerHealth.Reminders, TimeSpan.FromMinutes(1));
        health.Expect(Kubico.Api.Common.WorkerHealth.Maintenance, TimeSpan.FromHours(24));
        var start = _factory.Clock.GetUtcNow();

        // Três voltas falhadas, com margem: ainda não.
        _factory.Clock.SetUtcNow(start.AddMinutes(4));
        health.Failed(Kubico.Api.Common.WorkerHealth.Reminders);
        var fine = await client.GetAsync("/health/workers");

        _factory.Clock.SetUtcNow(start.AddMinutes(6));
        health.Failed(Kubico.Api.Common.WorkerHealth.Reminders);
        var stalled = await client.GetAsync("/health/workers");
        var ready = await client.GetAsync("/health/ready");

        health.Succeeded(Kubico.Api.Common.WorkerHealth.Reminders);
        var back = await client.GetAsync("/health/workers");

        Assert.Equal((HttpStatusCode.OK, "Healthy"), (fine.StatusCode, await fine.Content.ReadAsStringAsync()));
        Assert.Equal(HttpStatusCode.ServiceUnavailable, stalled.StatusCode);
        Assert.Equal($"Unhealthy\nLembretes parado desde {start:yyyy-MM-dd HH:mm}Z", await stalled.Content.ReadAsStringAsync());
        Assert.Equal(HttpStatusCode.OK, ready.StatusCode);
        Assert.Equal(HttpStatusCode.OK, back.StatusCode);
    }
}
