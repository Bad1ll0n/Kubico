using System.Net;
using System.Net.Http.Json;
using System.Text.RegularExpressions;
using Kubico.Api.Calendar;
using Kubico.Api.Chores;
using Kubico.Api.Common;
using Kubico.Api.Notifications;
using Kubico.Domain.Calendar;
using Kubico.Domain.Households;
using Kubico.Domain.Notifications;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Options;

namespace Kubico.Api.Tests;

/// <summary>O resumo semanal por email. Cada teste tem o seu servidor, porque avança o relógio.</summary>
public sealed class WeeklyEmailTests : IDisposable
{
    private const string Preferences = "/api/notifications/preferences";
    private const string Example = "/api/notifications/weekly-email/example";
    private static readonly TimeZoneInfo Lisbon = TimeZoneInfo.FindSystemTimeZoneById("Europe/Lisbon");

    private readonly KubicoApiFactory _factory = new();

    /// <summary>O próximo domingo (nunca hoje).</summary>
    private DateOnly Sunday => _factory.Today.AddDays(7 - (int)_factory.Today.DayOfWeek);

    [Fact]
    public async Task On_sunday_evening_it_goes_once_to_who_turned_it_on_with_only_what_they_see()
    {
        var (mum, mumAuth, household) = await Fase1.HouseholdAsync(_factory, "A <casa> & nós");
        var mumId = mumAuth.User.Id;
        var (dad, dadId) = await Fase1.MemberAsync(_factory, mum, household, "Pai", HouseholdRole.Adult);
        var sunday = Sunday;
        var events = $"/api/households/{household}/events";
        async Task Event(HttpClient who, string title, int day, Guid? person = null, EventVisibility? visibility = null) =>
            await NotificationTests.Post<CalendarEventDto>(who, events, new SaveEventRequest(title,
                StartsAt: At(sunday.AddDays(day), 17), EndsAt: At(sunday.AddDays(day), 18),
                ParticipantUserIds: person is { } p ? [p] : [], Visibility: visibility));
        await Event(mum, "Natação <b>", 2, mumId);
        await Event(mum, "Jantar de todos", 7);
        await Event(mum, "Reunião do pai", 3, dadId);
        await Event(mum, "Surpresa secreta", 4, mumId, EventVisibility.Private);
        await Event(dad, "Segredo do pai", 4, dadId, EventVisibility.Private);
        await Event(mum, "Já não é nesta semana", 8, mumId);
        var chores = $"/api/households/{household}/chores";
        await NotificationTests.Post<ChoreDto>(mum, chores, new SaveChoreRequest("Regar as plantas", DueDate: sunday.AddDays(1), AssigneeUserId: mumId));
        await NotificationTests.Post<ChoreDto>(mum, chores, new SaveChoreRequest("Lavar o carro", DueDate: sunday.AddDays(1), AssigneeUserId: dadId));
        await NotificationTests.Post<ChoreDto>(mum, chores, new SaveChoreRequest("Arrumar a garagem", DueDate: _factory.Today, AssigneeUserId: mumId));

        // O pai não o liga, e por isso não recebe nada.
        await TurnOnAsync(mum);

        SetClock(sunday, 18, 59);
        Assert.Equal(0, await RunAsync());
        SetClock(sunday, 19, 1);
        Assert.Equal(1, await RunAsync());
        Assert.Equal(0, await RunAsync());

        var mail = Assert.Single(_factory.Emails.Sent);
        Assert.Equal(await EmailOfAsync(mumId), mail.To);
        Assert.Equal("A tua semana em A <casa> & nós", mail.Subject);
        foreach (var text in new[] { mail.Body, mail.Html! })
        {
            Assert.Contains("17:00", text);
            Assert.Contains("Jantar de todos", text);
            Assert.Contains("Compromisso", text);
            Assert.Contains("Regar as plantas", text);
            Assert.Contains("Arrumar a garagem", text);
            foreach (var hidden in new[] { "Surpresa", "Segredo", "Reunião do pai", "Lavar o carro", "Já não é nesta semana" })
            {
                Assert.DoesNotContain(hidden, text);
            }
        }

        // O que as pessoas escrevem não vira HTML.
        Assert.Contains("Natação &lt;b&gt;", mail.Html);
        Assert.DoesNotContain("<casa>", mail.Html);
        // Dia a dia, por ordem.
        Assert.True(mail.Body.IndexOf("Regar", StringComparison.Ordinal) < mail.Body.IndexOf("Natação", StringComparison.Ordinal));
        Assert.True(mail.Body.IndexOf("Natação", StringComparison.Ordinal) < mail.Body.IndexOf("Jantar", StringComparison.Ordinal));
        Assert.Contains("Segunda-feira, ", mail.Body);
        // Não fica como aviso na app.
        Assert.False(await QueryAsync(db => db.Notifications.AnyAsync(n => n.Kind == NotificationKind.WeeklyEmail)));
    }

