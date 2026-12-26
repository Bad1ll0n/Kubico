using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using Kubico.Api.Households;
using Kubico.Domain.Households;

namespace Kubico.Api.Tests;

/// <summary>"Cheguei bem": cada um avisa que chegou, a casa recebe o aviso e vê quem chegou hoje.</summary>
public class CheckInTests(KubicoApiFactory factory) : IClassFixture<KubicoApiFactory>
{
    [Fact]
    public async Task A_check_in_tells_the_household_and_today_shows_the_latest_one_of_each_person()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var (child, childId, _) = await Fase1.ChildProfileAsync(factory, mum, household, "Rita");
        var (dad, dadId) = await Fase1.MemberAsync(factory, mum, household, "Pai", HouseholdRole.Adult);
        var (stranger, _) = await factory.CreateUserAsync("Vizinho");
        var url = $"/api/households/{household}/check-ins";

        var id = Guid.NewGuid();
        var first = await child.PostAsJsonAsync(url, new CheckInRequest(id, CheckInPlace.School));
        var repeated = await child.PostAsJsonAsync(url, new CheckInRequest(id, CheckInPlace.School));
        await child.PostAsJsonAsync(url, new CheckInRequest(null, CheckInPlace.Other, "Natação"));
        await dad.PostAsJsonAsync(url, new CheckInRequest(null, CheckInPlace.Work));
        var noPlaceName = await dad.PostAsJsonAsync(url, new CheckInRequest(null, CheckInPlace.Other, "  "));
        var today = (await mum.GetFromJsonAsync<List<CheckInDto>>(url, TestJson.Options))!;

        Assert.Equal(HttpStatusCode.Created, first.StatusCode);
        Assert.Equal(HttpStatusCode.OK, repeated.StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, noPlaceName.StatusCode);
        Assert.Equal(2, today.Count);
        // Uma por pessoa: a mais recente (no relógio fixo dos testes as duas da Rita têm a mesma hora).
        Assert.Contains(today.Single(c => c.UserId == childId).Place, new[] { CheckInPlace.School, CheckInPlace.Other });
        Assert.Equal(CheckInPlace.Work, today.Single(c => c.UserId == dadId).Place);

        // Os outros recebem o aviso, uma vez por chegada (repetir o pedido não avisa outra vez); quem avisou não.
        var mumNotifications = await (await mum.GetAsync("/api/notifications")).Content.ReadAsStringAsync();
        Assert.Contains("Rita chegou à escola", mumNotifications);
        Assert.Contains("Rita chegou: Natação", mumNotifications);
        Assert.Single(System.Text.RegularExpressions.Regex.Matches(mumNotifications, "Rita chegou à escola"));
        Assert.DoesNotContain("Rita chegou", await (await child.GetAsync("/api/notifications")).Content.ReadAsStringAsync());

        // O Hoje traz quem chegou; quem não é da casa não vê nada.
        var bundle = JsonDocument.Parse(await (await dad.GetAsync($"/api/households/{household}/today")).Content.ReadAsStringAsync());
        Assert.Equal(2, bundle.RootElement.GetProperty("checkIns").GetArrayLength());
        Assert.Equal(HttpStatusCode.NotFound, (await stranger.GetAsync(url)).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await stranger.PostAsJsonAsync(url, new CheckInRequest(null, CheckInPlace.Home))).StatusCode);
    }

    [Fact]
    public async Task Someone_can_be_asked_to_check_in_and_leaving_takes_the_check_ins()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var (dad, dadId) = await Fase1.MemberAsync(factory, mum, household, "Pai", HouseholdRole.Adult);
        var (_, strangerAuth) = await factory.CreateUserAsync("Vizinho");
        var url = $"/api/households/{household}/check-ins";

        var asked = await mum.PostAsJsonAsync($"{url}/ask", new AskToCheckInRequest(dadId, "Lisboa"));
        var notInHouse = await mum.PostAsJsonAsync($"{url}/ask", new AskToCheckInRequest(strangerAuth.User.Id));
        Assert.Equal(HttpStatusCode.NoContent, asked.StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, notInHouse.StatusCode);
        Assert.Contains("Mãe pede-te para avisares quando chegares: Lisboa",
            await (await dad.GetAsync("/api/notifications")).Content.ReadAsStringAsync());

        await dad.PostAsJsonAsync(url, new CheckInRequest(null, CheckInPlace.Home));
        (await mum.DeleteAsync($"/api/households/{household}/members/{dadId}")).EnsureSuccessStatusCode();
        Assert.Empty((await mum.GetFromJsonAsync<List<CheckInDto>>(url, TestJson.Options))!);
    }
}
