using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using Kubico.Api.Notifications;
using Kubico.Api.Pets;
using Kubico.Domain.Households;
using Kubico.Domain.Notifications;
using Kubico.Domain.Pets;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;

namespace Kubico.Api.Tests;

/// <summary>Os animais de estimação: quem vê e muda, as refeições, os cuidados que se repetem e o Hoje.</summary>
public class PetTests(KubicoApiFactory factory) : IClassFixture<KubicoApiFactory>
{
    private static async Task<List<PetDto>> Pets(HttpClient client, Guid household) =>
        (await client.GetFromJsonAsync<List<PetDto>>($"/api/households/{household}/pets", TestJson.Options))!;

    private static async Task<JsonElement> Today(HttpClient client, Guid household) =>
        JsonDocument.Parse(await client.GetStringAsync($"/api/households/{household}/today")).RootElement.GetProperty("pets");

    private static async Task<HttpStatusCode> Post(HttpClient client, string url, object body) =>
        (await client.PostAsJsonAsync(url, body, TestJson.Options)).StatusCode;

    private static async Task<HttpStatusCode> Put(HttpClient client, string url, object? body = null) =>
        (await client.PutAsJsonAsync(url, body, TestJson.Options)).StatusCode;

    [Fact]
    public async Task Adults_manage_pets_children_feed_them_and_other_households_see_nothing()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var (child, childId, _) = await Fase1.ChildProfileAsync(factory, mum, household, "Rita");
        var url = $"/api/households/{household}/pets";
        var id = Guid.NewGuid();
        var rex = new PetRequest(id, " Rex ", PetSpecies.Dog, "Labrador", factory.Today.AddYears(-3), "985", "Clínica", "210000000", "80 g", null, 2);

        Assert.Equal(HttpStatusCode.Forbidden, await Post(child, url, rex));
        Assert.Equal(HttpStatusCode.Created, await Post(mum, url, rex));
        Assert.Equal(HttpStatusCode.OK, await Post(mum, url, rex));
        Assert.Equal(HttpStatusCode.BadRequest, await Post(mum, url, rex with { Id = null, Name = " " }));
        Assert.Equal(HttpStatusCode.BadRequest, await Post(mum, url, rex with { Id = null, MealsPerDay = 7 }));
        Assert.Equal(HttpStatusCode.BadRequest, await Post(mum, url, rex with { Id = null, BirthDate = factory.Today.AddDays(1) }));
        Assert.Equal("Rex", Assert.Single(await Pets(child, household)).Name);

        // A criança dá de comer; quem marca depois recebe o nome de quem marcou primeiro.
        Assert.Equal(HttpStatusCode.OK, await Put(child, $"{url}/{id}/meals/1"));
        var again = await (await mum.PutAsync($"{url}/{id}/meals/1", null)).Content.ReadFromJsonAsync<PetMealDto>(TestJson.Options);
        Assert.Equal(childId, again!.UserId);
        Assert.Equal(HttpStatusCode.NotFound, await Put(mum, $"{url}/{id}/meals/3"));
        Assert.Equal(childId, Assert.Single((await Pets(mum, household))[0].Meals).UserId);
        Assert.Equal(1, (await Today(child, household))[0].GetProperty("meals").GetArrayLength());
        Assert.Equal(HttpStatusCode.NoContent, (await child.DeleteAsync($"{url}/{id}/meals/1")).StatusCode);
        Assert.Empty((await Pets(mum, household))[0].Meals);

        // Duas pessoas ao mesmo tempo: fica uma refeição só, e nenhuma recebe um erro.
        var both = await Task.WhenAll(Put(mum, $"{url}/{id}/meals/2"), Put(child, $"{url}/{id}/meals/2"));
        Assert.All(both, s => Assert.Equal(HttpStatusCode.OK, s));
        Assert.Single((await Pets(mum, household))[0].Meals);

        // Outra casa não vê nem mexe.
        var (other, _, otherHousehold) = await Fase1.HouseholdAsync(factory);
        Assert.Equal(HttpStatusCode.NotFound, (await other.GetAsync(url)).StatusCode);
        var otherUrl = $"/api/households/{otherHousehold}/pets";
        Assert.Empty(await Pets(other, otherHousehold));
        Assert.Equal(HttpStatusCode.NotFound, await Put(other, $"{otherUrl}/{id}", rex));
        Assert.Equal(HttpStatusCode.NotFound, await Put(other, $"{otherUrl}/{id}/meals/1"));
        Assert.Equal(HttpStatusCode.NotFound, (await other.DeleteAsync($"{otherUrl}/{id}")).StatusCode);
        Assert.Equal(HttpStatusCode.Conflict, await Post(other, otherUrl, rex));

