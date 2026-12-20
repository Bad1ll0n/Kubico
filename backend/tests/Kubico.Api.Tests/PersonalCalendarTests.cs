using System.Net;
using System.Net.Http.Json;
using Kubico.Api.Activity;
using Kubico.Api.Calendar;
using Kubico.Api.Chores;
using Kubico.Api.Households;
using Kubico.Api.Notifications;
using Kubico.Domain.Calendar;
using Kubico.Domain.Households;
using Kubico.Domain.Notifications;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;

namespace Kubico.Api.Tests;

/// <summary>
/// O calendário de cada um (fase 5G): o lembrete que cada pessoa escolhe, os eventos que as crianças marcam, as tarefas
/// e ausências ao lado dos eventos, e o tempo livre comum.
/// </summary>
public sealed class PersonalCalendarTests : IDisposable
{
    private static readonly TimeZoneInfo Lisbon = TimeZoneInfo.FindSystemTimeZoneById("Europe/Lisbon");

    private readonly KubicoApiFactory _factory = new();
    private Guid _home;
    private HttpClient _mum = null!;
    private HttpClient _dad = null!;
    private HttpClient _rita = null!;
    private HttpClient _guest = null!;
    private Guid _mumId;
    private Guid _dadId;
    private Guid _ritaId;

