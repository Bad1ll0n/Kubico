using System.Net;
using System.Net.Http.Json;
using Kubico.Api.Calendar;
using Kubico.Api.Common;
using Kubico.Api.Expenses;
using Kubico.Api.Households;
using Kubico.Api.Notifications;
using Kubico.Api.Payments;
using Kubico.Domain.Households;
using Kubico.Domain.Notifications;
using Kubico.Domain.Payments;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;

namespace Kubico.Api.Tests;

/// <summary>As datas dos pagamentos e o que não se guarda nos textos (fase 5E).</summary>
public class PaymentScheduleTests
{
    private static RecurringPayment Plan(string first, PaymentUnit unit = PaymentUnit.Month, int interval = 1, DueRule rule = DueRule.FixedDay)
    {
        var payment = new RecurringPayment { Name = "X" };
        payment.Plan(unit, interval, rule, DateOnly.Parse(first));
        return payment;
    }

    private static string Dates(RecurringPayment p, int count) =>
        string.Join(" ", p.Dates(p.FirstDue, p.FirstDue.AddYears(20)).Take(count).Select(d => $"{d:yyyy-MM-dd}"));

    [Theory]
    [InlineData("2027-01-31", 1, "2027-01-31 2027-02-28 2027-03-31 2027-04-30 2027-05-31")]
    [InlineData("2027-01-30", 1, "2027-01-30 2027-02-28 2027-03-30 2027-04-30 2027-05-30")]
    [InlineData("2027-01-29", 1, "2027-01-29 2027-02-28 2027-03-29 2027-04-29 2027-05-29")]
    [InlineData("2027-11-30", 3, "2027-11-30 2028-02-29 2028-05-30 2028-08-30 2028-11-30")]
    public void The_chosen_day_comes_back_after_a_short_month(string first, int interval, string expected) =>
        Assert.Equal(expected, Dates(Plan(first, interval: interval), 5));

    [Fact]
    public void Yearly_on_the_29th_of_February_uses_the_28th_and_returns_on_leap_years() =>
        Assert.Equal("2028-02-29 2029-02-28 2030-02-28 2031-02-28 2032-02-29", Dates(Plan("2028-02-29", PaymentUnit.Year), 5));

    [Fact]
    public void Last_day_and_first_working_day_follow_the_month()
    {
        Assert.Equal("2027-01-31 2027-02-28 2027-03-31 2027-04-30", Dates(Plan("2027-01-15", rule: DueRule.LastDay), 4));
        // 1 de janeiro é feriado (sexta) e 2 e 3 são fim de semana; 1 de maio de 2027 é sábado.
        Assert.Equal("2027-01-04 2027-02-01 2027-03-01 2027-04-01 2027-05-03", Dates(Plan("2026-12-20", rule: DueRule.FirstWorkday), 5));
    }

    [Fact]
    public void Keeping_the_next_date_keeps_the_chosen_day()
    {
        var rent = Plan("2027-01-31");
        rent.Plan(PaymentUnit.Month, 2, DueRule.FixedDay, new DateOnly(2027, 2, 28), sameDate: true);
        Assert.Equal("2027-02-28 2027-04-30 2027-06-30 2027-08-31", Dates(rent, 4));
    }

    [Fact]
    public void Any_window_gives_the_same_dates_as_walking_from_the_start()
    {
        var random = new Random(20261220);
        for (var i = 0; i < 10_000; i++)
        {
            var first = new DateOnly(2020, 1, 1).AddDays(random.Next(3000));
            var plan = Plan($"{first:yyyy-MM-dd}", (PaymentUnit)random.Next(3), random.Next(1, 13), (DueRule)random.Next(3));
            plan.EndDate = random.Next(3) == 0 ? first.AddDays(random.Next(4000)) : null;
            var from = first.AddDays(random.Next(-400, 3000));
            var to = from.AddDays(random.Next(400));
            var all = plan.Dates(plan.FirstDue, to).ToList();

            Assert.Equal(all.Where(d => d >= from), plan.Dates(from, to));
            Assert.Equal(all.Distinct().Order(), all);
        }
    }