    [Fact]
    public async Task A_failure_is_retried_until_monday_noon_and_a_refused_address_is_not()
    {
        var (mum, mumAuth, household) = await Fase1.HouseholdAsync(_factory);
        var mumId = mumAuth.User.Id;
        var sunday = Sunday;
        await NotificationTests.Post<ChoreDto>(mum, $"/api/households/{household}/chores",
            new SaveChoreRequest("Lixo", DueDate: sunday.AddDays(2), AssigneeUserId: mumId));
        await TurnOnAsync(mum);

        SetClock(sunday, 19, 1);
        Assert.Equal(0, await RunAsync(new BrokenSender(new TimeoutException()), failures: 1));
        SetClock(sunday.AddDays(1), 9, 0);
        Assert.Equal(1, await RunAsync());

        SetClock(sunday.AddDays(7), 19, 1);
        await NotificationTests.Post<ChoreDto>(mum, $"/api/households/{household}/chores",
            new SaveChoreRequest("Vidro", DueDate: sunday.AddDays(9), AssigneeUserId: mumId));
        Assert.Equal(0, await RunAsync(new BrokenSender(new EmailRejectedException(new FormatException()))));
        Assert.Equal(0, await RunAsync());

        // Depois do meio-dia de segunda-feira já não serve.
        SetClock(sunday.AddDays(15), 12, 1);
        await NotificationTests.Post<ChoreDto>(mum, $"/api/households/{household}/chores",
            new SaveChoreRequest("Papel", DueDate: sunday.AddDays(16), AssigneeUserId: mumId));
        Assert.Equal(0, await RunAsync());
        Assert.Single(_factory.Emails.Sent);
    }

    [Fact]
    public async Task Several_servers_at_the_same_time_send_it_once_and_an_empty_week_sends_nothing()
    {
        var (mum, mumAuth, household) = await Fase1.HouseholdAsync(_factory);
        var mumId = mumAuth.User.Id;
        await TurnOnAsync(mum);
        SetClock(Sunday, 19, 1);
        Assert.Equal(0, await RunAsync());

        await NotificationTests.Post<ChoreDto>(mum, $"/api/households/{household}/chores",
            new SaveChoreRequest("Lixo", DueDate: _factory.Today.AddDays(2), AssigneeUserId: mumId));
        var runs = await Task.WhenAll(Enumerable.Range(0, 4).Select(_ => RunAsync()));
        Assert.Equal(1, runs.Sum());
        Assert.Single(_factory.Emails.Sent);
    }

    [Fact]
    public async Task The_link_asks_first_and_then_turns_it_off_without_signing_in()
    {
        var (mum, mumAuth, _) = await Fase1.HouseholdAsync(_factory);
        var mumId = mumAuth.User.Id;
        var (other, otherAuth, _) = await Fase1.HouseholdAsync(_factory, "Outra casa");
        var otherId = otherAuth.User.Id;
        await TurnOnAsync(mum);
        await TurnOnAsync(other);

        Assert.Equal(HttpStatusCode.NoContent, (await mum.PostAsync(Example, null)).StatusCode);
        var mail = await _factory.Emails.WaitForAsync(await EmailOfAsync(mumId));
        Assert.Contains("uma semana livre", mail.Body);
        var link = new Uri(mail.UnsubscribeUrl!).PathAndQuery;
        Assert.Contains(mail.UnsubscribeUrl!, mail.Body);

        var anonymous = _factory.CreateClient();
        var page = await anonymous.GetAsync(link);
        Assert.Equal("text/html", page.Content.Headers.ContentType!.MediaType);
        Assert.True((await PreferencesAsync(mum)).WeeklyEmail, "abrir a ligação só pergunta");

        Assert.Equal(HttpStatusCode.OK, (await anonymous.PostAsync(link, new FormUrlEncodedContent([new("List-Unsubscribe", "One-Click")]))).StatusCode);
        Assert.False((await PreferencesAsync(mum)).WeeklyEmail);
        Assert.True((await PreferencesAsync(other)).WeeklyEmail);
        Assert.NotEqual(mumId, otherId);

        foreach (var bad in new[] { "/api/email/unsubscribe", "/api/email/unsubscribe?token=abc", $"/api/email/unsubscribe?token={otherId}" })
        {
            Assert.Equal(HttpStatusCode.BadRequest, (await anonymous.GetAsync(bad)).StatusCode);
            Assert.Equal(HttpStatusCode.BadRequest, (await anonymous.PostAsync(bad, null)).StatusCode);
        }
    }

