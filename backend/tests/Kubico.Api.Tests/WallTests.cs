using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using Kubico.Api.Wall;
using Kubico.Domain.Households;

namespace Kubico.Api.Tests;

/// <summary>O mural da família: mensagens, fotografias, avisos fixados e reações, só para quem é da casa.</summary>
public class WallTests(KubicoApiFactory factory) : IClassFixture<KubicoApiFactory>
{
    [Fact]
    public async Task Everyone_in_the_household_posts_and_reacts_and_only_adults_pin_announcements()
    {
        var (mum, auth, household) = await Fase1.HouseholdAsync(factory);
        var (dad, dadId) = await Fase1.MemberAsync(factory, mum, household, "Pai", HouseholdRole.Adult);
        var (child, childId, _) = await Fase1.ChildProfileAsync(factory, mum, household, "Rita");
        var (stranger, _) = await factory.CreateUserAsync("Vizinho");
        var url = $"/api/households/{household}/wall";

        var hello = await PostAsync(child, url, text: "Tive 5 a matemática!");
        var childPins = await SendAsync(child, url, text: "Sou eu que mando", pinned: true);
        var announcement = await PostAsync(mum, url, text: "Sábado há almoço na avó.", pinned: true);
        var love = await dad.PutAsJsonAsync($"{url}/{hello.Id}/reaction", new ReactionRequest("❤️"));
        var party = await mum.PutAsJsonAsync($"{url}/{hello.Id}/reaction", new ReactionRequest("🎉"));
        var odd = await mum.PutAsJsonAsync($"{url}/{hello.Id}/reaction", new ReactionRequest("💩"));
        var page = await PageAsync(child, url);

        Assert.Equal(HttpStatusCode.Forbidden, childPins.StatusCode);
        Assert.Equal(HttpStatusCode.OK, love.StatusCode);
        Assert.Equal(HttpStatusCode.OK, party.StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, odd.StatusCode);
        Assert.Equal(announcement.Id, Assert.Single(page.Pinned).Id);
        var post = Assert.Single(page.Posts);
        Assert.Equal(childId, post.AuthorUserId);
        Assert.Equal(
            new HashSet<(Guid, string)> { (dadId, "❤️"), (auth.User.Id, "🎉") }, post.Reactions.Select(r => (r.UserId, r.Emoji)).ToHashSet());

        // Quem não é da casa não vê nada (404, como no resto).
        Assert.Equal(HttpStatusCode.NotFound, (await stranger.GetAsync(url)).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await SendAsync(stranger, url, text: "olá")).StatusCode);

        // O aviso fixado chega a toda a casa, menos a quem o pôs.
        Assert.Contains("almoço na avó", await (await dad.GetAsync("/api/notifications")).Content.ReadAsStringAsync());
        Assert.DoesNotContain("almoço na avó", await (await mum.GetAsync("/api/notifications")).Content.ReadAsStringAsync());

        // Mudar de reação substitui a anterior; null tira-a.
        await dad.PutAsJsonAsync($"{url}/{hello.Id}/reaction", new ReactionRequest("👍"));
        await mum.PutAsJsonAsync($"{url}/{hello.Id}/reaction", new ReactionRequest(null));
        var reactions = Assert.Single((await PageAsync(dad, url)).Posts).Reactions;
        Assert.Equal((dadId, "👍"), Assert.Single(reactions) is var r ? (r.UserId, r.Emoji) : default);