    [Theory]
    [InlineData("Conta PT50 0002 0123 1234 5678 9015 4", true)]
    [InlineData("pt50000201231234567890154 da renda", true)]
    [InlineData("cartão 4111 1111 1111 1111", true)]
    [InlineData("O PIN é 4821", true)]
    [InlineData("password: abc1", true)]
    [InlineData("Contrato 2024/00123, ligar 808 200 200", false)]
    [InlineData("Cliente 1234567890", false)]
    [InlineData("Pinheiro 12, renda", false)]
    public void Accounts_cards_and_credentials_are_recognised(string text, bool sensitive) =>
        Assert.Equal(sensitive, SensitiveText.IsIn(text));
}

/// <summary>Pagamentos que se repetem na API (fase 5E): quem vê, pagar uma só vez, mudar o plano, sair da casa.</summary>
public class PaymentTests(KubicoApiFactory factory) : IClassFixture<KubicoApiFactory>
{
    private static string Url(Guid household) => $"/api/households/{household}/payments";

    private static string Occurrence(Guid household, PaymentDto p, DateOnly due) =>
        $"{Url(household)}/{p.Id}/occurrences/{due:yyyy-MM-dd}";

    private static Task<PaymentDto> Create(HttpClient client, Guid household, SavePaymentRequest request) =>
        NotificationTests.Post<PaymentDto>(client, Url(household), request);

    private static async Task<PaymentsOverviewDto> Overview(HttpClient client, Guid household) =>
        (await client.GetFromJsonAsync<PaymentsOverviewDto>(Url(household), TestJson.Options))!;

    private static Task<HttpResponseMessage> Pay(HttpClient client, Guid household, PaymentDto p, DateOnly due, PayRequest? request = null) =>
        client.PostAsJsonAsync($"{Occurrence(household, p, due)}/pay", request ?? new PayRequest(), TestJson.Options);

    private static async Task<ExpensesOverviewDto> Expenses(HttpClient client, Guid household) =>
        (await client.GetFromJsonAsync<ExpensesOverviewDto>($"/api/households/{household}/expenses", TestJson.Options))!;

    [Fact]
    public async Task Paying_a_shared_payment_creates_one_expense_and_undoing_removes_it()
    {
        var (mum, auth, household) = await Fase1.HouseholdAsync(factory);
        var (dad, dadId) = await Fase1.MemberAsync(factory, mum, household, "Pai", HouseholdRole.Adult);
        var today = factory.Today;
        var power = await Create(mum, household, new SavePaymentRequest("Luz", today, 6100, IsVariable: true, SplitWith: [auth.User.Id, dadId]));

        var paid = await Pay(mum, household, power, today, new PayRequest(6250));
        var receipt = (await paid.Content.ReadFromJsonAsync<PaidDto>(TestJson.Options))!;
        var expense = Assert.Single((await Expenses(mum, household)).Expenses);
        var edit = await mum.PutAsJsonAsync($"/api/households/{household}/expenses/{expense.Id}",
            new SaveExpenseRequest("Outra", 1, dadId, today), TestJson.Options);
        var remove = await mum.DeleteAsync($"/api/households/{household}/expenses/{expense.Id}");
        var due = (await Overview(dad, household)).Due;

        Assert.Equal([3125, 3125], receipt.ShareCents!);
        Assert.Equal((6250, "Luz", auth.User.Id), (expense.AmountCents, expense.Description, expense.PaidByUserId));
        Assert.Equal((HttpStatusCode.Conflict, HttpStatusCode.Conflict), (edit.StatusCode, remove.StatusCode));
        Assert.DoesNotContain(due, d => d.DueDate == today);

        (await mum.DeleteAsync($"{Occurrence(household, power, today)}/pay")).EnsureSuccessStatusCode();
        (await mum.DeleteAsync($"{Occurrence(household, power, today)}/pay")).EnsureSuccessStatusCode();

        Assert.Empty((await Expenses(mum, household)).Expenses);
        var back = (await Overview(dad, household)).Due.Single(d => d.DueDate == today);
        Assert.Equal((6250, false, DueState.Upcoming), (back.AmountCents!.Value, back.IsEstimate, back.State));
    }

