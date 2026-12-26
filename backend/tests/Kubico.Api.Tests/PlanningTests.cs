using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using Kubico.Api.Calendar;
using Kubico.Api.Chores;
using Kubico.Api.Health;
using Kubico.Api.Home;
using Kubico.Api.Households;
using Kubico.Api.Notifications;
using Kubico.Api.Payments;
using Kubico.Api.Pets;
using Kubico.Api.Planning;
using Kubico.Domain.Home;
using Kubico.Domain.Households;
using Kubico.Domain.Notifications;
using Kubico.Domain.Pets;
using Kubico.Domain.Planning;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;

namespace Kubico.Api.Tests;

/// <summary>"Quem trata do quê" e a reunião da semana: quem vê, quem muda, e o que entra num ecrã visto por todos.</summary>
public class PlanningTests(KubicoApiFactory factory) : IClassFixture<KubicoApiFactory>
{
    [Fact]
    public async Task Adults_choose_who_handles_each_topic_and_everyone_sees_it()
    {
        var (mum, mumAuth, household) = await Fase1.HouseholdAsync(factory);
        var (dad, dadId) = await Fase1.MemberAsync(factory, mum, household, "Pai", HouseholdRole.Adult);
        var (child, childId, _) = await Fase1.ChildProfileAsync(factory, mum, household, "Rita");
        var (stranger, strangerAuth) = await factory.CreateUserAsync("Vizinho");
        var url = $"/api/households/{household}/responsibilities";

        var empty = await GetAsync(child, url);
        Assert.Equal(7, empty.Topics.Count);
        Assert.All(empty.Topics, t => Assert.Null(t.UserId));
        Assert.True(Topic(empty, ResponsibilityTopic.School).IsRelevant);
        Assert.False(Topic(empty, ResponsibilityTopic.Pets).IsRelevant);
        Assert.Null(Topic(empty, ResponsibilityTopic.Food).OwnerGetsAlerts);

        Assert.Equal(HttpStatusCode.OK, await PutAsync(mum, $"{url}/topics/School", new AssignRequest(dadId)));
        Assert.Equal(HttpStatusCode.OK, await PutAsync(mum, $"{url}/topics/Bills", new AssignRequest(mumAuth.User.Id)));
        // Só avisa quem ficou com um assunto sem ter sido a própria pessoa a escolher, e uma vez.
        Assert.Equal(HttpStatusCode.OK, await PutAsync(mum, $"{url}/topics/School", new AssignRequest(dadId)));
        Assert.Equal(1, await CountAsync(dad, "Ficaste a tratar de: Escola"));
        Assert.Equal(0, await CountAsync(mum, "Ficaste a tratar de"));

        // As crianças veem, mas não mudam; quem não é da casa não sabe que existe.
        Assert.Equal(HttpStatusCode.Forbidden, await PutAsync(child, $"{url}/topics/School", new AssignRequest(childId)));
        Assert.Equal(HttpStatusCode.NotFound, await PutAsync(stranger, $"{url}/topics/School", new AssignRequest(null)));
        Assert.Equal(HttpStatusCode.NotFound, (await stranger.GetAsync(url)).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, await PutAsync(mum, $"{url}/topics/Other", new AssignRequest(dadId)));
        Assert.Equal(HttpStatusCode.NotFound, await PutAsync(mum, $"{url}/topics/99", new AssignRequest(dadId)));

        // A escola é de um adulto; os animais podem ser de uma criança.
        Assert.Equal(HttpStatusCode.BadRequest, await PutAsync(mum, $"{url}/topics/School", new AssignRequest(childId)));
        Assert.Equal(HttpStatusCode.BadRequest, await PutAsync(mum, $"{url}/topics/Pets", new AssignRequest(strangerAuth.User.Id)));
        Assert.Equal(HttpStatusCode.OK, await PutAsync(mum, $"{url}/topics/Pets", new AssignRequest(childId)));

        var chosen = await GetAsync(child, url);
        Assert.Equal((dadId, true), (Topic(chosen, ResponsibilityTopic.School).UserId!.Value, Topic(chosen, ResponsibilityTopic.School).OwnerGetsAlerts!.Value));
        Assert.False(Topic(chosen, ResponsibilityTopic.Pets).OwnerGetsAlerts);
        Assert.Equal(1, chosen.People.Single(p => p.UserId == dadId).Topics);

        // Fora de casa, os avisos voltam a ir para todos.
        await mum.PostAsJsonAsync($"/api/households/{household}/absences", new SaveAbsenceRequest(dadId, factory.Today, factory.Today.AddDays(2)));
        Assert.False(Topic(await GetAsync(mum, url), ResponsibilityTopic.School).OwnerGetsAlerts);

        Assert.Contains("Escola", await dad.GetStringAsync("/api/account/export"));
        (await mum.DeleteAsync($"/api/households/{household}/members/{dadId}")).EnsureSuccessStatusCode();
        Assert.Null(Topic(await GetAsync(mum, url), ResponsibilityTopic.School).UserId);
    }