        // Desafixar devolve-o à lista; só os adultos o fazem.
        Assert.Equal(HttpStatusCode.Forbidden, (await child.PutAsJsonAsync($"{url}/{announcement.Id}/pin", new PinRequest(false))).StatusCode);
        (await dad.PutAsJsonAsync($"{url}/{announcement.Id}/pin", new PinRequest(false))).EnsureSuccessStatusCode();
        var after = await PageAsync(dad, url);
        Assert.Empty(after.Pinned);
        // No relógio fixo dos testes as duas têm a mesma hora: a ordem entre elas é a do id.
        Assert.Equal(new HashSet<Guid> { announcement.Id, hello.Id }, after.Posts.Select(p => p.Id).ToHashSet());
    }

    [Fact]
    public async Task Only_the_author_or_an_adult_deletes_a_message_and_repeating_a_post_creates_it_once()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var (dad, _) = await Fase1.MemberAsync(factory, mum, household, "Pai", HouseholdRole.Adult);
        var (child, _, _) = await Fase1.ChildProfileAsync(factory, mum, household, "Rita");
        var (guest, _) = await Fase1.MemberAsync(factory, mum, household, "Tia", HouseholdRole.Guest);
        var url = $"/api/households/{household}/wall";

        var id = Guid.NewGuid();
        var first = await SendAsync(dad, url, text: "Comprei pão", id: id);
        var again = await SendAsync(dad, url, text: "Comprei pão", id: id);
        var empty = await SendAsync(dad, url, text: "   ");
        var tooLong = await SendAsync(dad, url, text: new string('a', 1001));
        var guestDeletes = await guest.DeleteAsync($"{url}/{id}");
        var childDeletes = await child.DeleteAsync($"{url}/{id}");
        var mumDeletes = await mum.DeleteAsync($"{url}/{id}");
        var mine = await PostAsync(guest, url, text: "Obrigada pelo jantar");
        var guestDeletesOwn = await guest.DeleteAsync($"{url}/{mine.Id}");

        Assert.Equal(HttpStatusCode.Created, first.StatusCode);
        Assert.Equal(HttpStatusCode.OK, again.StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, empty.StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, tooLong.StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, guestDeletes.StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, childDeletes.StatusCode);
        Assert.Equal(HttpStatusCode.NoContent, mumDeletes.StatusCode);
        Assert.Equal(HttpStatusCode.NoContent, guestDeletesOwn.StatusCode);
        Assert.Empty((await PageAsync(mum, url)).Posts);
    }

    [Fact]
    public async Task Photos_lose_their_metadata_are_seen_only_by_the_household_and_are_exported()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var (dad, _) = await Fase1.MemberAsync(factory, mum, household, "Pai", HouseholdRole.Adult);
        var (other, _, otherHousehold) = await Fase1.HouseholdAsync(factory, "Outra casa");
        var url = $"/api/households/{household}/wall";

        var withPhoto = await PostAsync(dad, url, text: "O jardim", photo: PhotoProofTests.Jpeg);
        var notAPhoto = await SendAsync(dad, url, photo: "não sou uma foto"u8.ToArray());
        var asMum = await mum.GetAsync($"{url}/{withPhoto.Id}/photo");
        var fromOtherHouse = await other.GetAsync($"/api/households/{otherHousehold}/wall/{withPhoto.Id}/photo");
        var stranger = await other.GetAsync($"{url}/{withPhoto.Id}/photo");
        var exported = JsonDocument.Parse(await (await dad.GetAsync("/api/account/export")).Content.ReadAsStringAsync());

        Assert.True(withPhoto.HasPhoto);
        Assert.Equal(HttpStatusCode.BadRequest, notAPhoto.StatusCode);
        Assert.Equal(HttpStatusCode.OK, asMum.StatusCode);
        Assert.Equal("image/jpeg", asMum.Content.Headers.ContentType!.MediaType);
        Assert.Equal(HttpStatusCode.NotFound, fromOtherHouse.StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, stranger.StatusCode);
        var exportedPost = Assert.Single(exported.RootElement.GetProperty("Mural").EnumerateArray());
        Assert.Equal("O jardim", exportedPost.GetProperty("Mensagem").GetString());
        Assert.Equal("image/jpeg", exportedPost.GetProperty("Fotografia").GetProperty("Tipo").GetString());
    }

    [Fact]
    public async Task Leaving_the_household_takes_the_messages_and_reactions_and_today_shows_the_wall()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var (dad, dadId) = await Fase1.MemberAsync(factory, mum, household, "Pai", HouseholdRole.Adult);
        var url = $"/api/households/{household}/wall";

        var mine = await PostAsync(mum, url, text: "Jantar às 20h", pinned: true);
        await PostAsync(dad, url, text: "Levo a sobremesa");
        await dad.PutAsJsonAsync($"{url}/{mine.Id}/reaction", new ReactionRequest("👍"));
        var today = JsonDocument.Parse(await (await mum.GetAsync($"/api/households/{household}/today")).Content.ReadAsStringAsync());
        Assert.Equal("Jantar às 20h", today.RootElement.GetProperty("wall").GetProperty("pinned")[0].GetProperty("text").GetString());
        Assert.Equal("Levo a sobremesa", today.RootElement.GetProperty("wall").GetProperty("posts")[0].GetProperty("text").GetString());

        (await mum.DeleteAsync($"/api/households/{household}/members/{dadId}")).EnsureSuccessStatusCode();
        var page = await PageAsync(mum, url);

        Assert.Empty(page.Posts);
        Assert.Empty(Assert.Single(page.Pinned).Reactions);
    }

    private static async Task<WallPageDto> PageAsync(HttpClient client, string url) =>
        (await client.GetFromJsonAsync<WallPageDto>(url, TestJson.Options))!;

    private static async Task<WallPostDto> PostAsync(
        HttpClient client, string url, string? text = null, bool pinned = false, byte[]? photo = null)
    {
        var response = await SendAsync(client, url, text, pinned, photo);
        Assert.Equal(HttpStatusCode.Created, response.StatusCode);
        return (await response.Content.ReadFromJsonAsync<WallPostDto>(TestJson.Options))!;
    }

    private static Task<HttpResponseMessage> SendAsync(
        HttpClient client, string url, string? text = null, bool pinned = false, byte[]? photo = null, Guid? id = null)
    {
        var content = new MultipartFormDataContent();
        if (text is not null)
        {
            content.Add(new StringContent(text), "text");
        }

        if (pinned)
        {
            content.Add(new StringContent("true"), "pinned");
        }

        if (id is not null)
        {
            content.Add(new StringContent(id.Value.ToString()), "id");
        }

        if (photo is not null)
        {
            content.Add(new ByteArrayContent(photo), "photo", "foto.jpg");
        }

        return client.PostAsync(url, content);
    }
}
