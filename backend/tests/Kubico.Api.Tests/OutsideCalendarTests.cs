using System.Diagnostics;
using System.Net;
using System.Net.Http.Json;
using System.Text;
using System.Text.Json;
using Kubico.Api.Calendar;
using Kubico.Api.Home;
using Kubico.Api.Households;
using Kubico.Domain.Calendar;
using Kubico.Domain.Households;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;

namespace Kubico.Api.Tests;

/// <summary>Calendários de fora: o que aparece e a quem, quem os junta, e o que um endereço mal-intencionado consegue (nada).</summary>
public sealed class OutsideCalendarTests : IDisposable
{
    private const string School = "https://escola.test/turma.ics?chave=segredo";

    private readonly KubicoApiFactory _factory = new();

    public void Dispose() => _factory.Dispose();

    [Fact]
    public async Task A_school_calendar_shows_up_for_the_whole_family_only_to_look_at()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(_factory);
        var (child, childId, _) = await Fase1.ChildProfileAsync(_factory, mum, household, "Rita");
        var day = _factory.Today.AddDays(7);
        // Uma aula semanal (falta uma semana e muda noutra), uma visita de dia inteiro e uma coisa privada.
        _factory.OutsideCalendars.Set(School, FakeOutsideCalendars.Ics(
            $"UID:aula\nSUMMARY:Natação\nLOCATION:Piscina\nDTSTART:{Utc(day, 15)}\nDTEND:{Utc(day, 16)}\nRRULE:FREQ=WEEKLY;COUNT=4\nEXDATE:{Utc(day.AddDays(7), 15)}",
            $"UID:aula\nRECURRENCE-ID:{Utc(day.AddDays(14), 15)}\nSUMMARY:Natação (prova)\nDTSTART:{Utc(day.AddDays(14), 17)}\nDTEND:{Utc(day.AddDays(14), 18)}",
            $"SUMMARY:Visita de estudo\nDTSTART;VALUE=DATE:{day:yyyyMMdd}\nDTEND;VALUE=DATE:{day.AddDays(1):yyyyMMdd}",
            $"SUMMARY:Reunião secreta\nCLASS:PRIVATE\nDTSTART:{Utc(day, 9)}\nDTEND:{Utc(day, 10)}"));

        var created = await PostAsync(mum, household, new("Escola", School.Replace("https", "webcal"), childId));
        Assert.Equal(HttpStatusCode.Created, created.StatusCode);
        var body = await created.Content.ReadAsStringAsync();
        Assert.DoesNotContain("segredo", body);

        var seen = await OutsideAsync(child, household, day, day.AddDays(30));
        Assert.Equal(
            ["Visita de estudo", "Ocupado", "Natação", "Natação (prova)", "Natação"],
            seen.Select(e => e.Title));
        Assert.All(seen, e => Assert.Equal(childId, e.UserId));
        Assert.Equal(day, seen[0].EndDate);
        Assert.Equal((true, null), (seen[1].IsBusy, seen[1].Location));
        Assert.Equal(("Piscina", "Escola"), (seen[2].Location, seen[2].Calendar));

        // Não são eventos da casa: nem na lista de eventos, nem nos conflitos, nem no endereço subscrito.
        using var calendar = JsonDocument.Parse(await mum.GetStringAsync(Events(household, day, day)));
        Assert.Equal(0, calendar.RootElement.GetProperty("events").GetArrayLength());
        var feed = (await (await mum.PostAsync($"/api/households/{household}/calendar-feed", null)).Content.ReadFromJsonAsync<JsonElement>())
            .GetProperty("url").GetString()!;
        Assert.DoesNotContain("Natação", await _factory.CreateClient().GetStringAsync(new Uri(feed).PathAndQuery));

        // Encontra-se na procura, uma vez por coisa que se repete; o que lá é privado não se encontra.
        var hits = await SearchAsync(mum, household, "natacao");
        Assert.Equal(["Natação", "Natação (prova)"], hits.Order());
        Assert.Empty(await SearchAsync(mum, household, "secreta"));