    [Fact]
    public async Task Twenty_simultaneous_taps_pay_once_and_repeating_the_same_request_gives_the_same_answer()
    {
        var (mum, auth, household) = await Fase1.HouseholdAsync(factory);
        var (_, dadId) = await Fase1.MemberAsync(factory, mum, household, "Pai", HouseholdRole.Adult);
        var rent = await Create(mum, household, new SavePaymentRequest("Renda", factory.Today, 75000, SplitWith: [auth.User.Id, dadId]));

        var answers = await Fase1.ParallelAsync(20, _ => Pay(mum, household, rent, factory.Today, new PayRequest(RequestId: Guid.NewGuid())));

        Assert.Single(answers, HttpStatusCode.OK);
        Assert.Equal(19, answers.Count(a => a == HttpStatusCode.Conflict));
        Assert.Single((await Expenses(mum, household)).Expenses);

        var next = (await Overview(mum, household)).Payments.Single().NextDue!.Value;
        var same = new PayRequest(RequestId: Guid.NewGuid());
        var repeated = await Fase1.ParallelAsync(5, _ => Pay(mum, household, rent, next, same));
        Assert.All(repeated, r => Assert.Equal(HttpStatusCode.OK, r));
        Assert.Equal(2, (await Expenses(mum, household)).Expenses.Count);
        Assert.Equal(AlreadyPaidTitle, (await Fase1.ProblemAsync(await Pay(mum, household, rent, next))).Title);
    }

    private const string AlreadyPaidTitle = PaymentEndpoints.AlreadyPaid;

