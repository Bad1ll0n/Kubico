using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using Kubico.Api.Households;
using Kubico.Api.Meters;
using Kubico.Api.Notifications;
using Kubico.Domain.Households;
using Kubico.Domain.Meters;
using Kubico.Domain.Notifications;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;

namespace Kubico.Api.Tests;

/// <summary>Os contadores: quem vê e muda, as leituras que não podem descer e o Hoje.</summary>
public class MeterTests(KubicoApiFactory factory) : IClassFixture<KubicoApiFactory>
{
    private static async Task<List<MeterDto>> Meters(HttpClient client, Guid household) =>
        (await client.GetFromJsonAsync<List<MeterDto>>($"/api/households/{household}/meters", TestJson.Options))!;

    private static async Task<JsonElement> Today(HttpClient client, Guid household) =>
        JsonDocument.Parse(await client.GetStringAsync($"/api/households/{household}/today")).RootElement.GetProperty("meters");

    private static async Task<HttpStatusCode> Post(HttpClient client, string url, object body) =>
        (await client.PostAsJsonAsync(url, body, TestJson.Options)).StatusCode;

    private static async Task<HttpStatusCode> Put(HttpClient client, string url, object body) =>
        (await client.PutAsJsonAsync(url, body, TestJson.Options)).StatusCode;

    [Fact]
    public async Task Who_sees_expenses_sees_meters_and_other_households_see_nothing()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var (child, _, _) = await Fase1.ChildProfileAsync(factory, mum, household, "Rita");
        var (guest, guestId) = await Fase1.MemberAsync(factory, mum, household, "Avó", HouseholdRole.Guest);
        var url = $"/api/households/{household}/meters";
        var id = Guid.NewGuid();
        var water = new MeterRequest(id, " Água ", MeterKind.Water, 1, 15000, "CUI 1", "210000000", null, factory.Today);

