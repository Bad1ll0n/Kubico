using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using Kubico.Api.Households;
using Kubico.Api.Meals;
using Kubico.Api.Notifications;
using Kubico.Api.Shopping;
using Kubico.Domain.Households;
using Kubico.Domain.Meals;
using Kubico.Domain.Notifications;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;

namespace Kubico.Api.Tests;

/// <summary>A despensa: quem a usa, arrumar as compras sem repetir, as ideias de receitas e o que vai para a lista.</summary>
public class PantryTests(KubicoApiFactory factory) : IClassFixture<KubicoApiFactory>
{
    private static async Task<PantryDto> Pantry(HttpClient client, Guid household) =>
        (await client.GetFromJsonAsync<PantryDto>($"/api/households/{household}/pantry", TestJson.Options))!;

    private static async Task<HttpStatusCode> Add(HttpClient client, Guid household, params PantryItemRequest?[] items) =>
        (await client.PostAsJsonAsync($"/api/households/{household}/pantry", new AddToPantryRequest(items), TestJson.Options)).StatusCode;

    private static PantryItemRequest Item(string name, DateOnly? expires = null, PantryPlace place = PantryPlace.Fridge, Guid? id = null, bool low = false) =>
        new(id, name, place, ExpiresOn: expires, IsLow: low);

    [Fact]
    public async Task The_family_uses_the_pantry_and_other_households_see_nothing()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var (child, childId, _) = await Fase1.ChildProfileAsync(factory, mum, household, "Rita");
        var url = $"/api/households/{household}/pantry";
        var id = Guid.NewGuid();

        Assert.Equal(HttpStatusCode.NoContent, await Add(child, household, Item(" Iogurtes ", factory.Today.AddDays(1), id: id)));
        Assert.Equal(HttpStatusCode.BadRequest, await Add(mum, household, Item(" ")));
        Assert.Equal(HttpStatusCode.BadRequest, await Add(mum, household, Item("Pão"), null));
        Assert.Equal(HttpStatusCode.BadRequest, await Add(mum, household));
        Assert.Equal(HttpStatusCode.BadRequest, await Add(mum, household, Item("Pão", new DateOnly(2500, 1, 1))));
        var item = Assert.Single((await Pantry(mum, household)).Items);
        Assert.Equal(("Iogurtes", childId), (item.Name, item.AddedByUserId));

        var today = JsonDocument.Parse(await mum.GetStringAsync($"/api/households/{household}/today")).RootElement.GetProperty("pantry");
        Assert.Equal(1, today.GetArrayLength());
        var found = await (await mum.PostAsJsonAsync($"/api/households/{household}/search", new SearchRequest("iogurte"))).Content.ReadFromJsonAsync<SearchDto>(TestJson.Options);
        Assert.Equal(SearchKind.Pantry, Assert.Single(found!.Hits).Kind);