    [Fact]
    public async Task The_family_writes_its_own_topics()
    {
        var (mum, mumAuth, household) = await Fase1.HouseholdAsync(factory);
        var (guest, _) = await Fase1.MemberAsync(factory, mum, household, "Avó", HouseholdRole.Guest);
        var (other, _, otherHousehold) = await Fase1.HouseholdAsync(factory);
        var url = $"/api/households/{household}/responsibilities";
        var id = Guid.NewGuid();

        var request = new OtherTopicRequest(id, " Prendas ", mumAuth.User.Id);
        Assert.Equal(HttpStatusCode.Created, (await mum.PostAsJsonAsync(url, request)).StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await mum.PostAsJsonAsync(url, request)).StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, (await mum.PostAsJsonAsync(url, new OtherTopicRequest(null, " "))).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await guest.PostAsJsonAsync(url, new OtherTopicRequest(null, "Roupa"))).StatusCode);
        Assert.Equal(HttpStatusCode.OK, await PutAsync(mum, $"{url}/{id}", new OtherTopicRequest(null, "Prendas e anos")));

        var mine = Assert.Single((await GetAsync(guest, url)).Topics, t => t.Topic == ResponsibilityTopic.Other);
        Assert.Equal((id, "Prendas e anos", null), (mine.Id!.Value, mine.Title, mine.UserId));

        var theirs = $"/api/households/{otherHousehold}/responsibilities/{id}";
        Assert.Equal(HttpStatusCode.NotFound, await PutAsync(other, theirs, new OtherTopicRequest(null, "X")));
        Assert.Equal(HttpStatusCode.NotFound, (await other.DeleteAsync(theirs)).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await guest.DeleteAsync($"{url}/{id}")).StatusCode);
        Assert.Equal(HttpStatusCode.NoContent, (await mum.DeleteAsync($"{url}/{id}")).StatusCode);
    }

    [Fact]
    public async Task Choosing_the_same_topic_at_once_leaves_one_row_and_no_500()
    {
        var (mum, mumAuth, household) = await Fase1.HouseholdAsync(factory);
        var statuses = await Fase1.ParallelAsync(6, _ => mum.PutAsJsonAsync(
            $"/api/households/{household}/responsibilities/topics/Car", new AssignRequest(mumAuth.User.Id)));
        Assert.All(statuses, s => Assert.Contains(s, new[] { HttpStatusCode.OK, HttpStatusCode.Conflict }));
        await using var scope = factory.Services.CreateAsyncScope();
        Assert.Equal(1, await scope.ServiceProvider.GetRequiredService<KubicoDbContext>().Responsibilities.CountAsync(r => r.HouseholdId == household));
    }

    [Fact]
    public async Task The_meeting_shows_the_week_without_anyones_private_things_and_keeps_what_was_agreed()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var (dad, _) = await Fase1.MemberAsync(factory, mum, household, "Pai", HouseholdRole.Adult);
        var (child, _, _) = await Fase1.ChildProfileAsync(factory, mum, household, "Rita");
        var (stranger, _) = await factory.CreateUserAsync("Vizinho");
        var url = $"/api/households/{household}/meeting";
        var today = factory.Today;

        await Fase1.ChoreAsync(mum, household, new SaveChoreRequest("Arrumar a garagem", DueDate: today));
        foreach (var (title, visibility) in new[] { ("Natação", Domain.Calendar.EventVisibility.Household), ("Surpresa", Domain.Calendar.EventVisibility.Private) })
        {
            var saved = await mum.PostAsJsonAsync($"/api/households/{household}/events",
                new SaveEventRequest(title, IsAllDay: true, StartDate: today, EndDate: today, Visibility: visibility), TestJson.Options);
            Assert.Equal(HttpStatusCode.Created, saved.StatusCode);
        }

        foreach (var (name, personal) in new[] { ("Luz", false), ("Ginásio", true) })
        {
            var saved = await mum.PostAsJsonAsync($"/api/households/{household}/payments",
                new SavePaymentRequest(name, today, 1000, IsPersonal: personal), TestJson.Options);
            Assert.True(saved.IsSuccessStatusCode, await saved.Content.ReadAsStringAsync());
        }

        var text = await mum.GetStringAsync(url);
        Assert.Contains("Arrumar a garagem", text);
        Assert.Contains("Natação", text);
        Assert.Contains("Luz", text);
        Assert.DoesNotContain("Surpresa", text);
        Assert.DoesNotContain("Ginásio", text);
        Assert.Equal(HttpStatusCode.Forbidden, (await child.GetAsync(url)).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await stranger.GetAsync(url)).StatusCode);

        var week = WeeklyMeeting.WeekFor(today);
        Assert.Equal(HttpStatusCode.OK, await PutAsync(mum, url, new FinishMeetingRequest(week, " Sem ecrãs ao jantar ")));
        Assert.Equal(HttpStatusCode.OK, await PutAsync(dad, url, new FinishMeetingRequest(week, "Sem ecrãs à mesa")));
        Assert.Equal(HttpStatusCode.Conflict, await PutAsync(dad, url, new FinishMeetingRequest(week.AddDays(-14), "antiga")));
        Assert.Equal(HttpStatusCode.Forbidden, await PutAsync(child, url, new FinishMeetingRequest(week, "")));
        using var done = JsonDocument.Parse(await mum.GetStringAsync(url));
        Assert.Equal("Sem ecrãs à mesa", done.RootElement.GetProperty("done").GetProperty("notes").GetString());
        Assert.Equal(JsonValueKind.Null, done.RootElement.GetProperty("previous").ValueKind);

        Assert.Equal(HttpStatusCode.BadRequest, await PutAsync(mum, $"{url}/reminder", new MeetingReminderRequest(DayOfWeek.Sunday, null)));
        Assert.Equal(HttpStatusCode.Forbidden, await PutAsync(child, $"{url}/reminder", new MeetingReminderRequest(null, null)));
    }

    [Theory]
    [InlineData("2026-12-21", "2026-12-21")] // segunda
    [InlineData("2026-12-24", "2026-12-21")] // quinta
    [InlineData("2026-12-25", "2026-12-28")] // sexta
    [InlineData("2026-12-27", "2026-12-28")] // domingo
    public void From_friday_on_the_meeting_is_about_next_week(string day, string week) =>
        Assert.Equal(DateOnly.Parse(week), WeeklyMeeting.WeekFor(DateOnly.Parse(day)));

    private static ResponsibilityDto Topic(ResponsibilitiesDto all, ResponsibilityTopic topic) => all.Topics.Single(t => t.Topic == topic);

    private static async Task<ResponsibilitiesDto> GetAsync(HttpClient client, string url) =>
        (await client.GetFromJsonAsync<ResponsibilitiesDto>(url, TestJson.Options))!;

    private static async Task<HttpStatusCode> PutAsync<T>(HttpClient client, string url, T body) =>
        (await client.PutAsJsonAsync(url, body, TestJson.Options)).StatusCode;

    private static async Task<int> CountAsync(HttpClient client, string text) =>
        (await client.GetStringAsync("/api/notifications")).Split(text).Length - 1;
}

