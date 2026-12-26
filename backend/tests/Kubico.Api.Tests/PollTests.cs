using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using Kubico.Api.Notifications;
using Kubico.Api.Polls;
using Kubico.Domain.Households;
using Microsoft.Extensions.DependencyInjection;

namespace Kubico.Api.Tests;

/// <summary>As votações rápidas: perguntar, votar (uma vez por pessoa), fechar e saber o resultado.</summary>
public class PollTests(KubicoApiFactory factory) : IClassFixture<KubicoApiFactory>
{
    [Fact]
    public async Task Everyone_asks_and_votes_and_only_the_author_and_the_adults_close_or_delete()
    {
        var (mum, auth, household) = await Fase1.HouseholdAsync(factory);
        var (dad, _) = await Fase1.MemberAsync(factory, mum, household, "Pai", HouseholdRole.Adult);
        var (child, childId, _) = await Fase1.ChildProfileAsync(factory, mum, household, "Rita");
        var (other, _, _) = await Fase1.ChildProfileAsync(factory, mum, household, "Tomás");
        var (stranger, _) = await factory.CreateUserAsync("Vizinho");
        var url = $"/api/households/{household}/polls";

        var id = Guid.NewGuid();
        var request = new PollRequest(id, " O que jantamos? ", ["Piza", " Sopa ", "", "Massa"]);
        Assert.Equal(HttpStatusCode.Created, (await child.PostAsJsonAsync(url, request)).StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await child.PostAsJsonAsync(url, request)).StatusCode);
        Assert.Equal(1, await CountAsync(mum, "Rita pergunta: O que jantamos?"));
        Assert.Equal(0, await CountAsync(child, "Rita pergunta"));