    [Fact]
    public async Task A_personal_payment_exists_only_for_its_owner()
    {
        var (mum, auth, household) = await Fase1.HouseholdAsync(factory);
        var (dad, dadId) = await Fase1.MemberAsync(factory, mum, household, "Pai", HouseholdRole.Adult);
        var today = factory.Today;
        var secret = await Create(dad, household,
            new SavePaymentRequest("SEGREDO-7f3a", today, 2990, IsPersonal: true, SplitWith: [auth.User.Id], ResponsibleUserId: auth.User.Id));
        (await Pay(dad, household, secret, today)).EnsureSuccessStatusCode();

        // Nem o administrador: nem na lista, nem nos totais, nem por nenhum outro lado.
        foreach (var path in new[]
        {
            Url(household), $"/api/households/{household}/today", $"/api/households/{household}/activity", $"/api/households/{household}/expenses",
            $"/api/households/{household}/events?from={today:yyyy-MM-dd}&to={today.AddDays(40):yyyy-MM-dd}", "/api/account/export",
        })
        {
            Assert.DoesNotContain("SEGREDO", await (await mum.GetAsync(path)).Content.ReadAsStringAsync());
        }

        Assert.Equal(0, (await Overview(mum, household)).YearlyCents);
        Assert.Equal(2990 * 12, (await Overview(dad, household)).YearlyCents);
        Assert.Equal(HttpStatusCode.NotFound, (await mum.GetAsync($"{Url(household)}/{secret.Id}/history")).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await mum.DeleteAsync($"{Url(household)}/{secret.Id}")).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await Pay(mum, household, secret, today)).StatusCode);
        // Um id já usado num pagamento pessoal não o mostra a quem o repetir.
        var probe = await mum.PostAsJsonAsync(Url(household), new SavePaymentRequest("Outro", today, 100, Id: secret.Id), TestJson.Options);
        Assert.Equal(HttpStatusCode.Conflict, probe.StatusCode);
        Assert.Contains("SEGREDO", await (await dad.GetAsync("/api/account/export")).Content.ReadAsStringAsync());
        Assert.Equal(dadId, secret.ResponsibleUserId ?? dadId);
        Assert.Empty(secret.SplitWith);
    }

    [Fact]
    public async Task Children_never_see_payments_guests_see_what_they_split_and_strangers_get_404()
    {
        var (mum, auth, household) = await Fase1.HouseholdAsync(factory);
        var (child, childId, _) = await Fase1.ChildProfileAsync(factory, mum, household, "Rita");
        var (guest, guestId) = await Fase1.MemberAsync(factory, mum, household, "Rui", HouseholdRole.Guest);
        await Fase1.OpenExpensesToGuestsAsync(mum, household);
        var (stranger, _, _) = await Fase1.HouseholdAsync(factory);
        var today = factory.Today;
        // Mesmo que a casa abra as Despesas às crianças.
        (await mum.PutAsJsonAsync($"/api/households/{household}/permissions", new SavePermissionsRequest(
            [PermissionTests.Role(HouseholdRole.Child, (HouseholdModule.Expenses, ModuleAccess.Manage))]), TestJson.Options)).EnsureSuccessStatusCode();
        var rent = await Create(mum, household, new SavePaymentRequest("Renda", today, 75000));
        var internet = await Create(mum, household, new SavePaymentRequest("Internet", today, 4000, SplitWith: [auth.User.Id, guestId]));

        Assert.Equal(HttpStatusCode.Forbidden, (await child.GetAsync(Url(household))).StatusCode);
        Assert.DoesNotContain("Renda", await child.GetStringAsync($"/api/households/{household}/today"));
        Assert.Equal(HttpStatusCode.NotFound, (await stranger.GetAsync(Url(household))).StatusCode);
        Assert.Equal(["Internet"], (await Overview(guest, household)).Payments.Select(p => p.Name));
        Assert.Equal(HttpStatusCode.NotFound, (await Pay(guest, household, rent, today)).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await Pay(guest, household, internet, today)).StatusCode);
        (await Pay(mum, household, rent, today)).EnsureSuccessStatusCode();
        Assert.DoesNotContain("Renda", await guest.GetStringAsync($"/api/households/{household}/activity"));
        var withChild = await mum.PostAsJsonAsync(Url(household), new SavePaymentRequest("X", today, 100, SplitWith: [childId]), TestJson.Options);
        Assert.Equal(HttpStatusCode.BadRequest, withChild.StatusCode);
    }

    [Fact]
    public async Task Changing_the_plan_keeps_what_is_overdue_and_what_was_paid_and_applies_from_now_on()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var today = factory.Today;
        var weekly = new SavePaymentRequest("Limpeza", today.AddDays(-14), 3000, Unit: PaymentUnit.Week);
        var cleaning = await Create(mum, household, weekly);
        (await Pay(mum, household, cleaning, today.AddDays(-14))).EnsureSuccessStatusCode();
        (await Pay(mum, household, cleaning, today)).EnsureSuccessStatusCode();

        // O próximo é daqui a 7 dias; passa a ser daqui a 10, de 2 em 2 semanas e mais caro.
        var changed = await mum.PutAsJsonAsync($"{Url(household)}/{cleaning.Id}",
            weekly with { NextDue = today.AddDays(10), Interval = 2, AmountCents = 3500 }, TestJson.Options);
        changed.EnsureSuccessStatusCode();
        var due = (await Overview(mum, household)).Due;
        var history = await mum.GetFromJsonAsync<List<PaymentHistoryDto>>($"{Url(household)}/{cleaning.Id}/history", TestJson.Options);

        Assert.Equal((today.AddDays(-7), 3000, DueState.Overdue), (due[0].DueDate, due[0].AmountCents!.Value, due[0].State));
        Assert.Equal([today.AddDays(10), today.AddDays(24), today.AddDays(38), today.AddDays(52)], due.Skip(1).Select(d => d.DueDate));
        Assert.All(due.Skip(1), d => Assert.Equal(3500, d.AmountCents));
        Assert.Equal([3000, 3000], history!.Select(h => h.AmountCents!.Value));

        // Mudar só o nome não mexe nas datas.
        (await mum.PutAsJsonAsync($"{Url(household)}/{cleaning.Id}",
            weekly with { Name = "Limpezas", NextDue = today.AddDays(10), Interval = 2, AmountCents = 3500 }, TestJson.Options)).EnsureSuccessStatusCode();
        Assert.Equal(due.Select(d => d.DueDate), (await Overview(mum, household)).Due.Select(d => d.DueDate));
    }

    [Fact]
    public async Task A_direct_debit_is_confirmed_not_overdue_and_all_can_be_confirmed_at_once()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var today = factory.Today;
        await Create(mum, household, new SavePaymentRequest("Streaming", today.AddDays(-3), 1399, Method: PaymentMethod.Card));
        await Create(mum, household, new SavePaymentRequest("Gás", today.AddDays(-2), 2000, Method: PaymentMethod.DirectDebit));
        await Create(mum, household, new SavePaymentRequest("Água", today.AddDays(-1), IsVariable: true, Method: PaymentMethod.DirectDebit));
        await Create(mum, household, new SavePaymentRequest("Renda", today.AddDays(-1), 75000));

        var before = (await Overview(mum, household)).Due.Where(d => d.DueDate < today).ToDictionary(d => d.Name, d => d.State);
        (await mum.PostAsync($"{Url(household)}/confirm", null)).EnsureSuccessStatusCode();
        var after = (await Overview(mum, household)).Due.Where(d => d.DueDate < today).Select(d => d.Name);

        Assert.Equal((DueState.ToConfirm, DueState.ToConfirm, DueState.Overdue), (before["Streaming"], before["Gás"], before["Renda"]));
        Assert.Equal(["Renda", "Água"], after.Order(StringComparer.Ordinal).OrderBy(n => n == "Água"));
    }

    [Fact]
    public async Task The_bill_keeps_its_amount_and_reference_and_the_reference_is_never_in_the_lists()
    {
        await using var own = new KubicoApiFactory();
        var (mum, _, household) = await Fase1.HouseholdAsync(own);
        var (dad, _) = await Fase1.MemberAsync(own, mum, household, "Rui", HouseholdRole.Guest);
        await Fase1.OpenExpensesToGuestsAsync(mum, household);
        var today = own.Today;
        var water = await Create(mum, household, new SavePaymentRequest("Água", today.AddDays(5), 2500, IsVariable: true, Method: PaymentMethod.Multibanco));
        var url = Occurrence(household, water, today.AddDays(5));

        var wrong = await mum.PutAsJsonAsync(url, new SaveBillRequest(3290, "123", "456"), TestJson.Options);
        (await mum.PutAsJsonAsync(url, new SaveBillRequest(3290, "21 312", "123 456 789"), TestJson.Options)).EnsureSuccessStatusCode();
        var listed = await mum.GetStringAsync(Url(household));
        var due = (await Overview(mum, household)).Due[0];
        var reference = await mum.GetFromJsonAsync<ReferenceDto>($"{url}/reference", TestJson.Options);

        Assert.Equal(HttpStatusCode.BadRequest, wrong.StatusCode);
        Assert.Equal((3290, false, true), (due.AmountCents!.Value, due.IsEstimate, due.HasReference));
        Assert.Equal(new ReferenceDto("21312", "123456789"), reference);
        Assert.DoesNotContain("123456789", listed);
        Assert.Equal(HttpStatusCode.NotFound, (await dad.GetAsync($"{url}/reference")).StatusCode);

        // Na base está cifrada, e sai um dia depois de pago.
        (await Pay(mum, household, water, today.AddDays(5))).EnsureSuccessStatusCode();
        Assert.Equal(HttpStatusCode.NotFound, (await mum.GetAsync($"{url}/reference")).StatusCode);
        async Task<string?> StoredAsync()
        {
            using var scope = own.Services.CreateScope();
            return (await scope.ServiceProvider.GetRequiredService<KubicoDbContext>().PaymentOccurrences.AsNoTracking().SingleAsync()).ProtectedReference;
        }

        Assert.DoesNotContain("123456789", await StoredAsync());
        own.Clock.Advance(TimeSpan.FromHours(25));
        using (var scope = own.Services.CreateScope())
        {
            await scope.ServiceProvider.GetRequiredService<MaintenanceService>().RunAsync(CancellationToken.None);
        }

        Assert.Null(await StoredAsync());
    }

    [Fact]
    public async Task Monthly_cost_compares_different_rhythms_and_sensitive_text_is_refused_without_repeating_it()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var today = factory.Today;
        await Create(mum, household, new SavePaymentRequest("Seguro", today.AddMonths(2), 24000, Category: PaymentCategory.Insurance, Unit: PaymentUnit.Year));
        await Create(mum, household, new SavePaymentRequest("Água", today, 3000, IsVariable: true, Category: PaymentCategory.Water, Interval: 2));
        // Já acabou: não conta.
        await Create(mum, household, new SavePaymentRequest("Prestação", today.AddDays(-40), 10000, EndDate: today.AddDays(-5)));
        var overview = await Overview(mum, household);

        Assert.Equal((2000 + 1500, true), (overview.MonthlyCents, overview.HasEstimates));
        Assert.Equal([(PaymentCategory.Insurance, 2000), (PaymentCategory.Water, 1500)], overview.ByCategory.Select(c => (c.Category, (int)c.MonthlyCents)));
        Assert.Equal(["Prestação", "Prestação"], overview.Due.Where(d => d.State == DueState.Overdue).Select(d => d.Name));

        var iban = await mum.PostAsJsonAsync(Url(household),
            new SavePaymentRequest("Renda", today, 100, Notes: "PT50 0002 0123 1234 5678 9015 4"), TestJson.Options);
        Assert.Equal(HttpStatusCode.BadRequest, iban.StatusCode);
        Assert.DoesNotContain("0002", await iban.Content.ReadAsStringAsync());
        Assert.Equal(HttpStatusCode.BadRequest, (await mum.PostAsJsonAsync(Url(household), new SavePaymentRequest("X", today), TestJson.Options)).StatusCode);
    }

    [Fact]
    public async Task Ending_keeps_the_history_frees_the_expense_and_creating_twice_gives_one()
    {
        var (mum, auth, household) = await Fase1.HouseholdAsync(factory);
        var (_, dadId) = await Fase1.MemberAsync(factory, mum, household, "Pai", HouseholdRole.Adult);
        var request = new SavePaymentRequest("Ginásio", factory.Today, 2990, SplitWith: [auth.User.Id, dadId], Id: Guid.NewGuid());
        var gym = await Create(mum, household, request);
        Assert.Equal(HttpStatusCode.OK, (await mum.PostAsJsonAsync(Url(household), request, TestJson.Options)).StatusCode);
        (await Pay(mum, household, gym, factory.Today)).EnsureSuccessStatusCode();

        (await mum.DeleteAsync($"{Url(household)}/{gym.Id}")).EnsureSuccessStatusCode();
        var ended = await Overview(mum, household);
        var expense = Assert.Single((await Expenses(mum, household)).Expenses);

        Assert.Empty(ended.Due);
        Assert.Equal((0, true), (ended.YearlyCents, Assert.Single(ended.Payments).IsEnded));
        Assert.Single((await mum.GetFromJsonAsync<List<PaymentHistoryDto>>($"{Url(household)}/{gym.Id}/history", TestJson.Options))!);
        // Já não há pagamento para desfazer: a despesa volta a corrigir-se nas Despesas.
        (await mum.DeleteAsync($"/api/households/{household}/expenses/{expense.Id}")).EnsureSuccessStatusCode();
        (await mum.DeleteAsync($"{Url(household)}/{gym.Id}")).EnsureSuccessStatusCode();
        Assert.Empty((await Overview(mum, household)).Payments);
    }

    [Fact]
    public async Task Whoever_leaves_takes_personal_payments_and_the_managers_hear_about_the_others()
    {
        var (mum, auth, household) = await Fase1.HouseholdAsync(factory);
        var (dad, dadId) = await Fase1.MemberAsync(factory, mum, household, "Pai", HouseholdRole.Adult);
        var mine = await Create(dad, household, new SavePaymentRequest("Ginásio do Pai", factory.Today, 2990, IsPersonal: true));
        await Create(mum, household, new SavePaymentRequest("Luz", factory.Today, 5000, ResponsibleUserId: dadId, SplitWith: [auth.User.Id, dadId]));

        (await mum.DeleteAsync($"/api/households/{household}/members/{dadId}")).EnsureSuccessStatusCode();
        var left = Assert.Single((await Overview(mum, household)).Payments);
        using var scope = factory.Services.CreateScope();
        var db = scope.ServiceProvider.GetRequiredService<KubicoDbContext>();

        Assert.Null(left.ResponsibleUserId);
        Assert.Equal([auth.User.Id], left.SplitWith);
        Assert.False(await db.RecurringPayments.AnyAsync(p => p.Id == mine.Id));
    }

    [Fact]
    public async Task Today_and_the_calendar_show_the_due_dates()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var today = factory.Today;
        var power = await Create(mum, household, new SavePaymentRequest("Luz", today.AddDays(3), 6100));
        await Create(mum, household, new SavePaymentRequest("Seguro", today.AddDays(20), 24000));
        (await Pay(mum, household, power, today.AddDays(3))).EnsureSuccessStatusCode();

        var calendar = await mum.GetFromJsonAsync<CalendarDto>(
            $"/api/households/{household}/events?from={today:yyyy-MM-dd}&to={today.AddDays(25):yyyy-MM-dd}", TestJson.Options);
        var now = await mum.GetStringAsync($"/api/households/{household}/today");

        Assert.Equal([("Luz", DueState.Paid), ("Seguro", DueState.Upcoming)], calendar!.Payments!.Select(p => (p.Name, p.State)));
        Assert.Contains("\"payments\":[]", now);
    }
}