        Assert.Equal(HttpStatusCode.Forbidden, (await child.DeleteAsync($"{url}/{id}")).StatusCode);
        Assert.Equal(HttpStatusCode.NoContent, (await mum.DeleteAsync($"{url}/{id}")).StatusCode);
        Assert.Empty(await Pets(mum, household));
    }

    [Fact]
    public async Task Care_repeats_from_the_day_it_was_done_and_deleting_the_record_brings_it_back()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var (child, _, _) = await Fase1.ChildProfileAsync(factory, mum, household, "Rita");
        var url = $"/api/households/{household}/pets";
        var today = factory.Today;
        var pet = Guid.NewGuid();
        Assert.Equal(HttpStatusCode.Created, await Post(mum, url, new PetRequest(pet, "Mia", PetSpecies.Cat)));
        Assert.Equal(0, (await Today(mum, household)).GetArrayLength());

        var (vaccine, vet) = (Guid.NewGuid(), Guid.NewGuid());
        var late = today.AddDays(-5);
        Assert.Equal(HttpStatusCode.Created, await Post(mum, $"{url}/{pet}/care", new PetCareRequest(vaccine, PetCareKind.Vaccine, "Raiva", late, 1, PetCareUnit.Year)));
        Assert.Equal(HttpStatusCode.Created, await Post(mum, $"{url}/{pet}/care", new PetCareRequest(vet, PetCareKind.Vet, "Consulta", today.AddDays(20))));
        Assert.Equal(HttpStatusCode.Forbidden, await Post(child, $"{url}/{pet}/care", new PetCareRequest(null, PetCareKind.Vet, "X", today)));
        Assert.Equal(HttpStatusCode.BadRequest, await Post(mum, $"{url}/{pet}/care", new PetCareRequest(null, PetCareKind.Vet, "X", today, 0)));

        // No Hoje só o que está em atraso ou é para esta semana.
        Assert.Equal("Raiva", Assert.Single((await Today(mum, household))[0].GetProperty("care").EnumerateArray()).GetProperty("title").GetString());

        var done = new CareDoneRequest(Guid.NewGuid(), late, today.AddDays(-1), 4200, "Correu bem");
        Assert.Equal(HttpStatusCode.Forbidden, await Post(child, $"{url}/care/{vaccine}/done", done));
        Assert.Equal(HttpStatusCode.BadRequest, await Post(mum, $"{url}/care/{vaccine}/done", done with { Date = today.AddDays(1) }));
        Assert.Equal(HttpStatusCode.Created, await Post(mum, $"{url}/care/{vaccine}/done", done));
        Assert.Equal(HttpStatusCode.OK, await Post(mum, $"{url}/care/{vaccine}/done", done));
        // Outra pessoa, com o ecrã por atualizar: não se marca duas vezes.
        Assert.Equal(HttpStatusCode.Conflict, await Post(mum, $"{url}/care/{vaccine}/done", done with { Id = Guid.NewGuid() }));

        var mia = (await Pets(mum, household))[0];
        Assert.Equal(today.AddDays(-1).AddYears(1), mia.Care.Single(c => c.Id == vaccine).NextDate);
        Assert.Equal(4200, Assert.Single(mia.Records).WeightGrams);

        // Sem repetição, sai da lista; apagar o registo repõe-no.
        var visit = new CareDoneRequest(Guid.NewGuid(), today.AddDays(20));
        Assert.Equal(HttpStatusCode.Created, await Post(mum, $"{url}/care/{vet}/done", visit));
        Assert.DoesNotContain((await Pets(mum, household))[0].Care, c => c.Id == vet);
        Assert.Equal(HttpStatusCode.NoContent, (await mum.DeleteAsync($"{url}/records/{visit.Id}")).StatusCode);
        Assert.Equal(HttpStatusCode.NoContent, (await mum.DeleteAsync($"{url}/records/{done.Id}")).StatusCode);
        mia = (await Pets(mum, household))[0];
        Assert.Equal([late, today.AddDays(20)], mia.Care.Select(c => c.NextDate));
        Assert.Empty(mia.Records);

        // Um peso à parte; o que é de outra casa não se toca.
        Assert.Equal(HttpStatusCode.Created, await Post(mum, $"{url}/{pet}/records", new PetRecordRequest(null, PetCareKind.Weight, "Peso", today, 4300)));
        var (other, _, otherHousehold) = await Fase1.HouseholdAsync(factory);
        var otherUrl = $"/api/households/{otherHousehold}/pets";
        Assert.Equal(HttpStatusCode.NotFound, await Post(other, $"{otherUrl}/care/{vet}/done", visit with { Id = null }));
        Assert.Equal(HttpStatusCode.NotFound, (await other.DeleteAsync($"{otherUrl}/care/{vet}")).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await other.DeleteAsync($"{otherUrl}/records/{(await Pets(mum, household))[0].Records[0].Id}")).StatusCode);

        Assert.Contains("Mia", await mum.GetStringAsync("/api/account/export"));
    }

    [Fact]
    public async Task Two_people_marking_the_same_care_at_once_leave_one_record()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var (dad, _) = await Fase1.MemberAsync(factory, mum, household, "Pai", HouseholdRole.Adult);
        var url = $"/api/households/{household}/pets";
        var (pet, care) = (Guid.NewGuid(), Guid.NewGuid());
        await Post(mum, url, new PetRequest(pet, "Rex", PetSpecies.Dog));
        await Post(mum, $"{url}/{pet}/care", new PetCareRequest(care, PetCareKind.Deworming, "Desparasitar", factory.Today, 3));
        var results = await Task.WhenAll(Enumerable.Range(0, 6).Select(i =>
            Post(i % 2 == 0 ? mum : dad, $"{url}/care/{care}/done", new CareDoneRequest(Guid.NewGuid(), factory.Today))));
        Assert.Single(results, HttpStatusCode.Created);
        Assert.All(results.Where(r => r != HttpStatusCode.Created), r => Assert.Equal(HttpStatusCode.Conflict, r));
        Assert.Single((await Pets(mum, household))[0].Records);
    }
}