        var (other, _, otherHousehold) = await Fase1.HouseholdAsync(factory);
        var otherUrl = $"/api/households/{otherHousehold}/pantry";
        Assert.Equal(HttpStatusCode.NotFound, (await other.GetAsync(url)).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await other.PutAsJsonAsync($"{otherUrl}/{id}", Item("X"), TestJson.Options)).StatusCode);
        Assert.Equal(HttpStatusCode.NoContent, (await other.DeleteAsync($"{otherUrl}/{id}")).StatusCode);
        Assert.Equal(HttpStatusCode.Conflict, await Add(other, otherHousehold, Item("X", id: id)));
        Assert.Single((await Pantry(mum, household)).Items);

        Assert.Equal(HttpStatusCode.NoContent, (await mum.PutAsJsonAsync($"{url}/{id}", Item("Iogurte grego", low: true), TestJson.Options)).StatusCode);
        Assert.Equal(("Iogurte grego", true), ((await Pantry(child, household)).Items[0].Name, (await Pantry(child, household)).Items[0].IsLow));
        Assert.Equal(HttpStatusCode.NoContent, (await child.DeleteAsync($"{url}/{id}")).StatusCode);
        Assert.Equal(HttpStatusCode.NoContent, (await child.DeleteAsync($"{url}/{id}")).StatusCode);
        Assert.Empty((await Pantry(mum, household)).Items);
    }

    [Fact]
    public async Task Putting_the_shopping_away_does_not_repeat_what_is_already_there()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var day = factory.Today.AddDays(10);
        Assert.Equal(HttpStatusCode.NoContent, await Add(mum, household, Item("Arroz", place: PantryPlace.Cupboard, low: true), Item("Leite", day)));
        var twice = Item("Massa", place: PantryPlace.Cupboard, id: Guid.NewGuid());

        Assert.Equal(HttpStatusCode.NoContent, await Add(mum, household, Item("arroz ", place: PantryPlace.Cupboard), Item("Leite", day.AddDays(5)), twice, twice));
        Assert.Equal(HttpStatusCode.NoContent, await Add(mum, household, twice));

        // O arroz deixou de estar a acabar; o leite com outra validade é outro pacote.
        var items = (await Pantry(mum, household)).Items;
        Assert.Equal(["Leite", "Leite", "arroz", "Massa"], items.Select(i => i.Name));
        Assert.DoesNotContain(items, i => i.IsLow);

        var both = await Fase1.ParallelAsync(4, _ => mum.PostAsJsonAsync($"/api/households/{household}/pantry", new AddToPantryRequest([Item("Sal", place: PantryPlace.Cupboard)]), TestJson.Options));
        Assert.All(both, s => Assert.True(s is HttpStatusCode.NoContent or HttpStatusCode.Conflict, $"{s}"));
        Assert.Single((await Pantry(mum, household)).Items, i => i.Name == "Sal");
    }

    [Fact]
    public async Task Low_items_go_to_the_list_and_meals_do_not_buy_what_is_at_home()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var list = await NotificationTests.Post<ShoppingListDto>(mum, $"/api/households/{household}/lists", new CreateShoppingListRequest("Supermercado"));
        await NotificationTests.Post<ShoppingItemDto>(mum, $"/api/households/{household}/lists/{list.Id}/items", new AddShoppingItemRequest("Leite"));
        var soup = await NotificationTests.Post<RecipeDto>(mum, $"/api/households/{household}/recipes", new SaveRecipeRequest(
            "Sopa", Ingredients: [new("Cebola"), new("Cenouras", "3"), new("Batata"), new("Nabo")]));
        var today = factory.Today;
        await Add(mum, household, Item("Leite", low: true), Item("Batata", low: true), Item("cebola"), Item("Nabo", today.AddDays(-1)), Item("Cenoura", today.AddDays(3)));

        var pantry = await Pantry(mum, household);
        var idea = Assert.Single(pantry.Ideas);
        Assert.Equal(soup.Id, idea.RecipeId);
        Assert.Equal(["Cenoura"], idea.Uses);
        Assert.Equal(["Nabo"], idea.Missing);

        (await mum.PutAsJsonAsync($"/api/households/{household}/meals/{today:yyyy-MM-dd}/Dinner", new SaveMealRequest(soup.Id), TestJson.Options)).EnsureSuccessStatusCode();
        var meals = await NotificationTests.Post<MealsToListDto>(mum, $"/api/households/{household}/meals/to-list", new MealsToListRequest(today, today, list.Id));
        // O nome tem de ser o mesmo: com "Cenoura" na despensa e "Cenouras" na receita, mais vale comprar do que faltar.
        Assert.Equal(["Cenouras", "Batata", "Nabo"], meals.Names);
        Assert.Equal(["Cebola"], meals.AtHome);

        var low = pantry.Items.Where(i => i.IsLow).Select(i => i.Id).ToList();
        var toList = $"/api/households/{household}/pantry/to-list";
        Assert.Equal(0, (await NotificationTests.Post<MealsToListDto>(mum, toList, new PantryToListRequest(list.Id, low))).Added);
        var onion = pantry.Items.Single(i => i.Name == "cebola").Id;
        Assert.Equal(["cebola"], (await NotificationTests.Post<MealsToListDto>(mum, toList, new PantryToListRequest(list.Id, [onion]))).Names);
        Assert.Equal(HttpStatusCode.NotFound, (await mum.PostAsJsonAsync(toList, new PantryToListRequest(Guid.NewGuid(), [onion]), TestJson.Options)).StatusCode);
    }

    [Theory]
    [InlineData("Ovos", "ovo", true)]
    [InlineData("Limões", "Limão", true)]
    [InlineData("Leite", "Leite meio-gordo", true)]
    [InlineData("Carne picada", "Carne de porco", false)]
    [InlineData("Arroz", "Vinagre de arroz", false)]
    [InlineData("", "Arroz", false)]
    public void Names_match_the_way_people_write_them(string a, string b, bool same) =>
        Assert.Equal(same, PantryMath.Same(PantryMath.Words(a), PantryMath.Words(b)));
}

/// <summary>O aviso da despensa; com um servidor próprio, porque avança o relógio.</summary>
public sealed class PantryReminderTests : IDisposable
{
    private readonly KubicoApiFactory _factory = new();

    public void Dispose() => _factory.Dispose();

    [Fact]
    public async Task One_notice_two_days_before_with_everything_and_only_once()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(_factory);
        await Fase1.ChildProfileAsync(_factory, mum, household, "Rita");
        var day = _factory.Today.AddDays(6);
        (await mum.PostAsJsonAsync($"/api/households/{household}/pantry", new AddToPantryRequest([
            .. new[] { "Fiambre", "Iogurte", "Natas", "Queijo" }.Select(n => new PantryItemRequest(null, n, PantryPlace.Fridge, ExpiresOn: day)),
            new(null, "Arroz", PantryPlace.Cupboard)]), TestJson.Options)).EnsureSuccessStatusCode();

        Assert.Empty(await At(day.AddDays(-3)));
        Assert.Equal([$"Para gastar até {day:dd/MM}: Fiambre, Iogurte, Natas (+1)"], await At(day.AddDays(-2)));
        Assert.Empty(await At(day.AddDays(-1)));
        Assert.Empty(await At(day));

        async Task<string[]> At(DateOnly on)
        {
            var zone = TimeZoneInfo.FindSystemTimeZoneById("Europe/Lisbon");
            var local = on.ToDateTime(new TimeOnly(9, 0));
            _factory.Clock.SetUtcNow(new DateTimeOffset(local, zone.GetUtcOffset(local)).ToUniversalTime());
            using var scope = _factory.Services.CreateScope();
            var db = scope.ServiceProvider.GetRequiredService<KubicoDbContext>();
            var before = await db.Notifications.Select(n => n.Id).ToListAsync();
            await scope.ServiceProvider.GetRequiredService<ReminderService>().RunAsync(default);
            return [.. (await db.Notifications.AsNoTracking().Where(n => n.Kind == NotificationKind.PantryExpiring).ToListAsync())
                .Where(n => !before.Contains(n.Id)).Select(n => n.Title)];
        }
    }
}