/// <summary>Os avisos dos pagamentos. Cada teste tem o seu servidor, porque avança o relógio.</summary>
public sealed class PaymentReminderTests : IDisposable
{
    private readonly KubicoApiFactory _factory = new();

    public void Dispose() => _factory.Dispose();

    private async Task<List<string>> AtAsync(DateOnly day, int hour, Guid? user = null)
    {
        var lisbon = TimeZoneInfo.FindSystemTimeZoneById("Europe/Lisbon");
        var local = day.ToDateTime(new TimeOnly(hour, 1));
        _factory.Clock.SetUtcNow(new DateTimeOffset(local, lisbon.GetUtcOffset(local)));
        using var scope = _factory.Services.CreateScope();
        var db = scope.ServiceProvider.GetRequiredService<KubicoDbContext>();
        var before = await db.Notifications.Where(n => n.Kind == NotificationKind.PaymentReminder).Select(n => n.Id).ToListAsync();
        await scope.ServiceProvider.GetRequiredService<ReminderService>().RunAsync(CancellationToken.None);
        return await db.Notifications.AsNoTracking()
            .Where(n => n.Kind == NotificationKind.PaymentReminder && !before.Contains(n.Id) && (user == null || n.UserId == user))
            .Select(n => n.Title).ToListAsync();
    }