    [Fact]
    public async Task Examples_are_limited_go_in_the_persons_language_and_children_have_none()
    {
        var (mum, mumAuth, household) = await Fase1.HouseholdAsync(_factory);
        var mumId = mumAuth.User.Id;
        var (child, _, _) = await Fase1.ChildProfileAsync(_factory, mum, household, "Rita");
        (await mum.PutAsJsonAsync("/api/account/language", new { language = "en" })).EnsureSuccessStatusCode();

        var answers = await Task.WhenAll(Enumerable.Range(0, 7).Select(_ => mum.PostAsync(Example, null)));
        Assert.Equal(WeeklyEmailService.ExamplesPerDay, answers.Count(a => a.StatusCode == HttpStatusCode.NoContent));
        Assert.Equal(2, answers.Count(a => a.StatusCode == HttpStatusCode.TooManyRequests));
        Assert.StartsWith("Your week at ", (await _factory.Emails.WaitForAsync(await EmailOfAsync(mumId))).Subject);

        Assert.True((await PreferencesAsync(mum)).EmailAvailable);
        Assert.False((await PreferencesAsync(child)).EmailAvailable);
        Assert.Equal(HttpStatusCode.Forbidden, (await child.PostAsync(Example, null)).StatusCode);
        await TurnOnAsync(child);
        Assert.False((await PreferencesAsync(child)).WeeklyEmail);
    }

    [Fact]
    public async Task An_old_app_that_does_not_send_the_option_leaves_it_as_it_was()
    {
        var (mum, _, _) = await Fase1.HouseholdAsync(_factory);
        Assert.False((await PreferencesAsync(mum)).WeeklyEmail);
        await TurnOnAsync(mum);
        var saved = await PreferencesAsync(mum);
        (await mum.PutAsJsonAsync(Preferences, saved with { WeeklyEmail = null, MorningSummary = false }, TestJson.Options)).EnsureSuccessStatusCode();
        Assert.True((await PreferencesAsync(mum)).WeeklyEmail);
    }

    [Fact]
    public void Line_breaks_in_a_name_do_not_reach_the_subject()
    {
        var mail = WeeklyEmailContent.Compose("a@b.pt", new WeekAhead("Ana", "Casa\r\nBcc: x@y.pt", new DateOnly(2026, 12, 28), [], [], 1), "pt", null);
        Assert.DoesNotMatch(new Regex("[\r\n]"), mail.Subject);
        Assert.Contains("28 de dezembro a 3 de janeiro", mail.Body);
        Assert.Contains("a casa fez 1 tarefa.", mail.Body);
        Assert.DoesNotContain("Deixar de receber", mail.Html);
    }

    public void Dispose() => _factory.Dispose();

    private static DateTimeOffset At(DateOnly day, int hour, int minute = 0) =>
        ZonedTime.ToInstant(day.ToDateTime(new TimeOnly(hour, minute)), Lisbon);

    private void SetClock(DateOnly day, int hour, int minute) => _factory.Clock.SetUtcNow(At(day, hour, minute));

    private static async Task<NotificationPreferencesDto> PreferencesAsync(HttpClient client) =>
        (await client.GetFromJsonAsync<NotificationPreferencesDto>(Preferences, TestJson.Options))!;

    private static async Task TurnOnAsync(HttpClient client) =>
        (await client.PutAsJsonAsync(Preferences, await PreferencesAsync(client) with { WeeklyEmail = true }, TestJson.Options))
            .EnsureSuccessStatusCode();

    private Task<string> EmailOfAsync(Guid userId) => QueryAsync(db => db.Users.Where(u => u.Id == userId).Select(u => u.Email!).SingleAsync());

    private async Task<T> QueryAsync<T>(Func<KubicoDbContext, Task<T>> query)
    {
        await using var scope = _factory.Services.CreateAsyncScope();
        return await query(scope.ServiceProvider.GetRequiredService<KubicoDbContext>());
    }

    private async Task<int> RunAsync(IEmailSender? sender = null, int failures = 0)
    {
        await using var scope = _factory.Services.CreateAsyncScope();
        var service = sender is null
            ? scope.ServiceProvider.GetRequiredService<WeeklyEmailService>()
            : ActivatorUtilities.CreateInstance<WeeklyEmailService>(scope.ServiceProvider, sender);
        var sent = await service.RunAsync(default);
        Assert.Equal(failures, service.Failures);
        return sent;
    }

    private sealed class BrokenSender(Exception error) : IEmailSender
    {
        public Task SendAsync(EmailMessage message, CancellationToken ct) => Task.FromException(error);
    }
}