/// <summary>Para quem vão os avisos quando alguém trata do assunto, e o lembrete da reunião. Com um relógio próprio.</summary>
public sealed class PlanningReminderTests : IDisposable
{
    private readonly KubicoApiFactory _factory = new();

    public void Dispose() => _factory.Dispose();

    [Fact]
    public async Task Alerts_go_to_whoever_handles_the_topic_and_to_everyone_when_that_person_is_away()
    {
        var (mum, mumAuth, household) = await Fase1.HouseholdAsync(_factory);
        var mumId = mumAuth.User.Id;
        var (_, dadId) = await Fase1.MemberAsync(_factory, mum, household, "Pai", HouseholdRole.Adult);
        var (_, childId, _) = await Fase1.ChildProfileAsync(_factory, mum, household, "Rita");
        var day = _factory.Today.AddDays(1);
        var house = $"/api/households/{household}";
        var pet = Guid.NewGuid();
        await Ok(mum.PostAsJsonAsync($"{house}/pets", new PetRequest(pet, "Rex", PetSpecies.Dog), TestJson.Options));
        await Ok(mum.PostAsJsonAsync($"{house}/pets/{pet}/care", new PetCareRequest(null, PetCareKind.Food, "Ração", day, 1), TestJson.Options));
        await Ok(mum.PostAsJsonAsync($"{house}/pets/{pet}/care", new PetCareRequest(null, PetCareKind.Food, "Areia", day.AddDays(1), 1), TestJson.Options));
        await Ok(mum.PostAsJsonAsync($"{house}/payments", new SavePaymentRequest("Luz", day, 1000), TestJson.Options));
        await Ok(mum.PostAsJsonAsync($"{house}/home/appliances",
            new SaveApplianceRequest("Caldeira", Maintenance: [new SaveMaintenanceRequest("Revisão", 365, day)]), TestJson.Options));
        foreach (var (topic, who) in new[] { ("Pets", childId), ("Bills", dadId), ("Home", mumId) })
        {
            await Ok(mum.PutAsJsonAsync($"{house}/responsibilities/topics/{topic}", new AssignRequest(who)));
        }

        var first = await At(day, new(9, 0));
        // Uma criança trata do cão: recebe também, sem tirar o aviso a quem gere.
        Assert.Equal(new HashSet<Guid> { mumId, dadId, childId }, Who(first, NotificationKind.PetReminder));
        Assert.Equal([dadId], Who(first, NotificationKind.PaymentReminder));
        Assert.Equal([mumId], Who(first, NotificationKind.HomeReminder));

        // No dia seguinte, com o pai a tratar dos animais mas fora, o aviso vai para os dois.
        await Ok(mum.PutAsJsonAsync($"{house}/responsibilities/topics/Pets", new AssignRequest(dadId)));
        await Ok(mum.PostAsJsonAsync($"{house}/absences", new SaveAbsenceRequest(dadId, day.AddDays(1), day.AddDays(3))));
        Assert.Equal(new HashSet<Guid> { mumId, dadId }, Who(await At(day.AddDays(1), new(9, 0)), NotificationKind.PetReminder));
    }