        Assert.Equal(HttpStatusCode.OK, (await VoteAsync(mum, url, id, 1)).StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await VoteAsync(dad, url, id, 1)).StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await VoteAsync(child, url, id, 0)).StatusCode);
        // Mudar de ideias troca o voto; vazio tira-o.
        Assert.Equal(HttpStatusCode.OK, (await VoteAsync(mum, url, id, 0)).StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await VoteAsync(dad, url, id)).StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, (await VoteAsync(dad, url, id, 0, 1)).StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, (await VoteAsync(dad, url, id, 3)).StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, (await VoteAsync(dad, url, id, -1)).StatusCode);

        var poll = Assert.Single(await ListAsync(dad, url));
        Assert.Equal(("O que jantamos?", true), (poll.Question, poll.IsOpen));
        Assert.Equal(["Piza", "Sopa", "Massa"], poll.Options);
        Assert.Equal(
            new HashSet<(Guid, int)> { (auth.User.Id, 0), (childId, 0) },
            poll.Votes.Select(v => (v.UserId, v.Choices.Single())).ToHashSet());

        // Quem não é da casa não sabe que existe; outra criança não a fecha nem a apaga.
        Assert.Equal(HttpStatusCode.NotFound, (await stranger.GetAsync(url)).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await VoteAsync(stranger, url, id, 0)).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await other.PostAsync($"{url}/{id}/close", null)).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await other.DeleteAsync($"{url}/{id}")).StatusCode);

        Assert.Equal(HttpStatusCode.OK, (await child.PostAsync($"{url}/{id}/close", null)).StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await mum.PostAsync($"{url}/{id}/close", null)).StatusCode);
        Assert.Equal(HttpStatusCode.Conflict, (await VoteAsync(dad, url, id, 2)).StatusCode);
        Assert.Equal(1, await CountAsync(dad, "Ganhou «Piza», com 2 votos."));
        Assert.Contains("O que jantamos?", await dad.GetStringAsync($"/api/households/{household}/today"));

        Assert.Equal(HttpStatusCode.NoContent, (await dad.DeleteAsync($"{url}/{id}")).StatusCode);
        Assert.Empty(await ListAsync(dad, url));
        Assert.Equal(0, await CountAsync(dad, "O que jantamos?"));
    }

    [Fact]
    public async Task Bad_polls_are_refused_and_multiple_choice_accepts_several_answers()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var url = $"/api/households/{household}/polls";
        var now = factory.Clock.GetUtcNow();
        foreach (var bad in new PollRequest[]
        {
            new(null, " ", ["a", "b"]), new(null, "Q?", ["a", " "]), new(null, "Q?", ["a", "A"]),
            new(null, "Q?", [.. Enumerable.Range(0, 11).Select(i => $"r{i}")]), new(null, "Q?", ["a", new string('x', 81)]),
            new(null, "Q?", ["a", "b"], ClosesAt: now.AddMinutes(-1)), new(null, "Q?", ["a", "b"], ClosesAt: now.AddDays(31)),
        })
        {
            Assert.Equal(HttpStatusCode.BadRequest, (await mum.PostAsJsonAsync(url, bad)).StatusCode);
        }

        var id = Guid.NewGuid();
        await mum.PostAsJsonAsync(url, new PollRequest(id, "Que dias dão?", ["Sexta", "Sábado", "Domingo"], MultipleChoice: true));
        (await VoteAsync(mum, url, id, 2, 0, 2)).EnsureSuccessStatusCode();
        Assert.Equal([0, 2], Assert.Single(Assert.Single(await ListAsync(mum, url)).Votes).Choices);
        // Numa casa com uma só pessoa não há a quem dizer o resultado, mas fecha.
        (await mum.PostAsync($"{url}/{id}/close", null)).EnsureSuccessStatusCode();
        Assert.False(Assert.Single(await ListAsync(mum, url)).IsOpen);
    }

    [Fact]
    public async Task Votes_at_the_same_time_leave_one_vote_and_closing_twice_tells_the_result_once()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var (dad, _) = await Fase1.MemberAsync(factory, mum, household, "Pai", HouseholdRole.Adult);
        var url = $"/api/households/{household}/polls";
        var id = Guid.NewGuid();
        await mum.PostAsJsonAsync(url, new PollRequest(id, "Filme?", ["A", "B"]));

        var votes = await Task.WhenAll(Enumerable.Range(0, 8).Select(i => VoteAsync(mum, url, id, i % 2)));
        Assert.All(votes, r => Assert.True(r.StatusCode is HttpStatusCode.OK or HttpStatusCode.Conflict, r.StatusCode.ToString()));
        Assert.Single(Assert.Single(await ListAsync(mum, url)).Votes);

        var closes = await Task.WhenAll(Enumerable.Range(0, 6).Select(_ => mum.PostAsync($"{url}/{id}/close", null)));
        Assert.All(closes, r => Assert.True(r.StatusCode is HttpStatusCode.OK or HttpStatusCode.Conflict, r.StatusCode.ToString()));
        Assert.Equal(1, await CountAsync(dad, "Votação fechada: Filme?"));
    }

    [Fact]
    public async Task The_deadline_closes_the_poll_and_tells_everyone_once_and_leaving_takes_the_votes()
    {
        await using var own = new KubicoApiFactory();
        var (mum, _, household) = await Fase1.HouseholdAsync(own);
        var (dad, dadId) = await Fase1.MemberAsync(own, mum, household, "Pai", HouseholdRole.Adult);
        var url = $"/api/households/{household}/polls";
        var id = Guid.NewGuid();
        await mum.PostAsJsonAsync(url, new PollRequest(id, "Praia ou campo?", ["Praia", "Campo"], ClosesAt: own.Clock.GetUtcNow().AddMinutes(5)));
        await VoteAsync(mum, url, id, 0);
        await VoteAsync(dad, url, id, 1);
        await RunAsync();
        Assert.True(Assert.Single(await ListAsync(mum, url)).IsOpen);

        own.Clock.SetUtcNow(own.Clock.GetUtcNow().AddMinutes(6));
        // Já não aceita votos, mesmo antes de o servidor a fechar.
        Assert.Equal(HttpStatusCode.Conflict, (await VoteAsync(mum, url, id, 1)).StatusCode);
        await RunAsync();
        await RunAsync();
        Assert.Equal(1, await CountAsync(mum, "Empate: Praia, Campo"));
        Assert.Equal(1, await CountAsync(dad, "Empate: Praia, Campo"));

        (await mum.DeleteAsync($"/api/households/{household}/members/{dadId}")).EnsureSuccessStatusCode();
        Assert.Single(Assert.Single(await ListAsync(mum, url)).Votes);
        Assert.Contains("Praia ou campo?", await mum.GetStringAsync("/api/account/export"));

        async Task RunAsync()
        {
            await using var scope = own.Services.CreateAsyncScope();
            await scope.ServiceProvider.GetRequiredService<ReminderService>().RunAsync(default);
        }
    }

    private static Task<HttpResponseMessage> VoteAsync(HttpClient client, string url, Guid id, params int[] choices) =>
        client.PutAsJsonAsync($"{url}/{id}/vote", new VoteRequest([.. choices]));

    private static async Task<List<PollDto>> ListAsync(HttpClient client, string url) =>
        (await client.GetFromJsonAsync<List<PollDto>>(url, TestJson.Options))!;

    /// <summary>Quantos avisos desta pessoa têm este texto (no título ou no corpo).</summary>
    private static async Task<int> CountAsync(HttpClient client, string text)
    {
        using var json = JsonDocument.Parse(await client.GetStringAsync("/api/notifications"));
        var items = json.RootElement.ValueKind == JsonValueKind.Array
            ? json.RootElement
            : json.RootElement.EnumerateObject().First(p => p.Value.ValueKind == JsonValueKind.Array).Value;
        return items.EnumerateArray().Count(n =>
            n.GetProperty("title").GetString()!.Contains(text)
            || (n.TryGetProperty("body", out var body) && (body.GetString() ?? "").Contains(text)));
    }
}