    public PersonalCalendarTests()
    {
        Day = DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(_factory.Clock.GetUtcNow(), Lisbon).DateTime).AddDays(2);
    }

    private DateOnly Day { get; }

    private string Home => $"/api/households/{_home}";

    private string Events => $"{Home}/events";

    public void Dispose() => _factory.Dispose();

    // --- Lembretes por pessoa -----------------------------------------------------------

    [Fact]
    public async Task Each_person_is_reminded_when_they_chose_and_only_they_know_it()
    {
        await SetUpAsync();
        var dentist = await CreateAsync(_mum, Timed("Dentista", 15) with { ParticipantUserIds = [_mumId, _dadId], ReminderMinutes = [30] });
        // O pai quer mais cedo, a mãe não quer, e a Rita, que não participa, quer saber.
        await OkAsync(ReminderAsync(_dad, dentist.Id, 60));
        await OkAsync(ReminderAsync(_mum, dentist.Id));
        await OkAsync(ReminderAsync(_rita, dentist.Id, 10));

        await RunAtAsync(At(15).AddMinutes(-59));
        Assert.Equal([_dadId], await RemindedAsync());
        await RunAtAsync(At(15).AddMinutes(-29));
        Assert.Equal([_dadId], await RemindedAsync());
        await RunAtAsync(At(15).AddMinutes(-9));
        Assert.Equal([_dadId, _ritaId], await RemindedAsync());

        Assert.Equal([60], (await CalendarAsync(_dad)).MyReminders![dentist.Id]);
        Assert.Empty((await CalendarAsync(_mum)).MyReminders![dentist.Id]);
        Assert.False((await CalendarAsync(_guest)).MyReminders!.ContainsKey(dentist.Id));
        // No ecrã da cozinha, nem os de quem lá tem a sessão.
        Assert.Empty((await CalendarAsync(_dad, "&audience=household")).MyReminders!);
        Assert.Equal([30], (await CalendarAsync(_dad)).Events.Single().ReminderMinutes);
    }

    [Fact]
    public async Task Going_back_to_the_event_reminder_works_and_a_late_choice_is_not_sent()
    {
        await SetUpAsync();
        var dentist = await CreateAsync(_mum, Timed("Dentista", 15) with { ParticipantUserIds = [_dadId], ReminderMinutes = [30] });
        await OkAsync(ReminderAsync(_dad, dentist.Id));
        await OkAsync(_dad.PutAsJsonAsync($"{Events}/{dentist.Id}/my-reminder", new MyReminderRequest(null), TestJson.Options));
        await OkAsync(_dad.PutAsJsonAsync($"{Events}/{dentist.Id}/my-reminder", new MyReminderRequest(null), TestJson.Options));

        // Às 14:20 a Rita pede para ser lembrada uma hora antes: essa hora já passou.
        _factory.Clock.SetUtcNow(At(15).AddMinutes(-40));
        await OkAsync(ReminderAsync(_rita, dentist.Id, 60));
        await RunAtAsync(At(15).AddMinutes(-29));

        Assert.Empty((await CalendarAsync(_dad)).MyReminders!);
        Assert.Equal([_dadId], await RemindedAsync());
    }

    [Fact]
    public async Task In_a_series_the_choice_holds_for_every_day_and_for_the_rest_of_it()
    {
        await SetUpAsync();
        var gym = await CreateAsync(_mum, Timed("Ginásio", 18) with { Recurrence = "FREQ=DAILY;COUNT=6", ParticipantUserIds = [_mumId] });
        await OkAsync(ReminderAsync(_mum, gym.Id, 10));
        var changed = await ReadAsync<CalendarEventDto>(_dad.PutAsJsonAsync($"{Events}/{gym.Id}/occurrences/{Day.AddDays(1):yyyy-MM-dd}?scope=this",
            Timed("Ginásio", 20, Day.AddDays(1)) with { ParticipantUserIds = [_mumId] }, TestJson.Options));
        var rest = await ReadAsync<CalendarEventDto>(_dad.PutAsJsonAsync($"{Events}/{gym.Id}/occurrences/{Day.AddDays(3):yyyy-MM-dd}?scope=following",
            Timed("Ginásio", 19, Day.AddDays(3)) with { Recurrence = "FREQ=DAILY;COUNT=3", ParticipantUserIds = [_mumId] }, TestJson.Options));

        var mine = (await CalendarAsync(_mum)).MyReminders!;
        Assert.All([gym.Id, changed.Id, rest.Id], id => Assert.Equal([10], mine[id]));
        await RunAtAsync(At(18).AddMinutes(-9));
        await RunAtAsync(At(20, Day.AddDays(1)).AddMinutes(-9));
        await RunAtAsync(At(19, Day.AddDays(3)).AddMinutes(-9));
        Assert.Equal([_mumId, _mumId, _mumId], await RemindedAsync());

        // O endereço subscrito leva o lembrete de quem subscreve.
        var feed = await ReadAsync<CalendarFeedDto>(_mum.PostAsync($"{Home}/calendar-feed", null));
        using var phone = _factory.CreateClient();
        var ics = await phone.GetStringAsync(new Uri(feed.Url).PathAndQuery);
        Assert.Equal(3, ics.Split("TRIGGER:-PT10M").Length - 1);
    }

    [Fact]
    public async Task Reminders_follow_who_can_see_the_event()
    {
        await SetUpAsync();
        var mine = await CreateAsync(_dad, Timed("Surpresa", 15) with { ReminderMinutes = [30] });
        await OkAsync(ReminderAsync(_mum, mine.Id, 60));
        Assert.Equal(HttpStatusCode.BadRequest, (await ReminderAsync(_mum, mine.Id, -5)).StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, (await ReminderAsync(_mum, mine.Id, 1, 2, 3, 4)).StatusCode);

        await OkAsync(_dad.PutAsJsonAsync($"{Events}/{mine.Id}",
            Timed("Surpresa", 15) with { ReminderMinutes = [30], Visibility = EventVisibility.Private }, TestJson.Options));

        Assert.Equal(HttpStatusCode.NotFound, (await ReminderAsync(_mum, mine.Id, 60)).StatusCode);
        Assert.False(await QueryAsync(db => db.EventReminders.Any()));
        await RunAtAsync(At(15).AddMinutes(-59));
        await RunAtAsync(At(15).AddMinutes(-29));
        Assert.Equal([_dadId], await RemindedAsync());

        // Quem sai da casa leva as suas escolhas.
        var party = await CreateAsync(_mum, Timed("Festa", 18));
        await OkAsync(ReminderAsync(_dad, party.Id, 60));
        Assert.Contains("Festa", await _dad.GetStringAsync("/api/account/export"));
        await OkAsync(_mum.DeleteAsync($"{Home}/members/{_dadId}"));
        Assert.False(await QueryAsync(db => db.EventReminders.Any()));
    }

    // --- As crianças marcam as suas coisas -----------------------------------------------

    [Fact]
    public async Task A_child_adds_and_changes_their_own_events_but_not_the_others()
    {
        await SetUpAsync();
        var test = await CreateAsync(_rita, Timed("Teste de matemática", 10) with { ParticipantUserIds = [_mumId, _ritaId], PickUpUserId = _dadId });
        var dinner = await CreateAsync(_mum, Timed("Jantar", 20) with { ParticipantUserIds = [_ritaId] });

        // Só ela participa: não marca coisas aos outros nem lhes pede boleia.
        Assert.Equal([_ritaId], test.ParticipantUserIds);
        Assert.Null(test.PickUpUserId);

        // Um adulto junta a boleia, e ela continua a poder mudar a hora sem a perder.
        await OkAsync(_mum.PutAsJsonAsync($"{Events}/{test.Id}",
            Timed("Teste de matemática", 10) with { ParticipantUserIds = [_ritaId], PickUpUserId = _dadId }, TestJson.Options));
        var moved = await ReadAsync<CalendarEventDto>(_rita.PutAsJsonAsync($"{Events}/{test.Id}", Timed("Teste de matemática", 11), TestJson.Options));
        Assert.Equal((_dadId, At(11)), (moved.PickUpUserId!.Value, moved.StartsAt!.Value));

        // O dos outros vê-se, mas não se muda.
        Assert.Equal(HttpStatusCode.Forbidden, (await _rita.PutAsJsonAsync($"{Events}/{dinner.Id}", Timed("Cinema", 20), TestJson.Options)).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await _rita.DeleteAsync($"{Events}/{dinner.Id}")).StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, (await _rita.PostAsJsonAsync(Events,
            Timed("Segredo", 12) with { Visibility = EventVisibility.Private }, TestJson.Options)).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await _guest.PostAsJsonAsync(Events, Timed("Visita", 12), TestJson.Options)).StatusCode);

        // E desfaz o que fez.
        await OkAsync(_rita.DeleteAsync($"{Events}/{test.Id}"));
        var deletion = (await ReadAsync<List<ActivityDto>>(_rita.GetAsync($"{Home}/activity"))).First(a => a.Summary.Contains("apagou o evento"));
        Assert.True(deletion.CanUndo);
        await OkAsync(_rita.PostAsync($"{Home}/activity/{deletion.Id}/undo", null));
        Assert.Contains((await CalendarAsync(_mum)).Events, e => e.Title == "Teste de matemática");
    }

    [Fact]
    public async Task A_childs_series_stays_theirs_after_an_adult_changes_part_of_it()
    {
        await SetUpAsync();
        var football = await CreateAsync(_rita, Timed("Futebol", 17) with { Recurrence = "FREQ=DAILY;COUNT=8" });
        var lunch = await CreateAsync(_mum, Timed("Almoço", 13) with { Recurrence = "FREQ=DAILY;COUNT=8" });
        var one = await ReadAsync<CalendarEventDto>(_mum.PutAsJsonAsync($"{Events}/{football.Id}/occurrences/{Day.AddDays(1):yyyy-MM-dd}?scope=this",
            Timed("Futebol", 18, Day.AddDays(1)) with { ParticipantUserIds = [_ritaId], DropOffUserId = _mumId }, TestJson.Options));
        var rest = await ReadAsync<CalendarEventDto>(_mum.PutAsJsonAsync($"{Events}/{football.Id}/occurrences/{Day.AddDays(4):yyyy-MM-dd}?scope=following",
            Timed("Futebol", 19, Day.AddDays(4)) with { Recurrence = "FREQ=DAILY;COUNT=4", ParticipantUserIds = [_ritaId] }, TestJson.Options));

        // Mudar outra vez esse dia, a partir da série, não tira a boleia que lá ficou.
        var again = await ReadAsync<CalendarEventDto>(_rita.PutAsJsonAsync($"{Events}/{football.Id}/occurrences/{Day.AddDays(1):yyyy-MM-dd}?scope=this",
            Timed("Futebol", 16, Day.AddDays(1)), TestJson.Options));
        Assert.Equal((one.Id, _mumId), (again.Id, again.DropOffUserId!.Value));
        await OkAsync(_rita.DeleteAsync($"{Events}/{rest.Id}/occurrences/{Day.AddDays(5):yyyy-MM-dd}?scope=following"));

        foreach (var scope in new[] { "this", "following" })
        {
            var url = $"{Events}/{lunch.Id}/occurrences/{Day.AddDays(1):yyyy-MM-dd}?scope={scope}";
            Assert.Equal(HttpStatusCode.Forbidden, (await _rita.PutAsJsonAsync(url, Timed("Pizza", 13, Day.AddDays(1)), TestJson.Options)).StatusCode);
            Assert.Equal(HttpStatusCode.Forbidden, (await _rita.DeleteAsync(url)).StatusCode);
        }
    }

    // --- Tarefas e ausências no calendário ------------------------------------------------

    [Fact]
    public async Task Chores_and_absences_show_next_to_the_events_for_whoever_sees_them()
    {
        await SetUpAsync();
        var bins = await Fase1.ChoreAsync(_mum, _home, new SaveChoreRequest("Lixo", DueDate: Day, AssigneeUserId: _ritaId));
        await Fase1.ChoreAsync(_mum, _home, new SaveChoreRequest("Um dia", DueDate: null));
        await Fase1.ChoreAsync(_mum, _home, new SaveChoreRequest("Longe", DueDate: Day.AddDays(80)));
        var done = await Fase1.ChoreAsync(_mum, _home, new SaveChoreRequest("Feita", DueDate: Day));
        await OkAsync(_mum.PostAsJsonAsync($"{Home}/chores/{done.Id}/complete", new { }, TestJson.Options));
        await OkAsync(_dad.PostAsJsonAsync($"{Home}/absences", new { userId = _dadId, startDate = Day, endDate = Day.AddDays(3) }, TestJson.Options));

        var calendar = await CalendarAsync(_rita);
        Assert.Equal([new DueChoreDto(bins.Id, "Lixo", Day, _ritaId)], calendar.Chores);
        Assert.Equal((_dadId, Day), (Assert.Single(calendar.Absences!).UserId, calendar.Absences![0].StartDate));

        await OkAsync(_mum.PutAsJsonAsync($"{Home}/permissions", new SavePermissionsRequest(
            [PermissionTests.Role(HouseholdRole.Guest, (HouseholdModule.Chores, ModuleAccess.None))]), TestJson.Options));
        Assert.Null((await CalendarAsync(_guest)).Chores);
    }

    // --- Tempo livre comum ----------------------------------------------------------------

    [Fact]
    public async Task Free_time_avoids_events_rides_and_absences_without_saying_why()
    {
        await SetUpAsync();
        await CreateAsync(_mum, Timed("Reunião", 18) with { ParticipantUserIds = [_mumId] });
        await CreateAsync(_mum, Timed("Natação", 20) with { ParticipantUserIds = [_ritaId], DropOffUserId = _dadId });
        await CreateAsync(_dad, Timed("Dentista", 21) with { ParticipantUserIds = [_dadId], Visibility = EventVisibility.Busy });
        await OkAsync(_dad.PostAsJsonAsync($"{Home}/absences", new { userId = _dadId, startDate = Day.AddDays(1), endDate = Day.AddDays(1) }, TestJson.Options));

        var request = new FreeSlotsRequest([_mumId, _dadId], 45, Day, Day.AddDays(2), new TimeOnly(18, 0), new TimeOnly(23, 0));
        var slots = await ReadAsync<List<FreeSlotDto>>(_mum.PostAsJsonAsync($"{Events}/free-slots", request, TestJson.Options));
        var onlyMum = await ReadAsync<List<FreeSlotDto>>(_mum.PostAsJsonAsync($"{Events}/free-slots", request with { UserIds = [_mumId] }, TestJson.Options));

        // No primeiro dia: entre a reunião e a boleia (menos 15 minutos), e depois do dentista. No segundo, o pai está fora.
        Assert.Equal(
            [
                new(At(19), At(20).AddMinutes(-15)), new(At(20).AddMinutes(15), At(21)), new(At(22), At(23)),
                new(At(18, Day.AddDays(2)), At(23, Day.AddDays(2))),
            ],
            slots);
        Assert.Equal(3, onlyMum.Count);
    }

    [Fact]
    public async Task Free_time_never_reveals_a_private_event_but_counts_your_own()
    {
        await SetUpAsync();
        await CreateAsync(_dad, Timed("Surpresa", 18) with { Visibility = EventVisibility.Private });
        var request = new FreeSlotsRequest([_mumId, _dadId], 60, Day, Day, new TimeOnly(18, 0), new TimeOnly(20, 0));

        var forMum = await ReadAsync<List<FreeSlotDto>>(_mum.PostAsJsonAsync($"{Events}/free-slots", request, TestJson.Options));
        var forDad = await ReadAsync<List<FreeSlotDto>>(_dad.PostAsJsonAsync($"{Events}/free-slots", request, TestJson.Options));

        Assert.Equal([new(At(18), At(20))], forMum);
        Assert.Equal([new(At(19), At(20))], forDad);
    }

    [Fact]
    public async Task Free_time_checks_what_is_asked()
    {
        await SetUpAsync();
        var (stranger, strangerAuth) = await _factory.CreateUserAsync("Vizinho");
        var valid = new FreeSlotsRequest([_mumId], 60, Day, Day);
        FreeSlotsRequest[] wrong =
        [
            valid with { UserIds = [] }, valid with { UserIds = [strangerAuth.User.Id] }, valid with { DurationMinutes = 5 },
            valid with { To = Day.AddDays(-1) }, valid with { To = Day.AddDays(60) },
            valid with { Earliest = new TimeOnly(20, 0), Latest = new TimeOnly(9, 0) },
        ];
        foreach (var request in wrong)
        {
            Assert.Equal(HttpStatusCode.BadRequest, (await _mum.PostAsJsonAsync($"{Events}/free-slots", request, TestJson.Options)).StatusCode);
        }

        Assert.Equal(HttpStatusCode.NotFound, (await stranger.PostAsJsonAsync($"{Events}/free-slots", valid, TestJson.Options)).StatusCode);
    }

    [Fact]
    public void Free_time_starts_now_at_round_times_and_offers_different_days_first()
    {
        var now = At(18).AddMinutes(8);
        var lunch = Enumerable.Range(0, 7).Select(d => new FreeSlot(At(20, Day.AddDays(d)), At(21, Day.AddDays(d)))).ToList();

        var slots = FreeTime.Find(lunch, Day, Day.AddDays(6), new TimeOnly(18, 0), TimeOnly.MinValue, TimeSpan.FromHours(1), now, Lisbon);
        var short_ = FreeTime.Find(lunch, Day, Day, new TimeOnly(18, 0), TimeOnly.MinValue, TimeSpan.FromHours(1), now, Lisbon);

        Assert.Equal(Enumerable.Range(0, 5).Select(d => Day.AddDays(d)),
            slots.Select(s => DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(s.Start, Lisbon).DateTime)));
        Assert.Equal([new(At(18).AddMinutes(15), At(20)), new(At(21), ZonedTime.StartOfDay(Day.AddDays(1), Lisbon))], short_);
        Assert.Empty(FreeTime.Find([], Day.AddDays(-3), Day.AddDays(-1), new TimeOnly(8, 0), new TimeOnly(22, 0), TimeSpan.FromHours(1), now, Lisbon));
    }

    // --- Ajudas -------------------------------------------------------------------------------

    private async Task SetUpAsync()
    {
        (_mum, var auth, _home) = await Fase1.HouseholdAsync(_factory);
        _mumId = auth.User.Id;
        (_dad, _dadId) = await Fase1.MemberAsync(_factory, _mum, _home, "Pai", HouseholdRole.Adult);
        (_rita, _ritaId) = await Fase1.MemberAsync(_factory, _mum, _home, "Rita", HouseholdRole.Child);
        (_guest, _) = await Fase1.MemberAsync(_factory, _mum, _home, "Avó", HouseholdRole.Guest);
    }

    private DateTimeOffset At(int hour, DateOnly? day = null) =>
        ZonedTime.ToInstant((day ?? Day).ToDateTime(new TimeOnly(hour, 0)), Lisbon);

    private SaveEventRequest Timed(string title, int hour, DateOnly? day = null) =>
        new(title, StartsAt: At(hour, day), EndsAt: At(hour, day).AddHours(1));

    private Task<CalendarEventDto> CreateAsync(HttpClient client, SaveEventRequest request) =>
        ReadAsync<CalendarEventDto>(client.PostAsJsonAsync(Events, request, TestJson.Options));

    private Task<HttpResponseMessage> ReminderAsync(HttpClient client, Guid eventId, params int[] minutes) =>
        client.PutAsJsonAsync($"{Events}/{eventId}/my-reminder", new MyReminderRequest(minutes), TestJson.Options);

    private Task<CalendarDto> CalendarAsync(HttpClient client, string more = "") =>
        ReadAsync<CalendarDto>(client.GetAsync($"{Events}?from={Day.AddDays(-1):yyyy-MM-dd}&to={Day.AddDays(20):yyyy-MM-dd}{more}"));

    private async Task RunAtAsync(DateTimeOffset now)
    {
        _factory.Clock.SetUtcNow(now);
        await using var scope = _factory.Services.CreateAsyncScope();
        await scope.ServiceProvider.GetRequiredService<ReminderService>().RunAsync(default);
    }

    /// <summary>Quem já recebeu lembretes de eventos, por ordem.</summary>
    private Task<List<Guid>> RemindedAsync() => QueryAsync(db => db.Notifications
        .Where(n => n.Kind == NotificationKind.EventReminder).OrderBy(n => n.CreatedAt).Select(n => n.UserId).ToList());

    private async Task<T> QueryAsync<T>(Func<KubicoDbContext, T> query)
    {
        await using var scope = _factory.Services.CreateAsyncScope();
        return query(scope.ServiceProvider.GetRequiredService<KubicoDbContext>());
    }

    private static async Task<T> ReadAsync<T>(Task<HttpResponseMessage> request)
    {
        var response = await request;
        Assert.True(response.IsSuccessStatusCode, $"{response.StatusCode}: {await response.Content.ReadAsStringAsync()}");
        return (await response.Content.ReadFromJsonAsync<T>(TestJson.Options))!;
    }

    private static async Task OkAsync(Task<HttpResponseMessage> request)
    {
        var response = await request;
        Assert.True(response.IsSuccessStatusCode, $"{response.StatusCode}: {await response.Content.ReadAsStringAsync()}");
    }
}
