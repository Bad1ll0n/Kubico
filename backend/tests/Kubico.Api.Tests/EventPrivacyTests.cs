using System.Collections.Concurrent;
using System.Net;
using System.Net.Http.Json;
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Text.Json;
using System.Text.RegularExpressions;
using Kubico.Api.Activity;
using Kubico.Api.Auth;
using Kubico.Api.Calendar;
using Kubico.Api.Calendar.Sync;
using Kubico.Api.Households;
using Kubico.Api.Notifications;
using Kubico.Api.Realtime;
using Kubico.Domain.Calendar;
using Kubico.Domain.Households;
using Kubico.Domain.Notifications;
using Kubico.Infrastructure.Persistence;
using Microsoft.AspNetCore.Http.Connections;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.AspNetCore.SignalR.Client;
using Microsoft.AspNetCore.TestHost;
using Microsoft.AspNetCore.WebUtilities;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.DependencyInjection.Extensions;

namespace Kubico.Api.Tests;

/// <summary>
/// Eventos privados (fase 5F). Um evento da Marta com um texto que não existe em mais lado nenhum, procurado por cada
/// uma das outras pessoas (a administradora incluída) em tudo o que o servidor dá: nunca pode aparecer.
/// </summary>
public sealed class EventPrivacyTests : IDisposable
{
    private const string Secret = "SEGREDO-7f3a";
    private static readonly TimeZoneInfo Lisbon = TimeZoneInfo.FindSystemTimeZoneById("Europe/Lisbon");

    private readonly KubicoApiFactory _factory = new();
    private readonly FakeCalendarProvider _google;
    private readonly RecordingPushSender _push = new();
    private readonly WebApplicationFactory<Program> _app;

    private Guid _home;
    private Person _ana = null!;
    private Person _marta = null!;
    private Person _rui = null!;
    private Person _rita = null!;
    private Person _guest = null!;
    private Person _stranger = null!;