    [Fact]
    public async Task A_childs_medicine_reaches_the_other_adults_if_it_is_still_missing_half_an_hour_later()
    {
        var (mum, mumAuth, household) = await Fase1.HouseholdAsync(_factory);
        var mumId = mumAuth.User.Id;
        var (_, dadId) = await Fase1.MemberAsync(_factory, mum, household, "Pai", HouseholdRole.Adult);
        var (_, childId, _) = await Fase1.ChildProfileAsync(_factory, mum, household, "Rita");
        var house = $"/api/households/{household}";
        var day = _factory.Today.AddDays(1);
        await Ok(mum.PutAsJsonAsync($"{house}/responsibilities/topics/Health", new AssignRequest(dadId)));
        await Ok(mum.PostAsJsonAsync($"{house}/health/{childId}/medications", new MedicationRequest(null, "Xarope", null, ["08:00"])));

        Assert.Equal(new HashSet<Guid> { childId, dadId }, Who(await At(day, new(8, 1)), NotificationKind.MedicationReminder));
        Assert.Empty(await At(day, new(8, 20)));
        Assert.Equal([mumId], Who(await At(day, new(8, 31), catchUp: false), NotificationKind.MedicationReminder));
        Assert.Empty(await At(day, new(8, 40)));

        // Já tomado: ninguém mais é avisado.
        var next = day.AddDays(1);
        await At(next, new(8, 1));
        var dose = (await mum.GetFromJsonAsync<JsonElement>($"{house}/today")).GetProperty("medications")[0].GetProperty("medicationId").GetGuid();
        await Ok(mum.PutAsync($"{house}/health/medications/{dose}/doses/{next:yyyy-MM-dd}/08:00", null));
        Assert.Empty(await At(next, new(8, 31)));
    }

