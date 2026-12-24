using System.Net;
using System.Net.Http.Json;
using Kubico.Api.Budget;
using Kubico.Api.Expenses;
using Kubico.Domain.Budget;
using Kubico.Domain.Households;
using Kubico.Domain.Notifications;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;

namespace Kubico.Api.Tests;

/// <summary>Orçamento do mês (limites e alertas) e poupança (objetivos da família e mealheiros).</summary>
public class BudgetTests(KubicoApiFactory factory) : IClassFixture<KubicoApiFactory>
{
    [Fact]
    public async Task Spending_is_summed_by_category_and_managers_are_warned_once_at_80_and_100_percent()
    {
        var (mum, mumAuth, household) = await Fase1.HouseholdAsync(factory);
        var mumId = mumAuth.User.Id;
        var (dad, dadId) = await Fase1.MemberAsync(factory, mum, household, "Pai", HouseholdRole.Adult);
        var (child, _, _) = await Fase1.ChildProfileAsync(factory, mum, household, "Rita");
        var (stranger, _) = await factory.CreateUserAsync("Vizinho");
        var url = $"/api/households/{household}";
        var today = factory.Today;

        // Os adultos gerem as Despesas por omissão; um convidado não muda os limites.
        var (guest, _) = await Fase1.MemberAsync(factory, mum, household, "Avó", HouseholdRole.Guest);
        Assert.Equal(HttpStatusCode.Forbidden, (await guest.PutAsJsonAsync($"{url}/budget/limits",
            new SaveLimitsRequest([new LimitRequest(SpendingCategory.Groceries, 10000)]))).StatusCode);
        (await mum.PutAsJsonAsync($"{url}/budget/limits",
            new SaveLimitsRequest([new LimitRequest(SpendingCategory.Groceries, 10000), new LimitRequest(SpendingCategory.Leisure, 5000)]))).EnsureSuccessStatusCode();

        async Task Spend(HttpClient who, Guid payer, int cents, string? category) =>
            (await who.PostAsJsonAsync($"{url}/expenses", new SaveExpenseRequest("Compra", cents, payer, today, category))).EnsureSuccessStatusCode();
        await Spend(dad, dadId, 5000, "Groceries");
        await Spend(dad, dadId, 3500, "Groceries");   // 85 %: alerta dos 80 %
        await Spend(dad, dadId, 500, "Groceries");    // 90 %: nada de novo
        await Spend(dad, dadId, 2000, "Groceries");   // 110 %: alerta do limite
        await Spend(dad, dadId, 700, null);           // sem categoria: "Outros"
        var wrong = await dad.PostAsJsonAsync($"{url}/expenses", new SaveExpenseRequest("Compra", 100, dadId, today, "Gelados"));
        Assert.Equal(HttpStatusCode.BadRequest, wrong.StatusCode);

        var budget = (await mum.GetFromJsonAsync<BudgetDto>($"{url}/budget", TestJson.Options))!;
        Assert.Equal(11700, budget.SpentCents);
        Assert.Equal(15000, budget.LimitCents);
        Assert.Equal(new CategorySpendingDto(SpendingCategory.Groceries, 11000, 10000), budget.Categories[0]);
        Assert.Contains(new CategorySpendingDto(SpendingCategory.Leisure, 0, 5000), budget.Categories);
        Assert.Contains(new CategorySpendingDto(SpendingCategory.Other, 700, null), budget.Categories);

        await using (var scope = factory.Services.CreateAsyncScope())
        {
            var alerts = await scope.ServiceProvider.GetRequiredService<KubicoDbContext>().Notifications.AsNoTracking()
                .Where(n => n.HouseholdId == household && n.Kind == NotificationKind.BudgetAlert)
                .ToListAsync();
            Assert.All(alerts, a => Assert.Equal(mumId, a.UserId));
            Assert.Equal(["Orçamento de Supermercado: já vão 85 % do mês", "Orçamento de Supermercado: passou o limite do mês"],
                alerts.OrderBy(a => a.Title.Contains("passou")).Select(a => a.Title));
        }

        // Quem não vê as Despesas não vê o orçamento.
        Assert.Equal(HttpStatusCode.Forbidden, (await child.GetAsync($"{url}/budget")).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await stranger.GetAsync($"{url}/budget")).StatusCode);
        var past = (await mum.GetFromJsonAsync<BudgetDto>($"{url}/budget?month={today.AddMonths(-1):yyyy-MM}", TestJson.Options))!;
        Assert.Equal(0, past.SpentCents);
    }

    [Fact]
    public async Task Family_goals_and_a_childs_jar_grow_with_deposits_never_go_below_zero_and_the_child_sees_only_theirs()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var (dad, _) = await Fase1.MemberAsync(factory, mum, household, "Pai", HouseholdRole.Adult);
        var (child, childId, _) = await Fase1.ChildProfileAsync(factory, mum, household, "Rita");
        var url = $"/api/households/{household}/savings";

        var trip = Guid.NewGuid();
        var created = await mum.PostAsJsonAsync(url, new SaveGoalRequest(trip, "Férias no Algarve", 150000));
        Assert.Equal(HttpStatusCode.Created, created.StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await mum.PostAsJsonAsync(url, new SaveGoalRequest(trip, "Férias no Algarve", 150000))).StatusCode);
        var jar = (await (await mum.PostAsJsonAsync(url, new SaveGoalRequest(null, "Bicicleta", 12000, childId))).Content
            .ReadFromJsonAsync<SavingsGoalDto>(TestJson.Options))!;

        var deposit = Guid.NewGuid();
        await dad.PostAsJsonAsync($"{url}/{trip}/movements", new MovementRequest(deposit, 20000, "Subsídio"));
        await dad.PostAsJsonAsync($"{url}/{trip}/movements", new MovementRequest(deposit, 20000, "Subsídio"));
        await mum.PostAsJsonAsync($"{url}/{jar.Id}/movements", new MovementRequest(null, 500, "Da mesada"));
        var tooMuch = await mum.PostAsJsonAsync($"{url}/{jar.Id}/movements", new MovementRequest(null, -600));
        Assert.Equal(HttpStatusCode.BadRequest, tooMuch.StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await child.PostAsJsonAsync($"{url}/{jar.Id}/movements", new MovementRequest(null, 100))).StatusCode);

        var all = (await mum.GetFromJsonAsync<List<SavingsGoalDto>>(url, TestJson.Options))!;
        Assert.Equal(["Férias no Algarve", "Bicicleta"], all.Select(g => g.Name));
        Assert.Equal(20000, all[0].SavedCents);
        Assert.Equal(500, all[1].SavedCents);

        // A criança vê só o seu mealheiro, mesmo sem ver as Despesas.
        var mine = Assert.Single((await child.GetFromJsonAsync<List<SavingsGoalDto>>(url, TestJson.Options))!);
        Assert.Equal(jar.Id, mine.Id);
        Assert.Equal("Da mesada", Assert.Single(mine.Recent).Note);

        // Tirar a criança da casa leva o mealheiro.
        (await mum.DeleteAsync($"/api/households/{household}/members/{childId}")).EnsureSuccessStatusCode();
        Assert.Single((await mum.GetFromJsonAsync<List<SavingsGoalDto>>(url, TestJson.Options))!);
    }

    [Fact]
    public async Task Withdrawals_at_the_same_time_never_take_more_than_was_saved()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var url = $"/api/households/{household}/savings";
        var goal = Guid.NewGuid();
        await mum.PostAsJsonAsync(url, new SaveGoalRequest(goal, "Férias", 10000));
        await mum.PostAsJsonAsync($"{url}/{goal}/movements", new MovementRequest(null, 1000));
        var results = await Task.WhenAll(Enumerable.Range(0, 8).Select(_ =>
            mum.PostAsJsonAsync($"{url}/{goal}/movements", new MovementRequest(null, -1000))));
        Assert.Single(results, r => r.StatusCode == HttpStatusCode.OK);
        Assert.All(results, r => Assert.True(r.StatusCode is HttpStatusCode.OK or HttpStatusCode.Conflict or HttpStatusCode.BadRequest));
        Assert.Equal(0, Assert.Single((await mum.GetFromJsonAsync<List<SavingsGoalDto>>(url, TestJson.Options))!).SavedCents);
    }
}