    [Fact]
    public async Task Reminders_go_before_on_the_day_and_when_late_once_each_to_whoever_is_in_charge()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(_factory);
        var (_, dadId) = await Fase1.MemberAsync(_factory, mum, household, "Pai", HouseholdRole.Adult);
        var due = _factory.Today.AddDays(10);
        var power = await NotificationTests.Post<PaymentDto>(mum, $"/api/households/{household}/payments",
            new SavePaymentRequest("Luz", due, 6100, ResponsibleUserId: dadId));

        Assert.Empty(await AtAsync(due.AddDays(-4), 9));
        Assert.Empty(await AtAsync(due.AddDays(-3), 8));
        Assert.Equal(["«Luz» vence daqui a 3 dias"], await AtAsync(due.AddDays(-3), 9, dadId));
        Assert.Empty(await AtAsync(due.AddDays(-3), 10));
        Assert.Equal(["«Luz» vence hoje"], await AtAsync(due, 9));
        Assert.Equal([$"«Luz» está por pagar desde {due:dd/MM}"], await AtAsync(due.AddDays(1), 9));
        Assert.Empty(await AtAsync(due.AddDays(5), 9));
        Assert.Equal([$"«Luz» está por pagar desde {due:dd/MM}"], await AtAsync(due.AddDays(7), 9));
        Assert.NotNull(power.NextDue);
    }

    [Fact]
    public async Task After_the_server_was_down_one_late_reminder_goes_out_with_the_right_words_and_none_if_paid()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(_factory);
        var due = _factory.Today.AddDays(10);
        var url = $"/api/households/{household}/payments";
        await NotificationTests.Post<PaymentDto>(mum, url, new SavePaymentRequest("Luz", due, 6100));
        var water = await NotificationTests.Post<PaymentDto>(mum, url, new SavePaymentRequest("Água", due, 3000));
        (await mum.PostAsJsonAsync($"{url}/{water.Id}/occurrences/{due:yyyy-MM-dd}/pay", new PayRequest(), TestJson.Options)).EnsureSuccessStatusCode();

        // Parado desde antes do aviso de 3 dias antes até dois dias depois dele, às 11h.
        Assert.Equal(["«Luz» vence amanhã"], await AtAsync(due.AddDays(-1), 11));
        Assert.Empty(await AtAsync(due.AddDays(-1), 12));
    }

    [Fact]
    public async Task A_card_charge_is_only_announced_and_a_contract_warns_in_time_to_decide()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(_factory);
        var url = $"/api/households/{household}/payments";
        var start = _factory.Today;
        await NotificationTests.Post<PaymentDto>(mum, url, new SavePaymentRequest("Streaming", start.AddDays(5), 1399, Method: PaymentMethod.Card));
        Assert.Equal(["«Streaming» sai da conta daqui a 3 dias"], await AtAsync(start.AddDays(2), 9));
        Assert.Empty(await AtAsync(start.AddDays(5), 9));
        Assert.Empty(await AtAsync(start.AddDays(6), 9));

        var end = _factory.Today.AddDays(60);
        await NotificationTests.Post<PaymentDto>(mum, url, new SavePaymentRequest(
            "Internet", end.AddDays(100), 4000, RemindDaysBefore: null, ContractEnd: end, NoticeDays: 15));
        Assert.Contains($"«Internet»: decide até {end.AddDays(-15):dd/MM} se queres continuar", await AtAsync(end.AddDays(-45), 9));
        Assert.Contains($"«Internet»: decide até {end.AddDays(-15):dd/MM} se queres continuar", await AtAsync(end.AddDays(-22), 9));
    }
}
