using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using Kubico.Api.Shopping;
using Kubico.Domain.Households;

namespace Kubico.Api.Tests;

/// <summary>As listas-modelo: as prontas, as que a casa guarda, e criar uma lista já com artigos.</summary>
public class ListTemplateTests(KubicoApiFactory factory) : IClassFixture<KubicoApiFactory>
{
    private static async Task<ListTemplatesDto> Templates(HttpClient client, Guid household) =>
        (await client.GetFromJsonAsync<ListTemplatesDto>($"/api/households/{household}/list-templates", TestJson.Options))!;

    private static async Task<List<ShoppingItemDto>> Items(HttpClient client, Guid household, Guid list) =>
        (await client.GetFromJsonAsync<List<ShoppingItemDto>>($"/api/households/{household}/lists/{list}/items", TestJson.Options))!;

    [Fact]
    public async Task A_list_is_created_with_its_items_once_and_can_be_undone()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var ready = (await Templates(mum, household)).Ready.Single(t => t.Name == "Mala para a praia");
        var url = $"/api/households/{household}/lists";

        var id = Guid.NewGuid();
        var request = new CreateShoppingListRequest("Praia de domingo", id, [.. ready.Items.Take(3)]);
        var created = await mum.PostAsJsonAsync(url, request);
        var repeated = await mum.PostAsJsonAsync(url, request);
        Assert.Equal(HttpStatusCode.Created, created.StatusCode);
        Assert.Equal(HttpStatusCode.OK, repeated.StatusCode);
        Assert.Equal(3, (await created.Content.ReadFromJsonAsync<ShoppingListDto>(TestJson.Options))!.ItemCount);
        Assert.Equal(3, (await repeated.Content.ReadFromJsonAsync<ShoppingListDto>(TestJson.Options))!.ItemCount);
        Assert.Equal(["Protetor solar", "Toalhas", "Fatos de banho"], (await Items(mum, household, id)).Select(i => i.Name));

        // Outra casa não pode usar o mesmo id; um artigo sem nome recusa tudo.
        var (other, _, otherHousehold) = await Fase1.HouseholdAsync(factory);
        Assert.Equal(HttpStatusCode.Conflict, (await other.PostAsJsonAsync($"/api/households/{otherHousehold}/lists", request)).StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, (await mum.PostAsJsonAsync(url, new CreateShoppingListRequest("X", null, [new(" ")]))).StatusCode);

        // Desfazer a criação leva a lista e os artigos.
        var activity = JsonDocument.Parse(await mum.GetStringAsync($"/api/households/{household}/activity"));
        var entry = activity.RootElement.EnumerateArray().First(e => e.GetProperty("summary").GetString()!.Contains("Praia de domingo"));
        (await mum.PostAsync($"/api/households/{household}/activity/{entry.GetProperty("id").GetInt64()}/undo", null)).EnsureSuccessStatusCode();
        Assert.Equal(HttpStatusCode.NotFound, (await mum.GetAsync($"{url}/{id}/items")).StatusCode);
    }

    [Fact]
    public async Task The_household_keeps_its_own_templates_and_only_managers_change_them()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var (guest, _) = await Fase1.MemberAsync(factory, mum, household, "Avó", HouseholdRole.Guest);
        var (stranger, _) = await factory.CreateUserAsync("Vizinho");
        var url = $"/api/households/{household}/list-templates";
        var list = await NotificationTests.Post<ShoppingListDto>(mum, $"/api/households/{household}/lists",
            new CreateShoppingListRequest("Compras do mês", null, [new("Arroz", "2 kg", "Mercearia"), new("Leite", null, "Laticínios"), new("arroz", null, "Mercearia")]));

        var id = Guid.NewGuid();
        var save = new SaveListTemplateRequest(id, "  Compras do mês ", list.Id);
        Assert.Equal(HttpStatusCode.Forbidden, (await guest.PostAsJsonAsync(url, save)).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await stranger.GetAsync(url)).StatusCode);
        Assert.Equal(HttpStatusCode.Created, (await mum.PostAsJsonAsync(url, save)).StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await mum.PostAsJsonAsync(url, save)).StatusCode);

        // Os convidados também os veem; os repetidos juntam-se, e o modelo fica mesmo depois de a lista se apagar.
        (await mum.DeleteAsync($"/api/households/{household}/lists/{list.Id}")).EnsureSuccessStatusCode();
        var mine = Assert.Single((await Templates(guest, household)).Mine);
        Assert.Equal("Compras do mês", mine.Name);
        Assert.Equal(["Leite", "Arroz"], mine.Items.Select(i => i.Name));
        Assert.Equal("2 kg", mine.Items[1].Quantity);

        // Uma lista vazia, ou de outra casa, não se guarda.
        var empty = await NotificationTests.Post<ShoppingListDto>(mum, $"/api/households/{household}/lists", new CreateShoppingListRequest("Vazia"));
        Assert.Equal(HttpStatusCode.BadRequest, (await mum.PostAsJsonAsync(url, new SaveListTemplateRequest(null, "Vazia", empty.Id))).StatusCode);
        var (other, _, otherHousehold) = await Fase1.HouseholdAsync(factory);
        Assert.Equal(HttpStatusCode.NotFound, (await other.PostAsJsonAsync($"/api/households/{otherHousehold}/list-templates", new SaveListTemplateRequest(null, "Roubada", empty.Id))).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await other.DeleteAsync($"/api/households/{otherHousehold}/list-templates/{id}")).StatusCode);

        Assert.Equal(HttpStatusCode.Forbidden, (await guest.DeleteAsync($"{url}/{id}")).StatusCode);
        Assert.Equal(HttpStatusCode.NoContent, (await mum.DeleteAsync($"{url}/{id}")).StatusCode);
        Assert.Empty((await Templates(mum, household)).Mine);
    }

    [Fact]
    public async Task Ready_templates_come_in_the_language_asked()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        using var request = new HttpRequestMessage(HttpMethod.Get, $"/api/households/{household}/list-templates");
        request.Headers.AcceptLanguage.ParseAdd("en");
        var english = (await (await mum.SendAsync(request)).Content.ReadFromJsonAsync<ListTemplatesDto>(TestJson.Options))!.Ready;
        Assert.Contains(english, t => t.Name == "Beach bag" && t.Items[0].Name == "Sunscreen");
        Assert.All(english, t => Assert.InRange(t.Items.Count, 5, 20));
    }
}
