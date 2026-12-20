using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using Kubico.Api.Health;
using Kubico.Api.Notifications;
using Kubico.Domain.Households;
using Kubico.Domain.Notifications;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;

namespace Kubico.Api.Tests;

/// <summary>Saúde e emergência: quem vê e muda cada ficha, os medicamentos, o "já tomou?" e os lembretes.</summary>
public class HealthTests(KubicoApiFactory factory) : IClassFixture<KubicoApiFactory>
{
    private static async Task<List<PersonHealthDto>> Health(HttpClient client, Guid household) =>
        (await client.GetFromJsonAsync<List<PersonHealthDto>>($"/api/households/{household}/health", TestJson.Options))!;

    [Fact]
    public async Task Each_person_sees_their_own_record_adults_see_the_children_and_others_only_when_shared()
    {
        var (mum, mumAuth, household) = await Fase1.HouseholdAsync(factory);
        var mumId = mumAuth.User.Id;
        var (dad, dadId) = await Fase1.MemberAsync(factory, mum, household, "Pai", HouseholdRole.Adult);
        var (guest, guestId) = await Fase1.MemberAsync(factory, mum, household, "Avó", HouseholdRole.Guest);
        var (child, childId, _) = await Fase1.ChildProfileAsync(factory, mum, household, "Rita");
        var (stranger, _) = await factory.CreateUserAsync("Vizinho");
        var url = $"/api/households/{household}/health";

        var mine = await mum.PutAsJsonAsync($"{url}/{mumId}/card", new HealthCardRequest(new HealthCard(Allergies: "Penicilina", BloodType: "A+")));
        var forChild = await mum.PutAsJsonAsync($"{url}/{childId}/card", new HealthCardRequest(new HealthCard(Allergies: "Amendoins", EmergencyPhone: "912345678")));
        Assert.Equal(HttpStatusCode.OK, mine.StatusCode);
        Assert.Equal(HttpStatusCode.OK, forChild.StatusCode);

        // O pai vê a sua e a da Rita; a da mãe não, enquanto ela não a partilhar.
        var dadSees = await Health(dad, household);
        Assert.Equal([dadId, childId], dadSees.Select(p => p.UserId).OrderBy(id => id != dadId).ToList());
        Assert.Equal("Amendoins", dadSees.Single(p => p.UserId == childId).Card!.Allergies);
        Assert.True(dadSees.Single(p => p.UserId == childId).CanEdit);
        Assert.Equal(HttpStatusCode.NotFound, (await dad.PutAsJsonAsync($"{url}/{mumId}/card", new HealthCardRequest(new HealthCard()))).StatusCode);

        await mum.PutAsJsonAsync($"{url}/{mumId}/card", new HealthCardRequest(new HealthCard(Allergies: "Penicilina"), SharedWithAdults: true));
        var shared = (await Health(dad, household)).Single(p => p.UserId == mumId);
        Assert.Equal("Penicilina", shared.Card!.Allergies);
        Assert.False(shared.CanEdit);
        Assert.Equal(HttpStatusCode.Forbidden, (await dad.PutAsJsonAsync($"{url}/{mumId}/card", new HealthCardRequest(new HealthCard()))).StatusCode);

        // A criança vê só a sua e não a muda; o convidado só a sua; quem não é da casa, nada.
        var childSees = Assert.Single(await Health(child, household));
        Assert.Equal("Amendoins", childSees.Card!.Allergies);
        Assert.False(childSees.CanEdit);
        Assert.Equal(HttpStatusCode.Forbidden, (await child.PutAsJsonAsync($"{url}/{childId}/card", new HealthCardRequest(new HealthCard()))).StatusCode);
        Assert.Equal(guestId, Assert.Single(await Health(guest, household)).UserId);
        Assert.Equal(HttpStatusCode.NotFound, (await stranger.GetAsync(url)).StatusCode);

        // Na base de dados, a ficha está cifrada.
        await using var scope = factory.Services.CreateAsyncScope();
        var stored = await scope.ServiceProvider.GetRequiredService<KubicoDbContext>().HealthProfiles.AsNoTracking()
            .Where(h => h.HouseholdId == household).Select(h => h.ProtectedData).ToListAsync();
        Assert.Equal(2, stored.Count);
        Assert.DoesNotContain(stored, s => s.Contains("Penicilina") || s.Contains("Amendoins"));
    }

    [Fact]
    public async Task Medications_are_marked_as_taken_show_in_today_and_leave_with_the_person()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var (dad, dadId) = await Fase1.MemberAsync(factory, mum, household, "Pai", HouseholdRole.Adult);
        var (child, childId, _) = await Fase1.ChildProfileAsync(factory, mum, household, "Rita");
        var url = $"/api/households/{household}/health";
        var today = factory.Today.ToString("yyyy-MM-dd");

        var id = Guid.NewGuid();
        var request = new MedicationRequest(id, "Xarope", "5 ml", ["20:00", "8:00"]);
        var created = await mum.PostAsJsonAsync($"{url}/{childId}/medications", request);
        var repeated = await mum.PostAsJsonAsync($"{url}/{childId}/medications", request);
        var noTimes = await mum.PostAsJsonAsync($"{url}/{childId}/medications", new MedicationRequest(null, "Xarope", null, []));
        var byChild = await child.PostAsJsonAsync($"{url}/{childId}/medications", new MedicationRequest(null, "Gomas", null, ["09:00"]));
        Assert.Equal(HttpStatusCode.Created, created.StatusCode);
        Assert.Equal(HttpStatusCode.OK, repeated.StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, noTimes.StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, byChild.StatusCode);
        Assert.Equal(["08:00", "20:00"], (await created.Content.ReadFromJsonAsync<MedicationDto>(TestJson.Options))!.Times);

