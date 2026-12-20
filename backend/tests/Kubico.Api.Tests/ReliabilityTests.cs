using System.Net;
using System.Net.Http.Json;
using Kubico.Api.Activity;
using Kubico.Api.Auth;
using Kubico.Api.Calendar;
using Kubico.Api.Chores;
using Kubico.Api.Expenses;
using Kubico.Api.Home;
using Kubico.Api.Households;
using Kubico.Api.Notifications;
using Kubico.Api.Shopping;
using Kubico.Domain.Chores;
using Kubico.Domain.Home;
using Kubico.Domain.Households;
using Kubico.Domain.Notifications;
using Kubico.Domain.Shopping;
using Kubico.Infrastructure.Persistence;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.AspNetCore.TestHost;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Diagnostics;
using Microsoft.Extensions.DependencyInjection;

namespace Kubico.Api.Tests;

/// <summary>
/// Fase 5B: os avisos recuperam uma paragem e não se perdem com uma falha, e quem sai da casa não deixa contas nem
/// eventos pendurados. Cada teste tem o seu servidor, porque avança o relógio.
/// </summary>
public sealed class ReliabilityTests : IDisposable
{
    private static readonly TimeZoneInfo Lisbon = TimeZoneInfo.FindSystemTimeZoneById("Europe/Lisbon");

    private readonly KubicoApiFactory _factory = new();

    // --- Lembretes ----------------------------------------------------------

    [Fact]
    public async Task After_the_server_was_down_home_warnings_still_go_out_with_the_days_that_are_left()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(_factory);
        var today = _factory.Today;
        var url = $"/api/households/{household}/home";
        await NotificationTests.Post<ApplianceDto>(mum, $"{url}/appliances",
            new SaveApplianceRequest("Frigorífico", WarrantyUntil: today.AddDays(31)));
        await NotificationTests.Post<ContactDto>(mum, $"{url}/contacts",
            new SaveContactRequest("Avó", Birthday: new DateOnly(1950, today.AddDays(2).Month, today.AddDays(2).Day)));

        // Deviam ter saído amanhã às 9h; o servidor só voltou no dia seguinte, às 11h.
        _factory.Clock.SetUtcNow(AtLisbon(today.AddDays(2), new TimeOnly(11, 0)));
        await RunAsync(catchUp: false);
        var withoutCatchUp = await TitlesAsync(NotificationKind.HomeReminder);
        await RunAsync();
        await RunAsync();
        var titles = await TitlesAsync(NotificationKind.HomeReminder);