    [Fact]
    public async Task The_meeting_is_reminded_to_the_adults_on_the_chosen_day_until_it_is_done()
    {
        var (mum, mumAuth, household) = await Fase1.HouseholdAsync(_factory);
        var (_, dadId) = await Fase1.MemberAsync(_factory, mum, household, "Pai", HouseholdRole.Adult);
        await Fase1.ChildProfileAsync(_factory, mum, household, "Rita");
        var url = $"/api/households/{household}/meeting";
        var sunday = _factory.Today.AddDays(1);
        while (sunday.DayOfWeek != DayOfWeek.Sunday)
        {
            sunday = sunday.AddDays(1);
        }

        await Ok(mum.PutAsJsonAsync($"{url}/reminder", new MeetingReminderRequest(DayOfWeek.Sunday, new TimeOnly(18, 0)), TestJson.Options));
        Assert.DoesNotContain(await At(sunday.AddDays(-1), new(18, 0)), n => n.Kind == NotificationKind.MeetingReminder);
        Assert.False(await DueAsync());
        Assert.Equal(new HashSet<Guid> { mumAuth.User.Id, dadId }, Who(await At(sunday, new(18, 1)), NotificationKind.MeetingReminder));
        Assert.True(await DueAsync());

        await Ok(mum.PutAsJsonAsync(url, new FinishMeetingRequest(sunday.AddDays(1), "Jantar às 20h"), TestJson.Options));
        Assert.False(await DueAsync());

        // Na semana seguinte vê-se o que ficou combinado; feita antes da hora, já não se lembra.
        var next = sunday.AddDays(7);
        await At(next, new(12, 0));
        using var meeting = JsonDocument.Parse(await mum.GetStringAsync(url));
        Assert.Equal("Jantar às 20h", meeting.RootElement.GetProperty("previous").GetProperty("notes").GetString());
        await Ok(mum.PutAsJsonAsync(url, new FinishMeetingRequest(next.AddDays(1), null), TestJson.Options));
        Assert.DoesNotContain(await At(next, new(18, 1)), n => n.Kind == NotificationKind.MeetingReminder);

        async Task<bool> DueAsync() =>
            (await mum.GetFromJsonAsync<JsonElement>($"/api/households/{household}/today")).GetProperty("meetingDue").GetBoolean();
    }

    private static async Task Ok(Task<HttpResponseMessage> request)
    {
        using var response = await request;
        Assert.True(response.IsSuccessStatusCode, $"{response.StatusCode}: {await response.Content.ReadAsStringAsync()}");
    }

    private static HashSet<Guid> Who(IEnumerable<Notification> sent, NotificationKind kind) =>
        [.. sent.Where(n => n.Kind == kind).Select(n => n.UserId)];

    private async Task<List<Notification>> At(DateOnly day, TimeOnly time, bool catchUp = true)
    {
        var zone = TimeZoneInfo.FindSystemTimeZoneById("Europe/Lisbon");
        var local = day.ToDateTime(time);
        _factory.Clock.SetUtcNow(new DateTimeOffset(local, zone.GetUtcOffset(local)).ToUniversalTime());
        await using var scope = _factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<KubicoDbContext>();
        var before = await db.Notifications.Select(n => n.Id).ToListAsync();
        await scope.ServiceProvider.GetRequiredService<ReminderService>().RunAsync(default, catchUp);
        return [.. (await db.Notifications.AsNoTracking().ToListAsync()).Where(n => !before.Contains(n.Id))];
    }
}