/// <summary>Os avisos dos animais, às 9h: uma semana antes, no dia e uma semana depois. Com um relógio próprio.</summary>
public sealed class PetReminderTests : IDisposable
{
    private readonly KubicoApiFactory _factory = new();

    public void Dispose() => _factory.Dispose();

    [Fact]
    public async Task Vaccines_warn_a_week_before_on_the_day_and_a_week_late()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(_factory);
        await Fase1.MemberAsync(_factory, mum, household, "Avó", HouseholdRole.Guest);
        var today = _factory.Today;
        var url = $"/api/households/{household}/pets";
        var pet = Guid.NewGuid();
        (await mum.PostAsJsonAsync(url, new PetRequest(pet, "Rex", PetSpecies.Dog), TestJson.Options)).EnsureSuccessStatusCode();
        (await mum.PostAsJsonAsync($"{url}/{pet}/care", new PetCareRequest(null, PetCareKind.Vaccine, "Raiva", today.AddDays(8), 1, PetCareUnit.Year), TestJson.Options)).EnsureSuccessStatusCode();
        (await mum.PostAsJsonAsync($"{url}/{pet}/care", new PetCareRequest(null, PetCareKind.Food, "Comprar ração", today.AddDays(8), 1), TestJson.Options)).EnsureSuccessStatusCode();

        Assert.Equal(["Rex: «Raiva» daqui a 7 dias"], await At(today.AddDays(1)));
        Assert.Equal(["Rex: «Comprar ração» é hoje", "Rex: «Raiva» é hoje"], await At(today.AddDays(8)));
        Assert.Empty(await At(today.AddDays(9)));
        Assert.Equal(["Rex: «Comprar ração» está por fazer há 7 dias", "Rex: «Raiva» está por fazer há 7 dias"], await At(today.AddDays(15)));

        async Task<string[]> At(DateOnly day)
        {
            var zone = TimeZoneInfo.FindSystemTimeZoneById("Europe/Lisbon");
            var local = day.ToDateTime(new TimeOnly(9, 0));
            _factory.Clock.SetUtcNow(new DateTimeOffset(local, zone.GetUtcOffset(local)).ToUniversalTime());
            using var scope = _factory.Services.CreateScope();
            var db = scope.ServiceProvider.GetRequiredService<KubicoDbContext>();
            var before = await db.Notifications.Select(n => n.Id).ToListAsync();
            await scope.ServiceProvider.GetRequiredService<ReminderService>().RunAsync(default);
            // Só a quem gere a Casa: um aviso de cada, nenhum à avó.
            return [.. (await db.Notifications.AsNoTracking().Where(n => n.Kind == NotificationKind.PetReminder).ToListAsync())
                .Where(n => !before.Contains(n.Id)).Select(n => n.Title).Order(StringComparer.Ordinal)];
        }
    }
}