        Assert.Empty(withoutCatchUp);
        Assert.Equal(["A garantia de «Frigorífico» acaba daqui a 29 dias", "Hoje faz anos: Avó"], titles.Order());
    }

    [Fact]
    public async Task What_went_out_on_time_is_not_repeated_by_the_catch_up_and_new_things_are_not_late()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(_factory);
        var today = _factory.Today;
        var url = $"/api/households/{household}/home";
        await NotificationTests.Post<ApplianceDto>(mum, $"{url}/appliances",
            new SaveApplianceRequest("Frigorífico", WarrantyUntil: today.AddDays(30)));
        _factory.Clock.SetUtcNow(AtLisbon(today, new TimeOnly(9, 1)));
        await RunAsync(catchUp: false);

        // Um documento que só hoje se guardou, a 59 dias de caducar, não é um aviso atrasado.
        _factory.Clock.SetUtcNow(AtLisbon(today.AddDays(1), new TimeOnly(12, 0)));
        await NotificationTests.Post<DocumentDto>(mum, $"{url}/documents",
            new SaveDocumentRequest(DocumentKind.Passport, "Passaporte", ExpiresOn: today.AddDays(60)));
        await RunAsync();

        Assert.Equal(["A garantia de «Frigorífico» acaba daqui a 30 dias"], await TitlesAsync(NotificationKind.HomeReminder));
    }

    [Fact]
    public async Task A_late_event_reminder_goes_out_until_it_starts_and_only_the_latest_one()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(_factory);
        var start = AtLisbon(_factory.Today.AddDays(1), new TimeOnly(18, 0));
        await EventAsync(mum, household, new SaveEventRequest("Dentista", StartsAt: start, EndsAt: start.AddHours(1), ReminderMinutes: [60, 180]));
        await EventAsync(mum, household, new SaveEventRequest("Reunião", StartsAt: start.AddHours(-2), EndsAt: start, ReminderMinutes: [60]));

        // O servidor esteve parado até 20 minutos antes do dentista: a reunião já começou.
        _factory.Clock.SetUtcNow(start.AddMinutes(-20));
        await RunAsync();
        await RunAsync();

        Assert.Equal(["Lembrete: Dentista às 18:00"], await TitlesAsync(NotificationKind.EventReminder));
    }

    [Fact]
    public async Task A_late_chore_reminder_goes_out_the_same_day_but_not_for_a_chore_created_after_the_time()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(_factory);
        var today = _factory.Today;
        await Fase1.ChoreAsync(mum, household, new SaveChoreRequest("Lixo", DueDate: today, RemindAt: new TimeOnly(9, 0)));
        _factory.Clock.SetUtcNow(AtLisbon(today, new TimeOnly(15, 0)));
        await Fase1.ChoreAsync(mum, household, new SaveChoreRequest("Loiça", DueDate: today, RemindAt: new TimeOnly(9, 0)));

        await RunAsync();

        Assert.Equal(["Lembrete: Lixo"], await TitlesAsync(NotificationKind.ChoreReminder));
    }

    [Fact]
    public async Task Changing_the_hour_of_the_morning_summary_does_not_send_it_twice_and_the_afternoon_is_too_late()
    {
        var (mum, auth, household) = await Fase1.HouseholdAsync(_factory);
        var tomorrow = _factory.Today.AddDays(1);
        await Fase1.ChoreAsync(mum, household, new SaveChoreRequest("Lixo", DueDate: tomorrow));
        _factory.Clock.SetUtcNow(AtLisbon(tomorrow, new TimeOnly(9, 0)));
        await RunAsync();
        (await mum.PutAsJsonAsync("/api/notifications/preferences", new NotificationPreferencesDto(
            NotificationDelivery.Immediate, new TimeOnly(19, 0), null, null, "Europe/Lisbon", MorningAt: new TimeOnly(8, 30)),
            TestJson.Options)).EnsureSuccessStatusCode();
        await RunAsync();
        Assert.Single(await TitlesAsync(NotificationKind.MorningSummary));

        _factory.Clock.SetUtcNow(AtLisbon(tomorrow.AddDays(1), new TimeOnly(15, 0)));
        await RunAsync();
        Assert.Single(await TitlesAsync(NotificationKind.MorningSummary));
        _ = auth;
    }

    [Fact]
    public async Task A_broken_event_does_not_silence_the_others()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(_factory);
        var (other, _, otherHousehold) = await Fase1.HouseholdAsync(_factory);
        var start = AtLisbon(_factory.Today.AddDays(1), new TimeOnly(9, 30));
        var broken = await EventAsync(mum, household, new SaveEventRequest("Estragado", StartsAt: start, EndsAt: start.AddHours(1),
            Recurrence: "FREQ=DAILY", ReminderMinutes: [30]));
        await EventAsync(other, otherHousehold, new SaveEventRequest("Natação", StartsAt: start, EndsAt: start.AddHours(1), ReminderMinutes: [30]));
        await NotificationTests.Post<ApplianceDto>(other, $"/api/households/{otherHousehold}/home/appliances",
            new SaveApplianceRequest("Frigorífico", WarrantyUntil: _factory.Today.AddDays(31)));
        await using (var scope = _factory.Services.CreateAsyncScope())
        {
            // Um evento sem datas, que não devia existir: calcular as ocorrências dá erro.
            await scope.ServiceProvider.GetRequiredService<KubicoDbContext>().CalendarEvents.Where(e => e.Id == broken.Id)
                .ExecuteUpdateAsync(s => s.SetProperty(e => e.StartsAt, (DateTimeOffset?)null).SetProperty(e => e.EndsAt, (DateTimeOffset?)null));
        }

        _factory.Clock.SetUtcNow(start.AddMinutes(-29));
        await RunAsync();

        Assert.Equal(["Lembrete: Natação às 09:30"], await TitlesAsync(NotificationKind.EventReminder));
        Assert.Single(await TitlesAsync(NotificationKind.HomeReminder));
    }

    [Fact]
    public async Task A_failure_half_way_loses_neither_the_reminder_nor_the_recurring_item_nor_the_smart_home_chore()
    {
        var failing = new FailingSaves();
        await using var app = _factory.WithWebHostBuilder(b => b.ConfigureTestServices(s =>
            s.ConfigureDbContext<KubicoDbContext>(o => o.AddInterceptors(failing))));
        var mum = app.CreateClient();
        var registered = await (await mum.PostAsJsonAsync("/api/auth/register",
            new RegisterRequest($"{Guid.NewGuid():N}@kubico.test", "palavra-passe-segura", "Mãe"))).Content
            .ReadFromJsonAsync<AuthResponse>(TestJson.Options);
        mum.DefaultRequestHeaders.Authorization = new("Bearer", registered!.AccessToken);
        var household = (await HouseholdTests.CreateHousehold(mum, "Casa")).Id;
        var today = _factory.Today;
        var start = AtLisbon(today.AddDays(1), new TimeOnly(18, 0));
        await EventAsync(mum, household, new SaveEventRequest("Dentista", StartsAt: start, EndsAt: start.AddHours(1), ReminderMinutes: [30]));

        var list = await NotificationTests.Post<ShoppingListDto>(mum, $"/api/households/{household}/lists", new CreateShoppingListRequest("Supermercado"));
        var entity = $"sensor.maquina_{Guid.NewGuid():N}";
        var smart = $"/api/households/{household}/smart-home";
        _factory.HomeAssistant.Set(entity, "a lavar");
        (await mum.PutAsJsonAsync($"{smart}/connection",
            new SmartHomeConnectionRequest("http://192.168.1.50:8123", FakeHomeAssistant.Token), TestJson.Options)).EnsureSuccessStatusCode();
        await NotificationTests.Post<SmartHomeRuleDto>(mum, $"{smart}/rules", new SaveSmartHomeRuleRequest(entity, "terminado", "Estender a roupa"));
        await using (var scope = app.Services.CreateAsyncScope())
        {
            var db = scope.ServiceProvider.GetRequiredService<KubicoDbContext>();
            foreach (var name in new[] { "Leite", "Pão" })
            {
                db.RecurringItems.Add(new RecurringItem
                {
                    HouseholdId = household, ListId = list.Id, Name = name, IntervalDays = 7, NextDate = today, CreatedByUserId = registered.User.Id,
                });
            }

            await db.SaveChangesAsync();
            await scope.ServiceProvider.GetRequiredService<SmartHomeService>().CheckAsync(household, default);
        }

        _factory.HomeAssistant.Set(entity, "terminado");
        _factory.Clock.SetUtcNow(start.AddMinutes(-29));

        // O artigo "Leite", a tarefa e o aviso do dentista falham ao gravar; o "Pão" não é afetado.
        failing.Refuse = e => e is ShoppingItem { Name: "Leite" } or Chore { Title: "Estender a roupa" }
            or Notification { Kind: NotificationKind.EventReminder };
        await RoundAsync();
        await using (var scope = app.Services.CreateAsyncScope())
        {
            var db = scope.ServiceProvider.GetRequiredService<KubicoDbContext>();
            Assert.Equal(["Pão"], await db.ShoppingItems.Where(i => i.ListId == list.Id).Select(i => i.Name).ToListAsync());
            Assert.False(await db.Chores.AnyAsync(c => c.HouseholdId == household));
            Assert.False(await db.SentReminders.AnyAsync(r => r.Kind == NotificationKind.EventReminder));
        }

        // Na volta seguinte já corre bem: nada se perdeu e nada se repete.
        failing.Refuse = _ => false;
        await RoundAsync();
        await RoundAsync();
        await using (var scope = app.Services.CreateAsyncScope())
        {
            var db = scope.ServiceProvider.GetRequiredService<KubicoDbContext>();
            Assert.Equal(["Leite", "Pão"], await db.ShoppingItems.Where(i => i.ListId == list.Id).Select(i => i.Name).Order().ToListAsync());
            Assert.Equal(1, await db.Chores.CountAsync(c => c.HouseholdId == household));
            Assert.Equal(1, await db.Notifications.CountAsync(n => n.Kind == NotificationKind.EventReminder));
        }

        async Task RoundAsync()
        {
            await using var scope = app.Services.CreateAsyncScope();
            await scope.ServiceProvider.GetRequiredService<ReminderService>().RunAsync(default);
            await scope.ServiceProvider.GetRequiredService<RecurringItemsService>().RunAsync(default);
            await scope.ServiceProvider.GetRequiredService<SmartHomeService>().RunAsync(default);
        }
    }

    [Fact]
    public async Task Restarting_the_home_assistant_is_not_a_change()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(_factory);
        var entity = $"sensor.porta_{Guid.NewGuid():N}";
        var smart = $"/api/households/{household}/smart-home";
        _factory.HomeAssistant.Set(entity, "off");
        (await mum.PutAsJsonAsync($"{smart}/connection",
            new SmartHomeConnectionRequest("http://192.168.1.50:8123", FakeHomeAssistant.Token), TestJson.Options)).EnsureSuccessStatusCode();
        await NotificationTests.Post<SmartHomeRuleDto>(mum, $"{smart}/rules", new SaveSmartHomeRuleRequest(entity, "off", "Ver a porta"));

        var created = 0;
        foreach (var state in new[] { "off", "unavailable", "off", "unknown", "off" })
        {
            _factory.HomeAssistant.Set(entity, state);
            created += await CheckAsync(household);
        }

        _factory.HomeAssistant.Set(entity, "on");
        created += await CheckAsync(household);
        Assert.Equal(0, created);
        _factory.HomeAssistant.Set(entity, "off");
        Assert.Equal(1, await CheckAsync(household));
    }

    // --- Quem sai da casa ---------------------------------------------------

    [Fact]
    public async Task The_debts_of_whoever_left_can_be_corrected_and_settled()
    {
        var (mum, auth, household) = await Fase1.HouseholdAsync(_factory);
        var (ana, anaId) = await Fase1.MemberAsync(_factory, mum, household, "Ana", HouseholdRole.Adult);
        var (_, strangerAuth, _) = await Fase1.HouseholdAsync(_factory);
        var mumId = auth.User.Id;
        var today = _factory.Today;
        var url = $"/api/households/{household}";
        var rent = await NotificationTests.Post<ExpenseDto>(mum, $"{url}/expenses",
            new SaveExpenseRequest("Renda", 60000, mumId, today, SplitWith: [mumId, anaId]));

        var before = await ana.GetFromJsonAsync<List<AccountDeletionHouseholdDto>>("/api/account/deletion", TestJson.Options);
        (await ana.PostAsync($"{url}/leave", null)).EnsureSuccessStatusCode();

        var corrected = await mum.PutAsJsonAsync($"{url}/expenses/{rent.Id}",
            new SaveExpenseRequest("Renda", 50000, mumId, today, SplitWith: [mumId, anaId]), TestJson.Options);
        var newWithHer = await mum.PostAsJsonAsync($"{url}/expenses",
            new SaveExpenseRequest("Luz", 1000, mumId, today, SplitWith: [mumId, anaId]), TestJson.Options);
        var withStranger = await mum.PostAsJsonAsync($"{url}/settlements",
            new SaveSettlementRequest(strangerAuth.User.Id, mumId, 100, today), TestJson.Options);
        var overview = await mum.GetFromJsonAsync<ExpensesOverviewDto>($"{url}/expenses", TestJson.Options);
        var transfer = Assert.Single(overview!.Transfers);
        (await mum.PostAsJsonAsync($"{url}/settlements",
            new SaveSettlementRequest(transfer.FromUserId, transfer.ToUserId, transfer.AmountCents, today), TestJson.Options)).EnsureSuccessStatusCode();
        var settled = await mum.GetFromJsonAsync<ExpensesOverviewDto>($"{url}/expenses", TestJson.Options);
        var again = await mum.PostAsJsonAsync($"{url}/settlements", new SaveSettlementRequest(anaId, mumId, 100, today), TestJson.Options);

        Assert.Equal(-30000, Assert.Single(before!).BalanceCents);
        Assert.Equal(HttpStatusCode.OK, corrected.StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, newWithHer.StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, withStranger.StatusCode);
        Assert.Equal((anaId, mumId, 25000), (transfer.FromUserId, transfer.ToUserId, transfer.AmountCents));
        Assert.Equal(new FormerMemberDto(anaId, "Ana"), Assert.Single(overview.FormerMembers));
        Assert.Empty(settled!.Balances);
        Assert.Equal(HttpStatusCode.BadRequest, again.StatusCode);
    }

    [Fact]
    public async Task The_events_that_were_only_of_whoever_left_do_not_become_everyones()
    {
        var (mum, auth, household) = await Fase1.HouseholdAsync(_factory);
        var (ana, anaId) = await Fase1.MemberAsync(_factory, mum, household, "Ana", HouseholdRole.Adult);
        var day = _factory.Today;
        SaveEventRequest On(string title, int days, params Guid[] people) => new(title,
            StartsAt: AtLisbon(day.AddDays(days), new TimeOnly(10, 0)), EndsAt: AtLisbon(day.AddDays(days), new TimeOnly(11, 0)),
            ParticipantUserIds: people);
        var dentist = await EventAsync(mum, household, On("Dentista da Ana", 5, anaId));
        var past = await EventAsync(mum, household, On("Consulta antiga", -5, anaId));
        var dinner = await EventAsync(mum, household, On("Jantar", 5, anaId, auth.User.Id));
        var party = await EventAsync(mum, household, On("Festa da casa", 6));
        var yoga = await EventAsync(mum, household, On("Ioga", -7, anaId) with { Recurrence = "FREQ=WEEKLY" });

        (await mum.DeleteAsync($"/api/households/{household}/members/{anaId}")).EnsureSuccessStatusCode();

        var after = await CalendarAsync(mum, household, day.AddDays(-10), day.AddDays(40));
        Assert.Equal(new[] { past.Id, dinner.Id, party.Id, yoga.Id }.Order(), after.Events.Select(e => e.Id).Order());
        Assert.Equal([auth.User.Id], after.Events.Single(e => e.Id == dinner.Id).ParticipantUserIds);
        Assert.Single(after.Occurrences, o => o.EventId == yoga.Id); // só a que já passou

        // Quem gere o calendário pode trazê-los de volta (já sem a Ana).
        var entry = (await mum.GetFromJsonAsync<List<ActivityDto>>($"/api/households/{household}/activity", TestJson.Options))!
            .Single(a => a.Summary == "apagou os eventos que eram só de Ana");
        Assert.True(entry.CanUndo);
        (await mum.PostAsync($"/api/households/{household}/activity/{entry.Id}/undo", null)).EnsureSuccessStatusCode();
        var undone = await CalendarAsync(mum, household, day.AddDays(-10), day.AddDays(40));
        Assert.Contains(undone.Events, e => e.Id == dentist.Id && e.ParticipantUserIds.Count == 0);
        Assert.True(undone.Occurrences.Count(o => o.EventId == yoga.Id) > 3);
        _ = ana;
    }

    [Fact]
    public async Task Deleting_the_account_keeps_no_copy_of_those_events()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(_factory);
        var (ana, anaId) = await Fase1.MemberAsync(_factory, mum, household, "Ana", HouseholdRole.Adult);
        var start = AtLisbon(_factory.Today.AddDays(5), new TimeOnly(10, 0));
        await EventAsync(mum, household, new SaveEventRequest("Segredo", StartsAt: start, EndsAt: start.AddHours(1), ParticipantUserIds: [anaId]));

        using var delete = new HttpRequestMessage(HttpMethod.Delete, "/api/account")
        {
            Content = JsonContent.Create(new DeleteAccountRequest("palavra-passe-segura")),
        };
        (await ana.SendAsync(delete)).EnsureSuccessStatusCode();

        await using var scope = _factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<KubicoDbContext>();
        Assert.False(await db.CalendarEvents.AnyAsync(e => e.Title == "Segredo"));
        var left = await db.ActivityEntries.SingleAsync(a => a.UserId == anaId && a.Module == HouseholdModule.Calendar);
        Assert.Null(left.UndoData);
        Assert.Equal("saiu, e os seus eventos foram apagados", left.Summary);
    }

    // --- Criar sem duplicar -------------------------------------------------

    [Fact]
    public async Task Repeating_a_creation_with_the_same_id_does_not_duplicate_even_in_parallel()
    {
        var (mum, auth, household) = await Fase1.HouseholdAsync(_factory);
        var (stranger, strangerAuth, other) = await Fase1.HouseholdAsync(_factory);
        var (_, anaId) = await Fase1.MemberAsync(_factory, mum, household, "Ana", HouseholdRole.Adult);
        var today = _factory.Today;
        var me = auth.User.Id;
        var start = AtLisbon(today.AddDays(1), new TimeOnly(10, 0));
        var url = $"/api/households/{household}";
        (string Path, object Body)[] requests =
        [
            ("events", new SaveEventRequest("Dentista", StartsAt: start, EndsAt: start.AddHours(1), Id: Guid.NewGuid())),
            ("chores", new SaveChoreRequest("Lixo", Id: Guid.NewGuid())),
            ("expenses", new SaveExpenseRequest("Jantar", 1250, me, today, SplitWith: [me, anaId], Id: Guid.NewGuid())),
            ("settlements", new SaveSettlementRequest(anaId, me, 100, today, Guid.NewGuid())),
        ];
        foreach (var (path, body) in requests)
        {
            var statuses = await Fase1.ParallelAsync(4, _ => mum.PostAsJsonAsync($"{url}/{path}", body, TestJson.Options));
            var again = await mum.PostAsJsonAsync($"{url}/{path}", body, TestJson.Options);

            Assert.Equal(1, statuses.Count(s => s == HttpStatusCode.Created));
            Assert.Equal(3, statuses.Count(s => s == HttpStatusCode.OK));
            Assert.Equal(HttpStatusCode.OK, again.StatusCode);
        }

        // O mesmo id noutra casa não mostra nada do que cá está.
        var elsewhere = await stranger.PostAsJsonAsync($"/api/households/{other}/chores", requests[1].Body, TestJson.Options);
        Assert.Equal(HttpStatusCode.Conflict, elsewhere.StatusCode);
        Assert.DoesNotContain("Lixo", await elsewhere.Content.ReadAsStringAsync());

        await using var scope = _factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<KubicoDbContext>();
        Assert.Equal((1, 1, 1, 1), (
            await db.CalendarEvents.CountAsync(), await db.Chores.CountAsync(), await db.Expenses.CountAsync(), await db.Settlements.CountAsync()));
        _ = strangerAuth;
    }

    [Fact]
    public async Task A_completed_chore_can_be_undone_with_the_entry_it_returns()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(_factory);
        var chore = await NotificationTests.Post<ChoreDto>(mum, $"/api/households/{household}/chores", new SaveChoreRequest("Lixo", Points: 5));

        var response = await mum.PostAsync($"/api/households/{household}/chores/{chore.Id}/complete", null);
        var done = (await response.Content.ReadFromJsonAsync<ChoreCompletedDto>(TestJson.Options))!;
        (await mum.PostAsync($"/api/households/{household}/activity/{done.ActivityId}/undo", null)).EnsureSuccessStatusCode();

        var chores = await mum.GetFromJsonAsync<List<ChoreDto>>($"/api/households/{household}/chores", TestJson.Options);
        Assert.False(Assert.Single(chores!).IsDone);
    }

    // --- Seguros e casa inteligente -----------------------------------------

    [Fact]
    public async Task The_last_insurance_warning_still_leaves_time_to_tell_the_insurer()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(_factory);
        var today = _factory.Today;
        var expires = today.AddDays(41);
        await NotificationTests.Post<DocumentDto>(mum, $"/api/households/{household}/home/documents",
            new SaveDocumentRequest(DocumentKind.Insurance, "Seguro do carro", ExpiresOn: expires));

        _factory.Clock.SetUtcNow(AtLisbon(today.AddDays(1), new TimeOnly(9, 1)));
        await RunAsync();
        _factory.Clock.SetUtcNow(AtLisbon(today.AddDays(11), new TimeOnly(9, 1)));
        await RunAsync();

        Assert.Equal(
            [$"«Seguro do carro» renova daqui a 40 dias: para mudar, avisa a seguradora até {expires.AddDays(-30).ToString("dd/MM", System.Globalization.CultureInfo.InvariantCulture)}"],
            await TitlesAsync(NotificationKind.HomeReminder));
    }

    [Fact]
    public async Task A_slow_home_assistant_does_not_hold_the_other_households_and_a_huge_answer_is_refused()
    {
        var slow = new HomeAssistantClient(new HttpClient(new SlowBody()) { Timeout = TimeSpan.FromMilliseconds(300) });
        var huge = new HomeAssistantClient(new HttpClient(new HugeBody()) { MaxResponseContentBufferSize = 1024 });

        // Os cabeçalhos chegam logo, o corpo nunca: o tempo máximo vale para a resposta toda.
        await Assert.ThrowsAsync<HomeAssistantException>(() => slow.StatesAsync(new Uri("http://casa/"), "t", default));
        await Assert.ThrowsAsync<HomeAssistantException>(() => huge.StatesAsync(new Uri("http://casa/"), "t", default));

        // Duas casas ao mesmo tempo: cada uma só responde depois de a outra ter perguntado.
        var both = new BothAtOnce();
        await using var app = _factory.WithWebHostBuilder(b => b.ConfigureTestServices(s => s.AddSingleton<IHomeAssistantClient>(both)));
        for (var i = 0; i < 2; i++)
        {
            var (client, _, household) = await Fase1.HouseholdAsync(_factory);
            var smart = $"/api/households/{household}/smart-home";
            (await client.PutAsJsonAsync($"{smart}/connection",
                new SmartHomeConnectionRequest("http://192.168.1.50:8123", FakeHomeAssistant.Token), TestJson.Options)).EnsureSuccessStatusCode();
            await NotificationTests.Post<SmartHomeRuleDto>(client, $"{smart}/rules", new SaveSmartHomeRuleRequest("sensor.x", "on", "Tarefa"));
        }

        await using var scope = app.Services.CreateAsyncScope();
        await scope.ServiceProvider.GetRequiredService<SmartHomeService>().RunAsync(default).WaitAsync(TimeSpan.FromSeconds(30));
        Assert.Equal(2, both.Asked);
    }

    private sealed class BothAtOnce : IHomeAssistantClient
    {
        private readonly TaskCompletionSource _both = new(TaskCreationOptions.RunContinuationsAsynchronously);
        private int _asked;

        public int Asked => _asked;

        public Task CheckAsync(Uri baseUrl, string token, CancellationToken ct) => Task.CompletedTask;

        public async Task<IReadOnlyList<HomeAssistantEntity>> StatesAsync(Uri baseUrl, string token, CancellationToken ct)
        {
            if (Interlocked.Increment(ref _asked) == 2)
            {
                _both.SetResult();
            }

            await _both.Task.WaitAsync(ct);
            return [];
        }
    }

    private sealed class SlowBody : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) =>
            Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK) { Content = new NeverEnding() });
    }

    private sealed class NeverEnding : HttpContent
    {
        protected override Task SerializeToStreamAsync(Stream stream, TransportContext? context) => Task.Delay(Timeout.Infinite);

        protected override Task SerializeToStreamAsync(Stream stream, TransportContext? context, CancellationToken cancellationToken) =>
            Task.Delay(Timeout.Infinite, cancellationToken);

        protected override bool TryComputeLength(out long length)
        {
            length = 0;
            return false;
        }
    }

    private sealed class HugeBody : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) =>
            Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent(new string('x', 5000)) });
    }

    // --- Exportação ---------------------------------------------------------

    [Fact]
    public async Task The_export_has_the_vault_files_the_settlements_and_the_shares_in_other_peoples_expenses()
    {
        var (mum, auth, household) = await Fase1.HouseholdAsync(_factory);
        var (ana, anaId) = await Fase1.MemberAsync(_factory, mum, household, "Ana", HouseholdRole.Adult);
        var today = _factory.Today;
        var url = $"/api/households/{household}";
        await NotificationTests.Post<ExpenseDto>(mum, $"{url}/expenses",
            new SaveExpenseRequest("Renda", 60000, auth.User.Id, today, SplitWith: [auth.User.Id, anaId]));
        await NotificationTests.Post<ExpenseDto>(mum, $"{url}/expenses", new SaveExpenseRequest("Só da Mãe", 500, auth.User.Id, today));
        await NotificationTests.Post<SettlementDto>(ana, $"{url}/settlements", new SaveSettlementRequest(anaId, auth.User.Id, 12345, today));
        var document = await NotificationTests.Post<DocumentDto>(ana, $"{url}/home/documents",
            new SaveDocumentRequest(DocumentKind.Passport, "Passaporte", anaId, "P123"));
        var content = "%PDF-1.4 digitalização"u8.ToArray();
        using (var pdf = new MultipartFormDataContent { { new ByteArrayContent(content), "file", "passaporte.pdf" } })
        {
            (await ana.PostAsync($"{url}/home/files?ownerId={document.Id}", pdf)).EnsureSuccessStatusCode();
        }

        var start = AtLisbon(today.AddDays(1), new TimeOnly(10, 0));
        await EventAsync(mum, household, new SaveEventRequest("Consulta", Notes: "Levar exames", StartsAt: start, EndsAt: start.AddHours(1), ParticipantUserIds: [anaId]));
        await EventAsync(mum, household, new SaveEventRequest("Reunião da Mãe", StartsAt: start, EndsAt: start.AddHours(1), ParticipantUserIds: [auth.User.Id]));

        var export = await ana.GetStringAsync("/api/account/export");

        Assert.Contains("\"AMinhaParteCents\": 30000", export);
        Assert.Contains("12345", export);
        Assert.Contains("passaporte.pdf", export);
        Assert.Contains(Convert.ToBase64String(content), export);
        Assert.Contains("Levar exames", export);
        Assert.DoesNotContain("Só da Mãe", export);
        Assert.DoesNotContain("Reunião da Mãe", export);
    }

    // --- Ajudas -------------------------------------------------------------

    private static DateTimeOffset AtLisbon(DateOnly day, TimeOnly time)
    {
        var local = day.ToDateTime(time);
        return new DateTimeOffset(local, Lisbon.GetUtcOffset(local)).ToUniversalTime();
    }

    private static Task<CalendarEventDto> EventAsync(HttpClient client, Guid household, SaveEventRequest request) =>
        NotificationTests.Post<CalendarEventDto>(client, $"/api/households/{household}/events", request);

    private static async Task<CalendarDto> CalendarAsync(HttpClient client, Guid household, DateOnly from, DateOnly to) =>
        (await client.GetFromJsonAsync<CalendarDto>(
            $"/api/households/{household}/events?from={from:yyyy-MM-dd}&to={to:yyyy-MM-dd}", TestJson.Options))!;

    private async Task RunAsync(bool catchUp = true)
    {
        await using var scope = _factory.Services.CreateAsyncScope();
        await scope.ServiceProvider.GetRequiredService<ReminderService>().RunAsync(default, catchUp);
    }

    private async Task<int> CheckAsync(Guid household)
    {
        await using var scope = _factory.Services.CreateAsyncScope();
        return await scope.ServiceProvider.GetRequiredService<SmartHomeService>().CheckAsync(household, default);
    }

    private async Task<List<string>> TitlesAsync(NotificationKind kind)
    {
        await using var scope = _factory.Services.CreateAsyncScope();
        return await scope.ServiceProvider.GetRequiredService<KubicoDbContext>().Notifications.AsNoTracking()
            .Where(n => n.Kind == kind).Select(n => n.Title).ToListAsync();
    }

    public void Dispose() => _factory.Dispose();

    /// <summary>Faz falhar as gravações que criam certas coisas (um disco cheio, uma ligação que cai).</summary>
    private sealed class FailingSaves : SaveChangesInterceptor
    {
        public Func<object, bool> Refuse { get; set; } = _ => false;

        public override ValueTask<InterceptionResult<int>> SavingChangesAsync(
            DbContextEventData eventData, InterceptionResult<int> result, CancellationToken cancellationToken = default) =>
            eventData.Context!.ChangeTracker.Entries().Any(e => e.State == EntityState.Added && Refuse(e.Entity))
                ? throw new InvalidOperationException("Falha de propósito.")
                : base.SavingChangesAsync(eventData, result, cancellationToken);
    }
}
