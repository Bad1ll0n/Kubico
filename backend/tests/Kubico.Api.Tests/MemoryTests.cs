using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using Kubico.Api.Wall;
using Kubico.Domain.Households;

namespace Kubico.Api.Tests;

/// <summary>O álbum da família e o "neste dia": as fotografias do mural e as memórias antigas com a sua data.</summary>
public class MemoryTests(KubicoApiFactory factory) : IClassFixture<KubicoApiFactory>
{
    [Fact]
    public async Task Old_memories_go_to_the_album_and_not_to_the_wall_and_come_back_on_their_day()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var (child, _, _) = await Fase1.ChildProfileAsync(factory, mum, household, "Rita");
        var (stranger, _) = await factory.CreateUserAsync("Vizinho");
        var home = $"/api/households/{household}";
        var lastYear = factory.Today.AddYears(-1);
        var anotherDay = factory.Today.AddDays(-400);

        var birthday = await PostAsync(mum, home, "Os anos da avó", lastYear, PhotoProofTests.Jpeg);
        var beach = await PostAsync(child, home, "A praia", anotherDay);
        var today = await PostAsync(child, home, "O bolo de hoje", null, PhotoProofTests.Jpeg);
        await PostAsync(mum, home, "Comprem leite", null);

        // O álbum: pela data em que aconteceram; a mensagem só com texto não é uma memória.
        var album = (await mum.GetFromJsonAsync<MemoryPageDto>($"{home}/memories", TestJson.Options))!;
        Assert.Equal([today.Id, birthday.Id, beach.Id], album.Memories.Select(m => m.Id));
        Assert.Equal([factory.Today, lastYear, anotherDay], album.Memories.Select(m => m.MemoryDate!.Value));
        Assert.False(album.HasMore);
        Assert.Empty((await mum.GetFromJsonAsync<MemoryPageDto>($"{home}/memories?skip=3", TestJson.Options))!.Memories);

        // No mural só está o que lá se pôs.
        var wall = (await mum.GetFromJsonAsync<WallPageDto>($"{home}/wall", TestJson.Options))!;
        Assert.Equal(new HashSet<string?> { "O bolo de hoje", "Comprem leite" }, wall.Posts.Select(p => p.Text).ToHashSet());

        // No Hoje, a de há um ano.
        Assert.Equal([birthday.Id], await TodayAsync(child, home));

        // As fotografias, reações e apagar são os do mural; uma memória não se fixa.
        Assert.Equal(HttpStatusCode.OK, (await child.GetAsync($"{home}/wall/{birthday.Id}/photo")).StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await child.PutAsJsonAsync($"{home}/wall/{birthday.Id}/reaction", new ReactionRequest("❤️"))).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await mum.PutAsJsonAsync($"{home}/wall/{birthday.Id}/pin", new PinRequest(true))).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await child.DeleteAsync($"{home}/wall/{birthday.Id}")).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await stranger.GetAsync($"{home}/memories")).StatusCode);

        Assert.Equal(HttpStatusCode.NoContent, (await mum.DeleteAsync($"{home}/wall/{birthday.Id}")).StatusCode);
        Assert.Empty(await TodayAsync(mum, home));
    }

    [Fact]
    public async Task The_day_must_have_happened_and_repeating_creates_it_once()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var home = $"/api/households/{household}";
        Assert.Equal(HttpStatusCode.BadRequest, (await SendAsync(mum, home, "Amanhã", factory.Today.AddDays(1))).StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, (await SendAsync(mum, home, "Há muito", new DateOnly(1899, 12, 31))).StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, (await SendAsync(mum, home, " ", factory.Today)).StatusCode);

        var id = Guid.NewGuid();
        Assert.Equal(HttpStatusCode.Created, (await SendAsync(mum, home, "Hoje", factory.Today, id: id)).StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await SendAsync(mum, home, "Hoje", factory.Today, id: id)).StatusCode);
        Assert.Single((await mum.GetFromJsonAsync<MemoryPageDto>($"{home}/memories", TestJson.Options))!.Memories);
    }

    [Fact]
    public void The_days_remembered_are_the_same_day_in_other_years_and_one_and_six_months_ago()
    {
        var days = MemoryEndpoints.DaysLike(new DateOnly(2026, 12, 21));
        Assert.Equal([new(2026, 11, 21), new(2026, 6, 21), new(2025, 12, 21), new(2024, 12, 21)], days.Take(4));

        // O 29 de fevereiro lembra-se a 28 nos anos que não o têm, e só nesses.
        Assert.Contains(new DateOnly(2024, 2, 29), MemoryEndpoints.DaysLike(new DateOnly(2027, 2, 28)));
        Assert.DoesNotContain(new DateOnly(2024, 2, 29), MemoryEndpoints.DaysLike(new DateOnly(2028, 2, 28)));
        Assert.Contains(new DateOnly(2024, 2, 29), MemoryEndpoints.DaysLike(new DateOnly(2028, 2, 29)));
        Assert.DoesNotContain(new DateOnly(2027, 2, 28), MemoryEndpoints.DaysLike(new DateOnly(2028, 2, 29)));
        // Há um mês de 31 de março não existe.
        Assert.DoesNotContain(new DateOnly(2027, 2, 28), MemoryEndpoints.DaysLike(new DateOnly(2027, 3, 31)));
    }

    private static async Task<List<Guid>> TodayAsync(HttpClient client, string home)
    {
        using var json = JsonDocument.Parse(await client.GetStringAsync($"{home}/today"));
        return [.. json.RootElement.GetProperty("memories").EnumerateArray().Select(m => m.GetProperty("id").GetGuid())];
    }

    private static async Task<WallPostDto> PostAsync(HttpClient client, string home, string text, DateOnly? happenedOn, byte[]? photo = null)
    {
        var response = await SendAsync(client, home, text, happenedOn, photo);
        Assert.Equal(HttpStatusCode.Created, response.StatusCode);
        return (await response.Content.ReadFromJsonAsync<WallPostDto>(TestJson.Options))!;
    }

    private static Task<HttpResponseMessage> SendAsync(
        HttpClient client, string home, string text, DateOnly? happenedOn, byte[]? photo = null, Guid? id = null)
    {
        var content = new MultipartFormDataContent { { new StringContent(text), "text" } };
        if (happenedOn is { } day)
        {
            content.Add(new StringContent(day.ToString("yyyy-MM-dd")), "happenedOn");
        }

        if (id is not null)
        {
            content.Add(new StringContent(id.Value.ToString()), "id");
        }

        if (photo is not null)
        {
            content.Add(new ByteArrayContent(photo), "photo", "foto.jpg");
        }

        return client.PostAsync($"{home}/wall", content);
    }
}