    public EventPrivacyTests()
    {
        Day = DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(_factory.Clock.GetUtcNow(), Lisbon).DateTime).AddDays(2);
        _google = new FakeCalendarProvider(CalendarProvider.Google, fullListing: false, () => _factory.Clock.GetUtcNow());
        _app = _factory.WithWebHostBuilder(b => b.ConfigureTestServices(s =>
        {
            s.RemoveAll<ICalendarProvider>();
            s.AddSingleton<ICalendarProvider>(_google);
            s.AddSingleton<IPushSender>(_push);
        }));
    }

    private sealed record Person(string Name, HttpClient Client, Guid Id, string Token);

    private IEnumerable<Person> Others => [_ana, _rui, _rita, _guest, _stranger];

    private IEnumerable<Person> Members => [_ana, _rui, _rita, _guest];

    /// <summary>O dia dos eventos (às 15:00 em Lisboa): dois dias depois do início, mesmo que o relógio avance.</summary>
    private DateOnly Day { get; }

    public void Dispose()
    {
        _app.Dispose();
        _factory.Dispose();
    }

    // --- Ler e mudar ----------------------------------------------------------

    [Theory]
    [InlineData(EventVisibility.Private)]
    [InlineData(EventVisibility.Busy)]
    public async Task Nobody_else_reads_or_touches_a_hidden_event_anywhere(EventVisibility visibility)
    {
        await SetUpAsync();
        var single = await CreateAsync(_marta, Hidden(visibility));
        var series = await CreateAsync(_marta, Hidden(visibility, at: 18) with { Recurrence = "FREQ=DAILY;COUNT=10" });
        var changedDay = Day.AddDays(1);
        await OkAsync(_marta.Client.PutAsJsonAsync($"{Events}/{series.Id}/occurrences/{changedDay:yyyy-MM-dd}?scope=this",
            Hidden(visibility, changedDay, 19), TestJson.Options));
        await OkAsync(_marta.Client.DeleteAsync($"{Events}/{series.Id}/occurrences/{Day.AddDays(2):yyyy-MM-dd}?scope=this"));
        var tail = await ReadAsync<CalendarEventDto>(_marta.Client.PutAsJsonAsync(
            $"{Events}/{series.Id}/occurrences/{Day.AddDays(5):yyyy-MM-dd}?scope=following",
            Hidden(visibility, Day.AddDays(5), 20) with { Recurrence = "FREQ=DAILY;COUNT=3", Visibility = null }, TestJson.Options));
        _factory.Clock.Advance(TimeSpan.FromDays(1));
        await RunRemindersAsync();

        Assert.Equal((visibility, _marta.Id), (tail.Visibility, tail.OwnerUserId!.Value));
        Assert.Contains(Secret, await CalendarTextAsync(_marta));
        var ids = await QueryAsync(db => db.CalendarEvents.Select(e => e.Id).ToList());
        foreach (var person in Others)
        {
            foreach (var url in EverythingReadable())
            {
                var text = await (await person.Client.GetAsync(url)).Content.ReadAsStringAsync();
                Assert.False(text.Contains("SEGREDO", StringComparison.OrdinalIgnoreCase), $"{person.Name} leu o segredo em {url}");
                Assert.False(ids.Any(id => text.Contains(id.ToString())), $"{person.Name} viu o id em {url}");
            }

            foreach (var id in ids)
            {
                var put = await person.Client.PutAsJsonAsync($"{Events}/{id}", Shared("Apanhado"), TestJson.Options);
                var delete = await person.Client.DeleteAsync($"{Events}/{id}");
                var change = await person.Client.PutAsJsonAsync(
                    $"{Events}/{id}/occurrences/{Day:yyyy-MM-dd}?scope=this", Shared("Apanhado"), TestJson.Options);
                var remove = await person.Client.DeleteAsync($"{Events}/{id}/occurrences/{Day:yyyy-MM-dd}?scope=following");
                var reminder = await person.Client.PutAsJsonAsync($"{Events}/{id}/my-reminder", new MyReminderRequest([10]), TestJson.Options);
                // Quem marca coisas no calendário recebe o mesmo 404 de um evento que não existe; quem só vê, o 403 de sempre.
                var expected = person == _guest ? HttpStatusCode.Forbidden : HttpStatusCode.NotFound;
                Assert.Equal(HttpStatusCode.NotFound, reminder.StatusCode);
                Assert.All([put, delete, change, remove], r => Assert.Equal(expected, r.StatusCode));
            }
        }

        // Criar com um id que já é de um evento escondido não o devolve.
        var taken = await _rui.Client.PostAsJsonAsync(Events, Shared("Repetido") with { Id = single.Id }, TestJson.Options);
        Assert.Equal(HttpStatusCode.Conflict, taken.StatusCode);
        Assert.DoesNotContain("SEGREDO", await taken.Content.ReadAsStringAsync());
        Assert.Equal(ids.Count, await QueryAsync(db => db.CalendarEvents.Count(e => e.Title.Contains(Secret))));
    }

    [Fact]
    public async Task Busy_shows_the_others_only_who_and_when()
    {
        await SetUpAsync();
        var series = await CreateAsync(_marta, Hidden(EventVisibility.Busy) with { Recurrence = "FREQ=DAILY;COUNT=3", ReminderMinutes = [10] });

        var mine = await CalendarAsync(_marta);
        var theirs = await CalendarAsync(_ana);

        Assert.Equal((Secret, EventVisibility.Busy, false), (Assert.Single(mine.Events).Title, mine.Events[0].Visibility, mine.Events[0].IsRedacted));
        Assert.Equal(3, theirs.Occurrences.Count);
        Assert.Equal(mine.Occurrences.Select(o => (o.StartsAt, o.EndsAt)), theirs.Occurrences.Select(o => (o.StartsAt, o.EndsAt)));

        // Cada dia é um bloco à parte: nem o id nem a repetição dizem que é uma série.
        Assert.Equal(3, theirs.Events.Select(e => e.Id).Distinct().Count());
        Assert.Equal(theirs.Events.Select(e => e.Id).Order(), theirs.Occurrences.Select(o => o.EventId).Order());
        Assert.All(theirs.Events, e =>
        {
            Assert.NotEqual(series.Id, e.Id);
            Assert.Equal(("Ocupado", true, _marta.Id), (e.Title, e.IsRedacted, e.OwnerUserId!.Value));
            Assert.Equal([_marta.Id], e.ParticipantUserIds);
            Assert.Null(e.Notes);
            Assert.Null(e.Location);
            Assert.Null(e.Recurrence);
            Assert.Null(e.SeriesId);
            Assert.Null(e.OriginalDate);
            Assert.Null(e.ReminderMinutes);
            Assert.Null(e.CreatedByUserId);
            Assert.Equal(DateTimeOffset.UnixEpoch, e.UpdatedAt);
        });
        var opaque = await _ana.Client.PutAsJsonAsync($"{Events}/{theirs.Events[0].Id}", Shared("Apanhado"), TestJson.Options);
        Assert.Equal(HttpStatusCode.NotFound, opaque.StatusCode);
    }

    [Fact]
    public async Task A_private_event_has_only_its_owner_even_if_the_request_says_otherwise()
    {
        await SetUpAsync();
        var created = await CreateAsync(_marta, Hidden(EventVisibility.Private) with
        {
            ParticipantUserIds = [_rui.Id, _rita.Id], DropOffUserId = _rui.Id, PickUpUserId = _ana.Id,
        });

        Assert.Equal([_marta.Id], created.ParticipantUserIds);
        Assert.Equal((null, null), (created.DropOffUserId, created.PickUpUserId));
        Assert.False(await QueryAsync(db => db.Notifications.Any()));
    }

    [Fact]
    public async Task Conflicts_with_a_private_event_are_only_told_to_its_owner()
    {
        await SetUpAsync();
        var dinner = await CreateAsync(_ana, Shared("Jantar", at: 15) with { ParticipantUserIds = [_marta.Id] });
        await CreateAsync(_marta, Hidden(EventVisibility.Private));

        var mine = (await CalendarAsync(_marta)).Occurrences.Single(o => o.EventId == dinner.Id);
        Assert.Equal([_marta.Id], mine.ConflictUserIds);
        foreach (var person in Members)
        {
            Assert.Empty(Assert.Single((await CalendarAsync(person)).Occurrences).ConflictUserIds);
        }

        // Um "ocupado" já conta para todos: é isso que ele diz.
        await CreateAsync(_marta, Hidden(EventVisibility.Busy));
        Assert.All((await CalendarAsync(_rui)).Occurrences, o => Assert.Equal([_marta.Id], o.ConflictUserIds));
    }

    [Fact]
    public async Task The_kitchen_panel_hides_them_even_in_the_session_of_the_owner()
    {
        await SetUpAsync();
        _factory.Clock.Advance(TimeSpan.FromDays(2));
        var today = Day;
        await CreateAsync(_marta, Hidden(EventVisibility.Private, today));
        await CreateAsync(_marta, Hidden(EventVisibility.Busy, today, 17));

        var own = await TextAsync(_marta, $"{Home}/today");
        var panel = await TextAsync(_marta, $"{Home}/today?audience=household");
        var range = await ReadAsync<CalendarDto>(_marta.Client.GetAsync(
            $"{Events}?from={today:yyyy-MM-dd}&to={today:yyyy-MM-dd}&audience=household"));

        Assert.Contains(Secret, own);
        Assert.DoesNotContain("SEGREDO", panel);
        Assert.True(Assert.Single(range.Events).IsRedacted);
    }

    // --- Quem pode esconder ---------------------------------------------------

    [Fact]
    public async Task Only_the_creator_hides_an_event_and_children_never_do()
    {
        await SetUpAsync();
        await OkAsync(_ana.Client.PutAsJsonAsync($"{Home}/permissions", new SavePermissionsRequest(
            [PermissionTests.Role(HouseholdRole.Child, (HouseholdModule.Calendar, ModuleAccess.Manage))]), TestJson.Options));
        var dentist = await CreateAsync(_rui, Shared("Dentista"));

        var byAdmin = await _ana.Client.PutAsJsonAsync($"{Events}/{dentist.Id}", Hidden(EventVisibility.Private), TestJson.Options);
        var byChild = await _rita.Client.PostAsJsonAsync(Events, Hidden(EventVisibility.Busy), TestJson.Options);
        var unknown = await _rui.Client.PostAsJsonAsync(Events, new { title = "X", isAllDay = true, startDate = Day, visibility = "Secret" });

        Assert.Equal(_rui.Id, dentist.CreatedByUserId);
        Assert.Equal(HttpStatusCode.BadRequest, byAdmin.StatusCode);
        Assert.Contains("Só quem criou este evento", await byAdmin.Content.ReadAsStringAsync());
        Assert.Equal(HttpStatusCode.BadRequest, byChild.StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, unknown.StatusCode);
    }

    [Fact]
    public async Task An_app_that_does_not_know_about_visibility_never_makes_an_event_public()
    {
        await SetUpAsync();
        var hidden = await CreateAsync(_marta, Hidden(EventVisibility.Private));

        var changed = await ReadAsync<CalendarEventDto>(_marta.Client.PutAsJsonAsync($"{Events}/{hidden.Id}",
            Hidden(EventVisibility.Private) with { Visibility = null, ParticipantUserIds = [_rui.Id] }, TestJson.Options));

        Assert.Equal((EventVisibility.Private, _marta.Id), (changed.Visibility, changed.OwnerUserId!.Value));
        Assert.Equal([_marta.Id], changed.ParticipantUserIds);
        Assert.Empty((await CalendarAsync(_rui)).Events);
    }

    // --- Da casa para privado, e de volta ----------------------------------------

    [Fact]
    public async Task Making_a_shared_event_private_takes_it_and_its_traces_away_from_everybody()
    {
        await SetUpAsync();
        await ConnectAsync(_rui);
        var shared = await CreateAsync(_marta, Shared(Secret) with
        {
            Recurrence = "FREQ=DAILY;COUNT=5", ParticipantUserIds = [_marta.Id, _rui.Id], PickUpUserId = _ana.Id,
        });
        Tick();
        await OkAsync(_rui.Client.PutAsJsonAsync($"{Events}/{shared.Id}/occurrences/{Day.AddDays(1):yyyy-MM-dd}?scope=this",
            Shared(Secret + " outro dia", Day.AddDays(1)), TestJson.Options));
        await SyncAsync(_rui);
        Assert.Contains(GoogleOf(_rui).Live, e => e.Data.Title == Secret);
        Assert.Contains("SEGREDO", await TextAsync(_ana, $"{Home}/activity"));
        Assert.Contains("SEGREDO", await TextAsync(_rui, "/api/notifications"));

        await using var rui = await ListenAsync(_rui);
        Tick();
        await OkAsync(_marta.Client.PutAsJsonAsync($"{Events}/{shared.Id}",
            Hidden(EventVisibility.Private) with { Recurrence = "FREQ=DAILY;COUNT=5" }, TestJson.Options));
        await SyncAsync(_rui);

        await rui.WaitForAsync(HouseholdEvents.CalendarChanged);
        Assert.DoesNotContain("SEGREDO", rui.Text);
        Assert.Empty(GoogleOf(_rui).Live);
        Assert.DoesNotContain(GoogleOf(_rui).Events.Values, e => !e.Deleted);
        foreach (var person in Others)
        {
            foreach (var url in EverythingReadable())
            {
                Assert.DoesNotContain("SEGREDO", await TextAsync(person, url));
            }
        }

        // O dia que o Rui tinha mudado também passou a ser só da Marta.
        var mine = await CalendarAsync(_marta);
        Assert.Equal(5, mine.Occurrences.Count);
        Assert.All(mine.Events, e => Assert.Equal((EventVisibility.Private, _marta.Id), (e.Visibility, e.OwnerUserId!.Value)));
        Assert.Contains("SEGREDO", await TextAsync(_marta, $"{Home}/activity"));
    }

    [Fact]
    public async Task Sharing_it_again_shows_it_to_everybody_and_undoing_hides_it_again()
    {
        await SetUpAsync();
        var hidden = await CreateAsync(_marta, Hidden(EventVisibility.Busy));
        await using var rui = await ListenAsync(_rui);

        await OkAsync(_marta.Client.PutAsJsonAsync($"{Events}/{hidden.Id}",
            Shared("Festa") with { Visibility = EventVisibility.Household, ParticipantUserIds = [_marta.Id, _rui.Id] }, TestJson.Options));
        await rui.WaitForAsync(HouseholdEvents.CalendarEventUpserted);
        await rui.WaitForAsync(HouseholdEvents.CalendarChanged);
        var shared = Assert.Single((await CalendarAsync(_rui)).Events);
        Assert.Contains("Festa", await TextAsync(_rui, "/api/notifications"));

        // A entrada do histórico leva o título de antes: só a Marta a vê e a desfaz.
        var entry = (await HistoryAsync(_marta)).First(a => a.CanUndo);
        Assert.Empty(await HistoryAsync(_ana));
        Assert.Equal(HttpStatusCode.NotFound, (await UndoAsync(_ana, entry.Id)).StatusCode);
        await OkAsync(UndoAsync(_marta, entry.Id));

        Assert.Equal((hidden.Id, "Festa"), (shared.Id, shared.Title));
        Assert.True(Assert.Single((await CalendarAsync(_rui)).Events).IsRedacted);
        Assert.DoesNotContain("Festa", await TextAsync(_rui, "/api/notifications"));
        Assert.DoesNotContain("SEGREDO", rui.Text);
        Assert.Empty(await HistoryAsync(_ana));
        Assert.Contains(await HistoryAsync(_marta), a => a.IsUndo);
    }

    // --- Séries ---------------------------------------------------------------

    [Fact]
    public async Task One_day_of_a_shared_series_can_be_private_but_not_the_other_way_round()
    {
        await SetUpAsync();
        var gym = await CreateAsync(_marta, Shared("Ginásio") with { Recurrence = "FREQ=DAILY;COUNT=4" });
        var secret = await ReadAsync<CalendarEventDto>(_marta.Client.PutAsJsonAsync(
            $"{Events}/{gym.Id}/occurrences/{Day.AddDays(1):yyyy-MM-dd}?scope=this",
            Hidden(EventVisibility.Private, Day.AddDays(1)), TestJson.Options));

        Assert.Equal(4, (await CalendarAsync(_marta)).Occurrences.Count);
        Assert.Equal(3, (await CalendarAsync(_ana)).Occurrences.Count);
        Assert.DoesNotContain("SEGREDO", await TextAsync(_ana, $"{Home}/activity"));

        // Mudar o nome da série (sem mexer nas datas) não mostra o dia privado a ninguém.
        await OkAsync(_ana.Client.PutAsJsonAsync($"{Events}/{gym.Id}",
            Shared("Ginásio novo") with { Recurrence = "FREQ=DAILY;COUNT=4" }, TestJson.Options));
        Assert.Equal(EventVisibility.Private, (await CalendarAsync(_marta)).Events.Single(e => e.Id == secret.Id).Visibility);

        // Numa série privada, nenhum dia fica à vista: nem ao criá-lo, nem ao mudá-lo depois.
        var hidden = await CreateAsync(_marta, Hidden(EventVisibility.Private, at: 8) with { Recurrence = "FREQ=DAILY;COUNT=4" });
        var open = await _marta.Client.PutAsJsonAsync($"{Events}/{hidden.Id}/occurrences/{Day:yyyy-MM-dd}?scope=this",
            Shared("Aberto", at: 8) with { Visibility = EventVisibility.Household }, TestJson.Options);
        var day = await ReadAsync<CalendarEventDto>(_marta.Client.PutAsJsonAsync(
            $"{Events}/{hidden.Id}/occurrences/{Day:yyyy-MM-dd}?scope=this", Hidden(EventVisibility.Private, at: 9), TestJson.Options));
        var later = await _marta.Client.PutAsJsonAsync($"{Events}/{day.Id}",
            Shared("Aberto", at: 8) with { Visibility = EventVisibility.Busy }, TestJson.Options);
        Assert.Equal(HttpStatusCode.BadRequest, open.StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, later.StatusCode);

        // Esconder só "este e os seguintes": o que já passou continua da casa.
        await OkAsync(_marta.Client.PutAsJsonAsync($"{Events}/{gym.Id}/occurrences/{Day.AddDays(2):yyyy-MM-dd}?scope=following",
            Hidden(EventVisibility.Private, Day.AddDays(2)) with { Recurrence = "FREQ=DAILY;COUNT=2" }, TestJson.Options));
        Assert.Single((await CalendarAsync(_ana)).Occurrences);
        Assert.DoesNotContain("SEGREDO", await TextAsync(_ana, $"{Home}/activity"));
    }

    // --- Tempo real -------------------------------------------------------------

    [Fact]
    public async Task Realtime_sends_the_details_only_to_the_owner()
    {
        await SetUpAsync();
        await using var ana = await ListenAsync(_ana);
        await using var marta = await ListenAsync(_marta);

        foreach (var visibility in new[] { EventVisibility.Private, EventVisibility.Busy })
        {
            var created = await CreateAsync(_marta, Hidden(visibility) with { Recurrence = "FREQ=DAILY;COUNT=5" });
            await OkAsync(_marta.Client.PutAsJsonAsync($"{Events}/{created.Id}/occurrences/{Day:yyyy-MM-dd}?scope=this",
                Hidden(visibility), TestJson.Options));
            await OkAsync(_marta.Client.DeleteAsync($"{Events}/{created.Id}"));

            // As mensagens chegam por ordem: quando chega este, já chegou tudo o que vinha antes.
            var marker = await CreateAsync(_ana, Shared($"Marca {visibility}"));
            await ana.WaitForAsync(HouseholdEvents.CalendarEventUpserted, marker.Id.ToString());
            await marta.WaitForAsync(HouseholdEvents.CalendarEventUpserted, marker.Id.ToString());

            Assert.DoesNotContain("SEGREDO", ana.Text);
            Assert.DoesNotContain(created.Id.ToString(), ana.Text);
            Assert.Contains(created.Id.ToString(), marta.Text);
            // Um privado nem diz que mudou; um "ocupado" pede só para voltar a ler.
            Assert.Equal(visibility == EventVisibility.Busy, ana.Count(HouseholdEvents.CalendarChanged) > 0);
        }

        Assert.Contains("SEGREDO", marta.Text);
    }

    // --- Histórico ----------------------------------------------------------------

    [Fact]
    public async Task The_history_of_a_private_event_belongs_only_to_its_owner()
    {
        await SetUpAsync();
        var hidden = await CreateAsync(_marta, Hidden(EventVisibility.Private));
        await OkAsync(_marta.Client.DeleteAsync($"{Events}/{hidden.Id}"));

        var mine = await HistoryAsync(_marta);
        var deletion = mine[0];
        Assert.Equal(2, mine.Count);
        Assert.True(deletion.CanUndo);
        foreach (var person in Members)
        {
            Assert.Empty(await HistoryAsync(person));
            Assert.Equal(HttpStatusCode.NotFound, (await UndoAsync(person, deletion.Id)).StatusCode);
        }

        await using var ana = await ListenAsync(_ana);
        await OkAsync(UndoAsync(_marta, deletion.Id));
        var marker = await CreateAsync(_ana, Shared("Marca"));
        await ana.WaitForAsync(HouseholdEvents.CalendarEventUpserted, marker.Id.ToString());

        Assert.DoesNotContain(hidden.Id.ToString(), ana.Text);
        Assert.Equal(0, ana.Count(HouseholdEvents.CalendarChanged));
        Assert.Equal(EventVisibility.Private, (await CalendarAsync(_marta)).Events.Single(e => e.Id == hidden.Id).Visibility);
        Assert.Equal("Marca", Assert.Single((await CalendarAsync(_ana)).Events).Title);
        Assert.DoesNotContain(await HistoryAsync(_ana), a => a.IsUndo);
    }

    // --- Calendário subscrito -------------------------------------------------------

    [Fact]
    public async Task The_subscribed_calendar_never_has_the_others_and_has_yours_only_if_you_ask()
    {
        await SetUpAsync();
        await CreateAsync(_ana, Shared("Jantar"));
        var feeds = new Dictionary<string, string>();
        foreach (var person in new[] { _ana, _rui, _marta })
        {
            var feed = await ReadAsync<CalendarFeedDto>(person.Client.PostAsync($"{Home}/calendar-feed", null));
            Assert.False(feed.IncludesPrivate);
            feeds[person.Name] = new Uri(feed.Url).PathAndQuery;
        }

        using var anyone = _app.CreateClient();
        var before = (await anyone.GetAsync(feeds["Rui"])).Headers.ETag;
        await CreateAsync(_marta, Hidden(EventVisibility.Private));
        await CreateAsync(_marta, Hidden(EventVisibility.Busy, at: 18));
        var after = await anyone.GetAsync(feeds["Rui"]);
        var own = await anyone.GetStringAsync(feeds["Marta"]);
        await OkAsync(_marta.Client.PutAsJsonAsync($"{Home}/calendar-feed", new CalendarFeedOptionsRequest(true)));
        var ownWithPrivate = await anyone.GetStringAsync(feeds["Marta"]);

        // Igual ao que era: nem a ordem, nem uma linha a mais, nem o ETag dizem que há mais alguma coisa.
        Assert.Equal(before, after.Headers.ETag);
        Assert.DoesNotContain("SEGREDO", own);
        Assert.Equal(2, Regex.Count(ownWithPrivate, "CLASS:PRIVATE"));
        Assert.Equal(2, Regex.Count(ownWithPrivate, $"SUMMARY:{Secret}"));
        Assert.DoesNotContain("SEGREDO", await anyone.GetStringAsync(feeds["Ana"]));
    }

    // --- Contas ligadas ----------------------------------------------------------------

    [Fact]
    public async Task Linked_accounts_get_only_what_their_owner_sees_marked_as_private()
    {
        await SetUpAsync();
        await CreateAsync(_ana, Shared("Jantar"));
        await CreateAsync(_marta, Hidden(EventVisibility.Private) with { Recurrence = "FREQ=DAILY;COUNT=3" });
        await CreateAsync(_marta, Hidden(EventVisibility.Busy, at: 18));
        await ConnectAsync(_ana);
        await ConnectAsync(_marta);

        await SyncAsync(_ana);
        await SyncAsync(_marta);

        var ana = Assert.Single(GoogleOf(_ana).Live);
        Assert.Equal(("Jantar", false), (ana.Data.Title, ana.Data.IsPrivate));
        Assert.Equal(3, GoogleOf(_marta).Live.Count());
        Assert.All(GoogleOf(_marta).Live, e => Assert.Equal(e.Data.Title == Secret, e.Data.IsPrivate));
        Assert.All(GoogleOf(_marta).Live, e => Assert.DoesNotContain("Participantes", e.Data.Description ?? ""));
    }

    [Fact]
    public async Task What_is_created_in_the_linked_account_enters_as_the_person_chose()
    {
        await SetUpAsync();
        await ConnectAsync(_marta, EventVisibility.Busy);
        var calendar = GoogleNameOf(_marta);
        _google.PersonAdds(calendar, External(Secret, 10));
        _google.PersonAdds(calendar, External(Secret + " marcado", 12) with { IsPrivate = true });
        var connection = await SyncAsync(_marta);

        Assert.Equal(EventVisibility.Busy, connection.ImportVisibility);
        Assert.Equal([EventVisibility.Busy, EventVisibility.Private], (await CalendarAsync(_marta)).Events.Select(e => e.Visibility).Order());
        Assert.True(Assert.Single((await CalendarAsync(_ana)).Events).IsRedacted);
        Assert.Empty(await HistoryAsync(_ana));
        Assert.NotEmpty(await HistoryAsync(_marta));

        // Escolher "a casa" só conta daqui para a frente, e só a própria pessoa o muda.
        var url = $"{Home}/calendar-sync/{connection.Id}";
        var byOther = await _ana.Client.PutAsJsonAsync(url, new CalendarImportRequest(EventVisibility.Household), TestJson.Options);
        await OkAsync(_marta.Client.PutAsJsonAsync(url, new CalendarImportRequest(EventVisibility.Household), TestJson.Options));
        Tick();
        var open = _google.PersonAdds(calendar, External("Reunião da escola", 14));
        await SyncAsync(_marta);

        Assert.Equal(HttpStatusCode.NotFound, byOther.StatusCode);
        Assert.Equal(["Ocupado", "Reunião da escola"], (await CalendarAsync(_ana)).Events.Select(e => e.Title).Order());

        // Marcá-lo lá como privado esconde-o aqui (com o que dele se dizia); tirar a marca de outro não o mostra.
        Tick();
        _google.PersonChanges(calendar, open, e => e with { IsPrivate = true });
        foreach (var e in GoogleOf(_marta).Live.Where(e => e.Data.Title.Contains(Secret)).ToList())
        {
            _google.PersonChanges(calendar, e.Id, d => d with { IsPrivate = false, Location = "Outro sítio" });
        }

        await SyncAsync(_marta);
        Assert.Equal("Ocupado", Assert.Single((await CalendarAsync(_ana)).Events).Title);
        Assert.DoesNotContain("escola", await TextAsync(_ana, $"{Home}/activity"));
        Assert.DoesNotContain((await CalendarAsync(_marta)).Events, e => e.Visibility == EventVisibility.Household);
    }

    [Fact]
    public async Task Days_changed_in_the_linked_account_stay_as_private_as_the_series()
    {
        await SetUpAsync();
        await ConnectAsync(_marta, EventVisibility.Private);
        var calendar = GoogleNameOf(_marta);
        var series = _google.PersonAdds(calendar, External(Secret, 10) with { Recurrence = "FREQ=DAILY;COUNT=5" });
        await SyncAsync(_marta);
        Tick();
        _google.PersonChangesOccurrence(calendar, series, Day.AddDays(1), External(Secret + " mudado", 11, Day.AddDays(1)));
        await SyncAsync(_marta);

        Assert.Equal(5, (await CalendarAsync(_marta)).Occurrences.Count);
        Assert.Empty((await CalendarAsync(_ana)).Occurrences);
        Assert.Empty(await HistoryAsync(_ana));
    }

    // --- Avisos -------------------------------------------------------------------------

    [Fact]
    public async Task Reminders_go_only_to_the_owner_and_the_phone_does_not_say_what_it_is()
    {
        await SetUpAsync();
        foreach (var person in Members.Append(_marta))
        {
            await OkAsync(person.Client.PostAsJsonAsync("/api/notifications/devices",
                new RegisterDeviceRequest($"telemovel-{person.Name}", "android")));
        }

        await CreateAsync(_marta, Hidden(EventVisibility.Private) with { ReminderMinutes = [30] });
        // De manhã, o resumo; à tarde, o lembrete.
        _factory.Clock.SetUtcNow(At(Day, 7).AddMinutes(45));
        await RunRemindersAsync();
        await DispatchAsync();
        _factory.Clock.SetUtcNow(At(Day, 14).AddMinutes(31));
        await RunRemindersAsync();
        await DispatchAsync();

        var notifications = await QueryAsync(db => db.Notifications.AsNoTracking().ToList());
        var reminder = Assert.Single(notifications, n => n.Kind == NotificationKind.EventReminder);
        Assert.Equal((_marta.Id, $"Lembrete: {Secret} às 15:00"), (reminder.UserId, reminder.Title));
        Assert.All(notifications.Where(n => n.UserId != _marta.Id), n => Assert.DoesNotContain("SEGREDO", n.Title + n.Body));
        Assert.Contains(notifications, n => n.UserId == _marta.Id && n.Kind == NotificationKind.MorningSummary && n.Body!.Contains(Secret));

        Assert.All(_push.Sent, p => Assert.DoesNotContain("SEGREDO", p.Message.Title + p.Message.Body + string.Join(' ', p.Message.Data!.Values)));
        Assert.Contains(_push.Sent, p => p.Message.Title == "Tens um compromisso às 15:00" && p.Token == "telemovel-Marta");
        Assert.Contains(_push.Sent, p => p.Message.Body?.Contains("compromisso às 15:00") == true && p.Token == "telemovel-Marta");
    }

    // --- Sair e exportar ------------------------------------------------------------------

    [Fact]
    public async Task Whoever_leaves_takes_the_private_events_without_telling_the_house()
    {
        await SetUpAsync();
        await CreateAsync(_marta, Hidden(EventVisibility.Private) with { Recurrence = "FREQ=DAILY;COUNT=5" });
        await CreateAsync(_marta, Hidden(EventVisibility.Busy, at: 18));
        Assert.Contains("SEGREDO", await ExportAsync(_marta));
        Assert.DoesNotContain("SEGREDO", await ExportAsync(_ana));

        await OkAsync(_ana.Client.DeleteAsync($"{Home}/members/{_marta.Id}"));

        Assert.False(await QueryAsync(db => db.CalendarEvents.Any()));
        Assert.False(await QueryAsync(db => db.ActivityEntries.Any(a => a.Summary.Contains(Secret) || a.UndoData!.Contains(Secret))));
        Assert.DoesNotContain(await HistoryAsync(_ana), a => a.Summary.Contains("eventos"));
        Assert.Empty((await CalendarAsync(_ana)).Events);
    }

    [Fact]
    public async Task Undoing_a_deleted_series_does_not_bring_back_the_private_day_of_someone_who_left()
    {
        await SetUpAsync();
        var gym = await CreateAsync(_marta, Shared("Ginásio") with { Recurrence = "FREQ=DAILY;COUNT=4" });
        await OkAsync(_marta.Client.PutAsJsonAsync($"{Events}/{gym.Id}/occurrences/{Day:yyyy-MM-dd}?scope=this",
            Hidden(EventVisibility.Private), TestJson.Options));
        await OkAsync(_ana.Client.DeleteAsync($"{Events}/{gym.Id}"));
        await OkAsync(_ana.Client.DeleteAsync($"{Home}/members/{_marta.Id}"));

        var deletion = (await HistoryAsync(_ana)).First(a => a.CanUndo && a.Summary.Contains("Ginásio"));
        await OkAsync(UndoAsync(_ana, deletion.Id));

        Assert.Equal("Ginásio", Assert.Single((await CalendarAsync(_ana)).Events).Title);
        Assert.False(await QueryAsync(db => db.CalendarEvents.Any(e => e.OwnerUserId != null)));
    }

    // --- O código --------------------------------------------------------------------------

    /// <summary>
    /// Os ficheiros que leem eventos foram vistos um a um. Um novo tem de passar pelo <see cref="CalendarVisibility"/>
    /// (OpenTo ou VisibleTo) antes de entrar aqui, e ganhar um caso nos testes acima.
    /// </summary>
    [Fact]
    public void Events_are_only_read_in_the_places_that_were_checked()
    {
        var api = Path.GetFullPath(Path.Combine(Path.GetDirectoryName(ThisFile())!, "..", "..", "src", "Kubico.Api"));
        string[] expected =
        [
            "Activity/ActivityLog.cs", "Auth/AccountEndpoints.cs", "Calendar/CalendarEndpoints.cs", "Calendar/CalendarFeedEndpoints.cs",
            "Calendar/CalendarVisibility.cs", "Calendar/FreeTimeEndpoints.cs", "Calendar/Sync/CalendarSyncService.cs", "Care/CareEndpoints.cs", "Common/Maintenance.cs",
            "Households/MembershipService.cs", "Households/SearchEndpoints.cs", "Notifications/ReminderService.cs", "Notifications/WeeklyEmailService.cs",
        ];
        var found = Directory.EnumerateFiles(api, "*.cs", SearchOption.AllDirectories)
            .Select(f => (Path: Path.GetRelativePath(api, f).Replace('\\', '/'), File: f))
            .Where(f => !f.Path.StartsWith("obj/", StringComparison.Ordinal) && !f.Path.StartsWith("bin/", StringComparison.Ordinal))
            .Where(f => Regex.IsMatch(File.ReadAllText(f.File), @"\.CalendarEvents\b|Set<CalendarEvent>"))
            .Select(f => f.Path)
            .Order(StringComparer.Ordinal);

        Assert.Equal(expected, found);
    }

    private static string ThisFile([CallerFilePath] string path = "") => path;

    // --- Ajudas -------------------------------------------------------------------------------

    private string Home => $"/api/households/{_home}";

    private string Events => $"{Home}/events";

    private string Range => $"from={Day.AddDays(-3):yyyy-MM-dd}&to={Day.AddDays(20):yyyy-MM-dd}";

    private IEnumerable<string> EverythingReadable() =>
    [
        $"{Events}?{Range}", $"{Events}?{Range}&audience=household", $"{Home}/today", $"{Home}/today?audience=household",
        $"{Home}/activity", "/api/notifications", "/api/account/export", $"{Home}/calendar-sync", Home, $"{Home}/absences",
    ];

    private async Task SetUpAsync()
    {
        _ana = await PersonAsync("Ana");
        var household = await HouseholdTests.CreateHousehold(_ana.Client, "Casa");
        _home = household.Id;
        _marta = await PersonAsync("Marta", HouseholdRole.Adult);
        _rui = await PersonAsync("Rui", HouseholdRole.Adult);
        _rita = await PersonAsync("Rita", HouseholdRole.Child);
        _guest = await PersonAsync("Convidado", HouseholdRole.Guest);
        _stranger = await PersonAsync("Vizinho");
    }

    private async Task<Person> PersonAsync(string name, HouseholdRole? role = null)
    {
        var client = _app.CreateClient();
        var auth = await ReadAsync<AuthResponse>(client.PostAsJsonAsync("/api/auth/register",
            new RegisterRequest($"{Guid.NewGuid():N}@kubico.test", "palavra-passe-segura", name)));
        client.DefaultRequestHeaders.Authorization = new("Bearer", auth.AccessToken);
        if (role is { } member)
        {
            await NotificationTests.Join(_ana.Client, client, _home, member);
        }

        return new Person(name, client, auth.User.Id, auth.AccessToken);
    }

    private static DateTimeOffset At(DateOnly day, int hour) => ZonedTime.ToInstant(day.ToDateTime(new TimeOnly(hour, 0)), Lisbon);

    private SaveEventRequest Shared(string title, DateOnly? day = null, int at = 15) =>
        new(title, StartsAt: At(day ?? Day, at), EndsAt: At(day ?? Day, at).AddHours(1));

    private SaveEventRequest Hidden(EventVisibility visibility, DateOnly? day = null, int at = 15) =>
        Shared(Secret, day, at) with { Notes = Secret + " notas", Location = Secret + " local", Visibility = visibility };

    private ExternalEventData External(string title, int at, DateOnly? day = null) =>
        new(title, null, null, At(day ?? Day, at), At(day ?? Day, at).AddHours(1), null, null);

    private async Task<CalendarEventDto> CreateAsync(Person person, SaveEventRequest request) =>
        await ReadAsync<CalendarEventDto>(person.Client.PostAsJsonAsync(Events, request, TestJson.Options));

    private async Task<CalendarDto> CalendarAsync(Person person) => await ReadAsync<CalendarDto>(person.Client.GetAsync($"{Events}?{Range}"));

    private Task<string> CalendarTextAsync(Person person) => TextAsync(person, $"{Events}?{Range}");

    private static async Task<string> TextAsync(Person person, string url) =>
        await (await person.Client.GetAsync(url)).Content.ReadAsStringAsync();

    private static async Task<string> ExportAsync(Person person)
    {
        var response = await person.Client.GetAsync("/api/account/export");
        response.EnsureSuccessStatusCode();
        return await response.Content.ReadAsStringAsync();
    }

    private async Task<IReadOnlyList<ActivityDto>> HistoryAsync(Person person) =>
        [.. (await ReadAsync<List<ActivityDto>>(person.Client.GetAsync($"{Home}/activity"))).Where(a => a.Module == HouseholdModule.Calendar)];

    private Task<HttpResponseMessage> UndoAsync(Person person, long id) => person.Client.PostAsync($"{Home}/activity/{id}/undo", null);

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

    private void Tick() => _factory.Clock.Advance(TimeSpan.FromMinutes(1));

    private async Task<T> QueryAsync<T>(Func<KubicoDbContext, T> query)
    {
        await using var scope = _app.Services.CreateAsyncScope();
        return query(scope.ServiceProvider.GetRequiredService<KubicoDbContext>());
    }

    private async Task RunRemindersAsync()
    {
        await using var scope = _app.Services.CreateAsyncScope();
        await scope.ServiceProvider.GetRequiredService<ReminderService>().RunAsync(default);
    }

    private async Task DispatchAsync()
    {
        await using var scope = _app.Services.CreateAsyncScope();
        await scope.ServiceProvider.GetRequiredService<NotificationDispatcher>().DispatchAsync(default);
    }

    /// <summary>Cada conta tem o seu calendário "Kubico · Casa": o id guarda-se na ligação.</summary>
    private readonly Dictionary<Guid, FakeCalendar> _calendars = [];

    private FakeCalendar GoogleOf(Person person) => _calendars[person.Id];

    /// <summary>O nome é igual para todos; nos testes em que a pessoa cria coisas lá, só há uma conta ligada.</summary>
    private string GoogleNameOf(Person person) => GoogleOf(person).Name;

    private async Task ConnectAsync(Person person, EventVisibility? import = null)
    {
        var authorize = await ReadAsync<CalendarAuthorizationDto>(person.Client.PostAsync(
            $"{Home}/calendar-sync/google/authorize" + (import is { } choice ? $"?importVisibility={choice}" : ""), null));
        var query = QueryHelpers.ParseQuery(new Uri(authorize.Url).Query);
        using var browser = _app.CreateClient();
        var page = await browser.GetStringAsync(
            $"{new Uri(query["redirect_uri"].ToString()).AbsolutePath}?code=ok:{person.Name}@example.com&state={Uri.EscapeDataString(query["state"].ToString())}");
        var pending = WebUtility.HtmlDecode(Regex.Match(page, "name=\"pending\" value=\"([^\"]+)\"").Groups[1].Value);
        var known = _google.Calendars.Values.ToHashSet();
        await OkAsync(browser.PostAsync("/api/calendar-sync/callback/google/confirm", new FormUrlEncodedContent(
            new Dictionary<string, string> { ["pending"] = pending, ["decision"] = "connect" })));
        _calendars[person.Id] = _google.Calendars.Values.Single(c => !known.Contains(c));
    }

    private async Task<CalendarConnectionDto> SyncAsync(Person person)
    {
        var connection = Assert.Single((await ReadAsync<CalendarSyncDto>(person.Client.GetAsync($"{Home}/calendar-sync"))).Connections);
        return await ReadAsync<CalendarConnectionDto>(person.Client.PostAsync($"{Home}/calendar-sync/{connection.Id}/sync", null));
    }

    private async Task<Listener> ListenAsync(Person person)
    {
        var connection = new HubConnectionBuilder()
            .WithUrl(new Uri(_app.Server.BaseAddress, HouseholdHub.Path), options =>
            {
                options.HttpMessageHandlerFactory = _ => _app.Server.CreateHandler();
                options.Transports = HttpTransportType.LongPolling;
                options.AccessTokenProvider = () => Task.FromResult<string?>(person.Token);
            })
            .Build();
        var listener = new Listener(connection);
        await connection.StartAsync();
        await connection.InvokeAsync("JoinHousehold", _home);
        return listener;
    }

    /// <summary>Tudo o que chega a um aparelho, em texto, seja qual for o evento (os de um só argumento, como os do calendário).</summary>
    private sealed class Listener : IAsyncDisposable
    {
        private readonly HubConnection _connection;
        private readonly ConcurrentQueue<(string Name, string Json)> _messages = new();

        public Listener(HubConnection connection)
        {
            _connection = connection;
            foreach (var name in typeof(HouseholdEvents).GetFields(BindingFlags.Public | BindingFlags.Static).Select(f => (string)f.GetValue(null)!))
            {
                connection.On<JsonElement>(name, json => _messages.Enqueue((name, json.GetRawText())));
            }
        }

        public string Text => string.Join('\n', _messages.Select(m => $"{m.Name} {m.Json}"));

        public int Count(string name) => _messages.Count(m => m.Name == name);

        public async Task WaitForAsync(string name, string text = "")
        {
            var deadline = DateTime.UtcNow.AddSeconds(10);
            while (!_messages.Any(m => m.Name == name && m.Json.Contains(text)))
            {
                Assert.True(DateTime.UtcNow < deadline, $"não chegou {name} {text}");
                await Task.Delay(20);
            }
        }

        public ValueTask DisposeAsync() => _connection.DisposeAsync();
    }
}