        Assert.Equal(HttpStatusCode.Forbidden, await Post(child, url, water));
        Assert.Equal(HttpStatusCode.Forbidden, (await child.GetAsync(url)).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await guest.GetAsync(url)).StatusCode);
        Assert.Equal(HttpStatusCode.Created, await Post(mum, url, water));
        Assert.Equal(HttpStatusCode.OK, await Post(mum, url, water));
        Assert.Equal(HttpStatusCode.BadRequest, await Post(mum, url, water with { Id = null, Name = " " }));
        Assert.Equal(HttpStatusCode.BadRequest, await Post(mum, url, water with { Id = null, Registers = 3 }));
        Assert.Equal(HttpStatusCode.BadRequest, await Post(mum, url, water with { Id = null, NextDue = factory.Today.AddYears(-3) }));
        Assert.Equal("Água", Assert.Single(await Meters(mum, household)).Name);

        Assert.Equal(1, (await Today(mum, household)).GetArrayLength());
        Assert.Equal(JsonValueKind.Null, (await Today(child, household)).ValueKind);
        Assert.Equal(JsonValueKind.Null, (await Today(guest, household)).ValueKind);

        Assert.Equal(SearchKind.Meter, Assert.Single(await Search(mum)).Kind);
        Assert.Empty(await Search(child));

        async Task<IReadOnlyList<SearchHitDto>> Search(HttpClient client) =>
            (await (await client.PostAsJsonAsync($"/api/households/{household}/search", new SearchRequest("agua")))
                .Content.ReadFromJsonAsync<SearchDto>(TestJson.Options))!.Hits;

        // Com a área aberta, quem a usa escreve leituras mas só apaga as suas.
        await Fase1.OpenExpensesToGuestsAsync(mum, household);
        var readings = $"{url}/{id}/readings";
        var mine = Guid.NewGuid();
        Assert.Equal(HttpStatusCode.Created, await Post(mum, readings, new ReadingRequest(mine, factory.Today.AddDays(-30), [100])));
        Assert.Equal(HttpStatusCode.Forbidden, (await guest.DeleteAsync($"{readings}/{mine}")).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await guest.DeleteAsync($"{url}/{id}")).StatusCode);
        Assert.Equal(HttpStatusCode.Created, await Post(guest, readings, new ReadingRequest(null, factory.Today, [112])));
        var last = Assert.Single(await Meters(guest, household)).Readings[0];
        Assert.Equal(guestId, last.CreatedByUserId);
        Assert.Equal(0, (await Today(mum, household)).GetArrayLength());
        Assert.Equal(HttpStatusCode.NoContent, (await guest.DeleteAsync($"{readings}/{last.Id}")).StatusCode);

        var (other, _, otherHousehold) = await Fase1.HouseholdAsync(factory);
        var otherUrl = $"/api/households/{otherHousehold}/meters";
        Assert.Equal(HttpStatusCode.NotFound, (await other.GetAsync(url)).StatusCode);
        Assert.Empty(await Meters(other, otherHousehold));
        Assert.Equal(HttpStatusCode.NotFound, await Put(other, $"{otherUrl}/{id}", water));
        Assert.Equal(HttpStatusCode.NotFound, await Post(other, $"{otherUrl}/{id}/readings", new ReadingRequest(null, factory.Today, [1])));
        Assert.Equal(HttpStatusCode.NotFound, (await other.DeleteAsync($"{otherUrl}/{id}/readings/{mine}")).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await other.DeleteAsync($"{otherUrl}/{id}")).StatusCode);
        Assert.Equal(HttpStatusCode.Conflict, await Post(other, otherUrl, water));

        Assert.Equal(HttpStatusCode.NoContent, (await mum.DeleteAsync($"{url}/{id}")).StatusCode);
        Assert.Empty(await Meters(mum, household));
    }

    [Fact]
    public async Task Readings_never_go_down_unless_the_meter_was_replaced()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var url = $"/api/households/{household}/meters";
        var id = Guid.NewGuid();
        Assert.Equal(HttpStatusCode.Created, await Post(mum, url, new MeterRequest(id, "Luz", MeterKind.Electricity, 2, 2000)));
        var readings = $"{url}/{id}/readings";
        var today = factory.Today;

        var first = new ReadingRequest(Guid.NewGuid(), today.AddDays(-60), [1000, 500]);
        Assert.Equal(HttpStatusCode.Created, await Post(mum, readings, first));
        Assert.Equal(HttpStatusCode.OK, await Post(mum, readings, first));
        Assert.Equal(HttpStatusCode.Created, await Post(mum, readings, new ReadingRequest(null, today.AddDays(-30), [1100, 550])));
        Assert.Equal(HttpStatusCode.Conflict, await Post(mum, readings, new ReadingRequest(null, today.AddDays(-30), [1100, 550])));
        Assert.Equal("reading-lower", await Code(new(null, today, [1200, 540])));
        Assert.Equal("reading-higher", await Code(new(null, today.AddDays(-40), [1101, 520])));
        Assert.Equal(HttpStatusCode.BadRequest, await Post(mum, readings, new ReadingRequest(null, today, [1200])));
        Assert.Equal(HttpStatusCode.BadRequest, await Post(mum, readings, new ReadingRequest(null, today, [1200, -1])));
        Assert.Equal(HttpStatusCode.BadRequest, await Post(mum, readings, new ReadingRequest(null, today.AddDays(1), [1200, 600])));
        Assert.Equal(HttpStatusCode.BadRequest, await Post(mum, readings, new { date = today }));

        // Um contador novo começa do zero, e o que se gastou até lá não se inventa.
        Assert.Equal(HttpStatusCode.Created, await Post(mum, readings, new ReadingRequest(null, today.AddDays(-20), [0, 0], IsNewMeter: true)));
        Assert.Equal(HttpStatusCode.Created, await Post(mum, readings, new ReadingRequest(null, today, [30, 10])));
        var meter = Assert.Single(await Meters(mum, household));
        Assert.Equal(4, meter.Readings.Count);
        Assert.InRange(meter.Months.Sum(m => m.Amount), 189.8m, 190.2m);
        Assert.Equal(50, meter.Months.Sum(m => m.Days));
        // 190 kWh a 0,20 €.
        Assert.InRange(meter.Months.Sum(m => m.CostCents!.Value), 3790, 3810);

        // Duas leituras diferentes ao mesmo tempo: nenhuma dá 500 e a ordem mantém-se.
        var both = await Task.WhenAll(
            Post(mum, readings, new ReadingRequest(null, today.AddDays(-10), [25, 5])),
            Post(mum, readings, new ReadingRequest(null, today.AddDays(-9), [20, 5])));
        Assert.All(both, s => Assert.True(s is HttpStatusCode.Created or HttpStatusCode.Conflict));
        var values = (await Meters(mum, household))[0].Readings.Where(r => r.Date >= today.AddDays(-20)).Select(r => r.Values[0]).ToList();
        Assert.Equal(values.OrderDescending(), values);

        async Task<string?> Code(ReadingRequest request)
        {
            var response = await mum.PostAsJsonAsync(readings, request, TestJson.Options);
            Assert.Equal(HttpStatusCode.Conflict, response.StatusCode);
            return JsonDocument.Parse(await response.Content.ReadAsStringAsync()).RootElement.GetProperty("code").GetString();
        }
    }

    [Fact]
    public async Task Changing_the_name_keeps_the_schedule()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var url = $"/api/households/{household}/meters";
        var id = Guid.NewGuid();
        var gas = new MeterRequest(id, "Gás", MeterKind.Gas, NextDue: factory.Today);
        Assert.Equal(HttpStatusCode.Created, await Post(mum, url, gas));
        Assert.Equal(HttpStatusCode.Created, await Post(mum, $"{url}/{id}/readings", new ReadingRequest(null, factory.Today, [5])));
        var next = Assert.Single(await Meters(mum, household)).NextDue;
        Assert.Equal(factory.Today.AddMonths(1), next);

        Assert.Equal(HttpStatusCode.NoContent, await Put(mum, $"{url}/{id}", gas with { Name = "Gás da cozinha", NextDue = next }));
        var meter = Assert.Single(await Meters(mum, household));
        Assert.Equal(("Gás da cozinha", next), (meter.Name, meter.NextDue));
        Assert.Equal(HttpStatusCode.NoContent, await Put(mum, $"{url}/{id}", gas with { NextDue = null }));
        Assert.Null(Assert.Single(await Meters(mum, household)).NextDue);
    }
}