        // O endereço guarda-se cifrado.
        await using var scope = _factory.Services.CreateAsyncScope();
        var row = await scope.ServiceProvider.GetRequiredService<KubicoDbContext>().OutsideCalendars.SingleAsync();
        Assert.DoesNotContain("segredo", row.ProtectedUrl);
        // Mas entra na exportação de quem o juntou.
        Assert.Contains("chave=segredo", await mum.GetStringAsync("/api/account/export"));
    }

    [Fact]
    public async Task My_work_calendar_shows_as_busy_or_not_at_all_to_the_others()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(_factory);
        var (dad, dadId) = await Fase1.MemberAsync(_factory, mum, household, "Pai", HouseholdRole.Adult);
        var day = _factory.Today.AddDays(1);
        _factory.OutsideCalendars.Set("https://trabalho.test/a.ics", FakeOutsideCalendars.Ics(
            $"SUMMARY:Entrevista\nLOCATION:Sala 3\nDTSTART:{Utc(day, 10)}\nDTEND:{Utc(day, 11)}"));

        var busy = await CreateAsync(dad, household, new("Trabalho", "https://trabalho.test/a.ics", null, EventVisibility.Busy));
        Assert.Equal("Entrevista", Assert.Single(await OutsideAsync(dad, household, day, day)).Title);
        var other = Assert.Single(await OutsideAsync(mum, household, day, day));
        Assert.Equal(("Ocupado", null, null, dadId), (other.Title, other.Location, other.Calendar, other.UserId));
        Assert.Equal("Ocupado", Assert.Single(await OutsideAsync(dad, household, day, day, "&audience=household")).Title);
        Assert.Empty(await SearchAsync(mum, household, "entrevista"));
        Assert.Empty(await ListAsync(mum, household));

        // Para os outros, não existe: nem quem administra o muda ou apaga.
        var url = $"/api/households/{household}/outside-calendars/{busy.Id}";
        Assert.Equal(HttpStatusCode.NotFound, (await mum.DeleteAsync(url)).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await mum.PostAsync($"{url}/refresh", null)).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await mum.PutAsJsonAsync(url, new SaveOutsideCalendarRequest("Meu"), TestJson.Options)).StatusCode);

        (await dad.PutAsJsonAsync(url, new SaveOutsideCalendarRequest("Trabalho", Visibility: EventVisibility.Private), TestJson.Options)).EnsureSuccessStatusCode();
        Assert.Empty(await OutsideAsync(mum, household, day, day));
        Assert.Empty(await OutsideAsync(dad, household, day, day, "&audience=household"));
        Assert.Single(await OutsideAsync(dad, household, day, day));

        // Um da casa qualquer adulto o muda, mas só quem o juntou o pode esconder.
        (await dad.PutAsJsonAsync(url, new SaveOutsideCalendarRequest("Trabalho"), TestJson.Options)).EnsureSuccessStatusCode();
        Assert.Equal(HttpStatusCode.Forbidden,
            (await mum.PutAsJsonAsync(url, new SaveOutsideCalendarRequest("Trabalho", Visibility: EventVisibility.Private), TestJson.Options)).StatusCode);
        (await mum.PutAsJsonAsync(url, new SaveOutsideCalendarRequest("Do pai", MemberUserId: dadId), TestJson.Options)).EnsureSuccessStatusCode();

        // Quem sai leva os seus.
        (await mum.DeleteAsync($"/api/households/{household}/members/{dadId}")).EnsureSuccessStatusCode();
        Assert.Empty(await ListAsync(mum, household));
        Assert.Empty(await OutsideAsync(mum, household, day, day));
    }

    [Fact]
    public async Task Only_who_manages_the_calendar_adds_them_and_a_bad_address_is_said_right_away()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(_factory);
        var (child, _, _) = await Fase1.ChildProfileAsync(_factory, mum, household, "Rita");
        var (guest, _) = await Fase1.MemberAsync(_factory, mum, household, "Avó", HouseholdRole.Guest);
        var (stranger, strangerAuth) = await _factory.CreateUserAsync("Vizinho");
        _factory.OutsideCalendars.Set(School, FakeOutsideCalendars.Ics());

        Assert.Equal(HttpStatusCode.Forbidden, (await PostAsync(child, household, new("Escola", School))).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await PostAsync(guest, household, new("Escola", School))).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await PostAsync(stranger, household, new("Escola", School))).StatusCode);

        foreach (var bad in new[] { null, "", "escola", "ftp://escola.test/a.ics", "file:///etc/passwd", "https://eu:senha@escola.test/a.ics" })
        {
            Assert.Equal(HttpStatusCode.BadRequest, (await PostAsync(mum, household, new("Escola", bad))).StatusCode);
        }

        Assert.Equal(HttpStatusCode.UnprocessableEntity, (await PostAsync(mum, household, new("Escola", "https://nada.test/a.ics"))).StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, (await PostAsync(mum, household, new("Escola", School, strangerAuth.User.Id))).StatusCode);
        Assert.Empty(await ListAsync(mum, household));

        // Repetir o pedido não o junta duas vezes; e há um máximo por casa.
        var id = Guid.NewGuid();
        Assert.Equal(HttpStatusCode.Created, (await PostAsync(mum, household, new("Escola", School, Id: id))).StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await PostAsync(mum, household, new("Escola", School, Id: id))).StatusCode);
        for (var i = 1; i < OutsideCalendar.MaxPerHousehold; i++)
        {
            await CreateAsync(mum, household, new($"Outro {i}", School));
        }

        Assert.Equal(HttpStatusCode.Conflict, (await PostAsync(mum, household, new("A mais", School))).StatusCode);
    }

    [Fact]
    public async Task It_is_read_again_every_few_hours_and_keeps_what_it_had_when_the_address_fails()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(_factory);
        var day = _factory.Today.AddDays(3);
        string One(string title) => FakeOutsideCalendars.Ics($"SUMMARY:{title}\nDTSTART;VALUE=DATE:{day:yyyyMMdd}");
        _factory.OutsideCalendars.Set(School, One("Teste"));
        var calendar = await CreateAsync(mum, household, new("Escola", School));
        Assert.Equal(0, await RunAsync());

        _factory.OutsideCalendars.Set(School, One("Teste adiado"));
        _factory.Clock.Advance(OutsideCalendar.Every);
        Assert.Equal(1, await RunAsync());
        Assert.Equal(0, await RunAsync());
        Assert.Equal("Teste adiado", Assert.Single(await OutsideAsync(mum, household, day, day)).Title);

        _factory.OutsideCalendars.Set(School, null);
        _factory.Clock.Advance(OutsideCalendar.Every);
        Assert.Equal(0, await RunAsync());
        Assert.NotNull(Assert.Single(await ListAsync(mum, household)).FailingSince);
        Assert.Single(await OutsideAsync(mum, household, day, day));
        var refresh = $"/api/households/{household}/outside-calendars/{calendar.Id}/refresh";
        Assert.Equal(HttpStatusCode.UnprocessableEntity, (await mum.PostAsync(refresh, null)).StatusCode);

        _factory.OutsideCalendars.Set(School, One("De volta"));
        Assert.Equal(HttpStatusCode.OK, (await mum.PostAsync(refresh, null)).StatusCode);
        Assert.Null(Assert.Single(await ListAsync(mum, household)).FailingSince);
        Assert.Equal("De volta", Assert.Single(await OutsideAsync(mum, household, day, day)).Title);

        // Duas leituras ao mesmo tempo nunca deixam os eventos repetidos.
        _factory.OutsideCalendars.Set(School, One("Mudou"));
        var statuses = await Fase1.ParallelAsync(4, _ => mum.PostAsync(refresh, null));
        Assert.All(statuses, s => Assert.True(s is HttpStatusCode.OK or HttpStatusCode.Conflict, s.ToString()));
        Assert.Equal("Mudou", Assert.Single(await OutsideAsync(mum, household, day, day)).Title);
    }

    [Fact]
    public async Task A_hostile_calendar_neither_breaks_nor_holds_the_server()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(_factory);
        var day = _factory.Today.AddDays(1);
        var start = $"DTSTART:{Utc(day, 9)}\r\nDTEND:{Utc(day, 10)}";
        var folded = new StringBuilder("BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:1\r\n").Append(start).Append("\r\nSUMMARY:x");
        for (var i = 0; i < 1_200_000; i++)
        {
            folded.Append("\r\n a");
        }

        folded.Append("\r\nEND:VEVENT\r\nEND:VCALENDAR");
        var nested = "BEGIN:VCALENDAR\r\n" + string.Concat(Enumerable.Repeat("BEGIN:VEVENT\r\n", 100_000));
        var many = FakeOutsideCalendars.Ics([.. Enumerable.Range(0, 20_000)
            .Select(i => $"UID:{i}\nSUMMARY:e{i}\nDTSTART:20200101T{i % 24:00}0000Z\nRRULE:FREQ=DAILY")]);
        var odd = FakeOutsideCalendars.Ics(
            "SUMMARY:sem data", "SUMMARY:ano 1\nDTSTART:00010101T000000Z", "SUMMARY:ano 9999\nDTSTART;VALUE=DATE:99991231",
            $"SUMMARY:segundos\n{start}\nRRULE:FREQ=SECONDLY", $"SUMMARY:ao contrário\nDTSTART:{Utc(day, 9)}\nDTEND:{Utc(day.AddDays(-3), 9)}",
            $"SUMMARY:{new string('a', 197)}\ud83d\ude00\ud83d\ude00\ud83d\ude00\n{start}", $"SUMMARY:{start.Length}\nDTSTART;TZID=Nao/Existe:{day:yyyyMMdd}T090000");

        var clock = Stopwatch.StartNew();
        foreach (var (name, text) in new[] { ("dobras", folded.ToString()), ("fundo", nested), ("muitos", many), ("estranho", odd) })
        {
            _factory.OutsideCalendars.Set($"https://{name}.test/a.ics", text);
            var response = await PostAsync(mum, household, new(name, $"https://{name}.test/a.ics"));
            var expected = name == "fundo" ? HttpStatusCode.UnprocessableEntity : HttpStatusCode.Created;
            Assert.True(response.StatusCode == expected, $"{name}: {response.StatusCode} {await response.Content.ReadAsStringAsync()}");
        }

        Assert.True(clock.Elapsed < TimeSpan.FromSeconds(40), $"{clock.Elapsed}");
        await using var scope = _factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<KubicoDbContext>();
        foreach (var calendar in await db.OutsideCalendars.AsNoTracking().ToListAsync())
        {
            Assert.True(await db.OutsideEvents.CountAsync(e => e.CalendarId == calendar.Id) <= OutsideCalendarService.MaxOccurrences);
            Assert.Equal(calendar.Name == "estranho" ? 1 : 0, calendar.Unsupported);
        }
    }

    [Fact]
    public async Task The_reader_follows_redirects_but_never_into_the_servers_own_network()
    {
        // Com a rede a sério: nem o próprio servidor, nem a rede de casa.
        using var guarded = new HttpClient(new HomeAssistantNetwork(false).Handler()) { Timeout = TimeSpan.FromSeconds(3) };
        foreach (var url in new[] { "http://localhost:1/a.ics", "http://127.0.0.1/a.ics", "http://192.168.1.1/a.ics", "http://169.254.169.254/latest", "http://[::1]/a.ics" })
        {
            var error = await Assert.ThrowsAsync<OutsideCalendarException>(() => new OutsideCalendarReader(guarded).ReadAsync(new Uri(url), null, default));
            Assert.Equal(OutsideCalendarException.Unreadable, error.Message);
        }

        var asked = new List<string>();
        using var fake = new HttpClient(new Handler(request =>
        {
            asked.Add(request.RequestUri!.AbsoluteUri);
            return request.RequestUri.AbsolutePath switch
            {
                "/a" => Redirect("/b"),
                "/b" when request.Headers.IfNoneMatch.Count > 0 => new HttpResponseMessage(HttpStatusCode.NotModified),
                "/b" => new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent("BEGIN:VCALENDAR\r\nEND:VCALENDAR"), Headers = { { "ETag", "\"1\"" } } },
                "/volta" => Redirect("/volta"),
                "/ficheiro" => Redirect("file:///etc/passwd"),
                "/pagina" => new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent("<html>Entrar</html>") },
                _ => new HttpResponseMessage(HttpStatusCode.NotFound),
            };
        }));
        var reader = new OutsideCalendarReader(fake);
        var read = await reader.ReadAsync(new Uri("https://x.test/a"), null, default);
        Assert.Equal(("BEGIN:VCALENDAR\r\nEND:VCALENDAR", "\"1\""), (read.Text, read.ETag));
        Assert.Null((await reader.ReadAsync(new Uri("https://x.test/a"), read.ETag, default)).Text);
        asked.Clear();
        foreach (var path in new[] { "volta", "ficheiro", "pagina", "nada" })
        {
            await Assert.ThrowsAsync<OutsideCalendarException>(() => reader.ReadAsync(new Uri($"https://x.test/{path}"), null, default));
        }

        Assert.True(asked.Count < 12);

        static HttpResponseMessage Redirect(string to) => new(HttpStatusCode.Found) { Headers = { Location = new Uri(to, UriKind.RelativeOrAbsolute) } };
    }

    private sealed class Handler(Func<HttpRequestMessage, HttpResponseMessage> answer) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct) => Task.FromResult(answer(request));
    }

    private static string Utc(DateOnly day, int hour) => $"{day:yyyyMMdd}T{hour:00}0000Z";

    private static string Events(Guid household, DateOnly from, DateOnly to) =>
        $"/api/households/{household}/events?from={from:yyyy-MM-dd}&to={to:yyyy-MM-dd}";

    private static Task<HttpResponseMessage> PostAsync(HttpClient client, Guid household, SaveOutsideCalendarRequest request) =>
        client.PostAsJsonAsync($"/api/households/{household}/outside-calendars", request, TestJson.Options);

    private static async Task<OutsideCalendarDto> CreateAsync(HttpClient client, Guid household, SaveOutsideCalendarRequest request)
    {
        var response = await PostAsync(client, household, request);
        Assert.True(response.IsSuccessStatusCode, await response.Content.ReadAsStringAsync());
        return (await response.Content.ReadFromJsonAsync<OutsideCalendarDto>(TestJson.Options))!;
    }

    private static async Task<List<OutsideCalendarDto>> ListAsync(HttpClient client, Guid household) =>
        (await client.GetFromJsonAsync<List<OutsideCalendarDto>>($"/api/households/{household}/outside-calendars", TestJson.Options))!;

    private static async Task<List<OutsideEventDto>> OutsideAsync(HttpClient client, Guid household, DateOnly from, DateOnly to, string more = "") =>
        (await client.GetFromJsonAsync<JsonElement>(Events(household, from, to) + more)).GetProperty("outside")
            .Deserialize<List<OutsideEventDto>>(TestJson.Options)!;

    private static async Task<List<string>> SearchAsync(HttpClient client, Guid household, string text)
    {
        using var response = await client.PostAsJsonAsync($"/api/households/{household}/search", new SearchRequest(text));
        response.EnsureSuccessStatusCode();
        return [.. (await response.Content.ReadFromJsonAsync<SearchDto>(TestJson.Options))!.Hits.Select(h => h.Title)];
    }

    private async Task<int> RunAsync()
    {
        await using var scope = _factory.Services.CreateAsyncScope();
        return await scope.ServiceProvider.GetRequiredService<OutsideCalendarService>().RunAsync(default);
    }
}