        // A própria criança marca que já tomou; uma hora que não existe ou um dia que ainda não chegou não.
        Assert.Equal(HttpStatusCode.NoContent, (await child.PutAsync($"{url}/medications/{id}/doses/{today}/08:00", null)).StatusCode);
        Assert.Equal(HttpStatusCode.NoContent, (await dad.PutAsync($"{url}/medications/{id}/doses/{today}/08:00", null)).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await child.PutAsync($"{url}/medications/{id}/doses/{today}/09:00", null)).StatusCode);
        var tomorrow = factory.Today.AddDays(1).ToString("yyyy-MM-dd");
        Assert.Equal(HttpStatusCode.BadRequest, (await child.PutAsync($"{url}/medications/{id}/doses/{tomorrow}/08:00", null)).StatusCode);

        var doses = (await Health(mum, household)).Single(p => p.UserId == childId).Today;
        Assert.Equal(2, doses.Count);
        Assert.Equal(childId, doses.Single(d => d.Time == "08:00").TakenByUserId);
        Assert.Null(doses.Single(d => d.Time == "20:00").TakenAt);

        // O Hoje de um adulto traz as tomas das crianças; o de outra pessoa só as suas.
        var bundle = JsonDocument.Parse(await (await dad.GetAsync($"/api/households/{household}/today")).Content.ReadAsStringAsync());
        Assert.Equal(2, bundle.RootElement.GetProperty("medications").GetArrayLength());
        await dad.PostAsJsonAsync($"{url}/{dadId}/medications", new MedicationRequest(null, "Vitamina D", null, ["09:00"]));
        var childBundle = JsonDocument.Parse(await (await child.GetAsync($"/api/households/{household}/today")).Content.ReadAsStringAsync());
        Assert.Equal(2, childBundle.RootElement.GetProperty("medications").GetArrayLength());

        // Desmarcar e apagar; quem sai leva os seus medicamentos.
        Assert.Equal(HttpStatusCode.NoContent, (await mum.DeleteAsync($"{url}/medications/{id}/doses/{today}/08:00")).StatusCode);
        Assert.All((await Health(mum, household)).Single(p => p.UserId == childId).Today, d => Assert.Null(d.TakenAt));
        (await mum.DeleteAsync($"/api/households/{household}/members/{dadId}")).EnsureSuccessStatusCode();
        await using var scope = factory.Services.CreateAsyncScope();
        Assert.False(await scope.ServiceProvider.GetRequiredService<KubicoDbContext>().Medications.AnyAsync(m => m.UserId == dadId));
    }
}

/// <summary>Os lembretes dos medicamentos, com um servidor próprio (o relógio avança).</summary>
public class MedicationReminderTests : IDisposable
{
    private readonly KubicoApiFactory _factory = new();

    public void Dispose()
    {
        _factory.Dispose();
        GC.SuppressFinalize(this);
    }

    [Fact]
    public async Task At_each_time_the_person_and_the_adults_of_a_child_are_reminded_once_unless_it_was_taken()
    {
        var (mum, mumAuth, household) = await Fase1.HouseholdAsync(_factory);
        var (_, childId, _) = await Fase1.ChildProfileAsync(_factory, mum, household, "Rita");
        var url = $"/api/households/{household}/health";
        var day = _factory.Today;
        var med = await (await mum.PostAsJsonAsync($"{url}/{childId}/medications", new MedicationRequest(null, "Xarope", "5 ml", ["08:00", "20:00"])))
            .Content.ReadFromJsonAsync<MedicationDto>(TestJson.Options);
        await mum.PutAsync($"{url}/medications/{med!.Id}/doses/{day:yyyy-MM-dd}/20:00", null);

        var zone = TimeZoneInfo.FindSystemTimeZoneById("Europe/Lisbon");
        foreach (var hour in new[] { 8, 8, 20 })
        {
            var local = day.ToDateTime(new TimeOnly(hour, 1));
            _factory.Clock.SetUtcNow(new DateTimeOffset(local, zone.GetUtcOffset(local)).ToUniversalTime());
            await using var scope = _factory.Services.CreateAsyncScope();
            await scope.ServiceProvider.GetRequiredService<ReminderService>().RunAsync(default);
        }

        await using var check = _factory.Services.CreateAsyncScope();
        var sent = await check.ServiceProvider.GetRequiredService<KubicoDbContext>().Notifications.AsNoTracking()
            .Where(n => n.Kind == NotificationKind.MedicationReminder)
            .ToListAsync();
        Assert.Equal(2, sent.Count);
        Assert.Equal("Hora do medicamento: Xarope (5 ml)", sent.Single(n => n.UserId == childId).Title);
        Assert.Equal("Hora do medicamento de Rita: Xarope (5 ml)", sent.Single(n => n.UserId == mumAuth.User.Id).Title);
        Assert.All(sent, n => Assert.Equal("Está na hora de um medicamento", n.PushTitle));
    }
}