/// <summary>As contas dos contadores, sem servidor.</summary>
public class ConsumptionTests
{
    private static MeterReading At(string date, params int[] values)
    {
        var reading = new MeterReading { Date = DateOnly.Parse(date) };
        reading.Set(values);
        return reading;
    }

    [Fact]
    public void Each_month_gets_its_days()
    {
        // 31 dias (16/1 a 15/2) a 2 por dia: 16 em janeiro, 15 em fevereiro.
        var months = Consumption.ByMonth(Consumption.Periods([At("2026-02-15", 162), At("2026-01-15", 100)]));
        Assert.Equal([new(new(2026, 1, 1), 32, 16), new(new(2026, 2, 1), 30, 15)], months);
        Assert.Empty(Consumption.ByMonth(Consumption.Periods([At("2026-02-15", 162)])));
    }

    [Fact]
    public void A_jump_above_the_usual_is_noticed_and_a_normal_month_is_not()
    {
        MeterReading[] usual = [At("2026-01-01", 0), At("2026-02-01", 31), At("2026-03-01", 59)];
        Assert.Null(Consumption.UnusualPercent(Consumption.Periods([.. usual, At("2026-04-01", 95)])));
        Assert.Equal(100, Consumption.UnusualPercent(Consumption.Periods([.. usual, At("2026-04-01", 121)])));
        Assert.Null(Consumption.UnusualPercent(Consumption.Periods(usual)));
    }

    [Fact]
    public void The_next_date_goes_back_to_the_31st_and_only_one_is_ever_late()
    {
        var meter = new Meter { Name = "Luz", FirstDue = new(2026, 1, 31) };
        Assert.Equal(new(2026, 1, 31), meter.NextDue([], new(2026, 1, 10)));
        Assert.Equal(new(2026, 2, 28), meter.NextDue([At("2026-01-27", 1)], new(2026, 1, 28)));
        Assert.Equal(new(2026, 3, 31), meter.NextDue([At("2026-02-28", 1)], new(2026, 3, 1)));
        Assert.Equal(new(2026, 5, 31), meter.NextDue([], new(2026, 6, 15)));
        // Feita muito antes da data não conta para ela.
        Assert.Equal(new(2026, 2, 28), meter.NextDue([At("2026-02-10", 1)], new(2026, 2, 11)));
        Assert.Null(new Meter { Name = "Luz" }.NextDue([], new(2026, 1, 1)));
    }
}

/// <summary>O lembrete das leituras; com um servidor próprio, porque avança o relógio.</summary>
public sealed class MeterReminderTests : IDisposable
{
    private readonly KubicoApiFactory _factory = new();

    public void Dispose() => _factory.Dispose();

    [Fact]
    public async Task Reminds_on_the_day_and_three_days_later_only_if_still_missing()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(_factory);
        await Fase1.MemberAsync(_factory, mum, household, "Avó", HouseholdRole.Guest);
        var day = _factory.Today.AddDays(5);
        var url = $"/api/households/{household}/meters";
        var (water, light) = (Guid.NewGuid(), Guid.NewGuid());
        (await mum.PostAsJsonAsync(url, new MeterRequest(water, "Água", MeterKind.Water, NextDue: day), TestJson.Options)).EnsureSuccessStatusCode();
        (await mum.PostAsJsonAsync(url, new MeterRequest(light, "Luz", MeterKind.Electricity, NextDue: day), TestJson.Options)).EnsureSuccessStatusCode();

        Assert.Empty(await At(day.AddDays(-1)));
        Assert.Equal(["Está na hora de ler o contador «Luz»", "Está na hora de ler o contador «Água»"], await At(day));
        (await mum.PostAsJsonAsync($"{url}/{water}/readings", new ReadingRequest(null, day, [10]), TestJson.Options)).EnsureSuccessStatusCode();
        Assert.Empty(await At(day.AddDays(1)));
        Assert.Equal([$"Falta a leitura do contador «Luz», de {day:dd/MM}"], await At(day.AddDays(3)));

        async Task<string[]> At(DateOnly on)
        {
            var zone = TimeZoneInfo.FindSystemTimeZoneById("Europe/Lisbon");
            var local = on.ToDateTime(new TimeOnly(9, 0));
            _factory.Clock.SetUtcNow(new DateTimeOffset(local, zone.GetUtcOffset(local)).ToUniversalTime());
            using var scope = _factory.Services.CreateScope();
            var db = scope.ServiceProvider.GetRequiredService<KubicoDbContext>();
            var before = await db.Notifications.Select(n => n.Id).ToListAsync();
            await scope.ServiceProvider.GetRequiredService<ReminderService>().RunAsync(default);
            return [.. (await db.Notifications.AsNoTracking().Where(n => n.Kind == NotificationKind.MeterReading).ToListAsync())
                .Where(n => !before.Contains(n.Id)).Select(n => n.Title).Order(StringComparer.Ordinal)];
        }
    }
}
