using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using Kubico.Api.Notifications;
using Kubico.Api.School;
using Kubico.Domain.Households;
using Kubico.Domain.Notifications;
using Kubico.Domain.School;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;

namespace Kubico.Api.Tests;

/// <summary>A escola: quem vê e muda o horário, os trabalhos e os contactos, e o que aparece no Hoje.</summary>
public class SchoolTests(KubicoApiFactory factory) : IClassFixture<KubicoApiFactory>
{
    private static async Task<List<StudentDto>> School(HttpClient client, Guid household) =>
        (await client.GetFromJsonAsync<List<StudentDto>>($"/api/households/{household}/school", TestJson.Options))!;

    private static async Task<JsonElement> Today(HttpClient client, Guid household, string query = "") =>
        JsonDocument.Parse(await client.GetStringAsync($"/api/households/{household}/today{query}")).RootElement.GetProperty("school");

    [Fact]
    public async Task Adults_manage_the_childs_school_and_nobody_sees_another_adults()
    {
        var (mum, mumAuth, household) = await Fase1.HouseholdAsync(factory);
        var (dad, dadId) = await Fase1.MemberAsync(factory, mum, household, "Pai", HouseholdRole.Adult);
        var (guest, guestId) = await Fase1.MemberAsync(factory, mum, household, "Avó", HouseholdRole.Guest);
        var (child, childId, _) = await Fase1.ChildProfileAsync(factory, mum, household, "Rita");
        var (stranger, _) = await factory.CreateUserAsync("Vizinho");
        var url = $"/api/households/{household}/school";
        var card = new SchoolCardDto("Escola Básica", "3.º B", "Prof. Ana", "ana@escola.test", "210000000");

        Assert.Equal(HttpStatusCode.OK, (await mum.PutAsJsonAsync($"{url}/{childId}/card", card)).StatusCode);
        var day = factory.Today.DayOfWeek;
        List<LessonDto> lessons = [new(day, "10:30", "11:20", "Inglês"), new(day, "8:30", "10:00", "Matemática", "Sala 4")];
        Assert.Equal(HttpStatusCode.OK, (await dad.PutAsJsonAsync($"{url}/{childId}/lessons", new TimetableRequest(lessons), TestJson.Options)).StatusCode);

        // Gravar outra vez substitui; aulas sobrepostas ou ao contrário não se aceitam, e fica o que lá estava.
        Assert.Equal(HttpStatusCode.OK, (await mum.PutAsJsonAsync($"{url}/{childId}/lessons", new TimetableRequest(lessons), TestJson.Options)).StatusCode);
        List<LessonDto> overlapping = [new(day, "08:30", "10:00", "Matemática"), new(day, "09:30", "10:30", "Inglês")];
        Assert.Equal(HttpStatusCode.BadRequest, (await mum.PutAsJsonAsync($"{url}/{childId}/lessons", new TimetableRequest(overlapping), TestJson.Options)).StatusCode);
        List<LessonDto> backwards = [new(day, "10:00", "09:00", "Matemática")];
        Assert.Equal(HttpStatusCode.BadRequest, (await mum.PutAsJsonAsync($"{url}/{childId}/lessons", new TimetableRequest(backwards), TestJson.Options)).StatusCode);

        var seen = (await School(dad, household)).Single(s => s.UserId == childId);
        Assert.True(seen.CanEdit);
        Assert.Equal("Prof. Ana", seen.Card!.Teacher);
        Assert.Equal(["08:30", "10:30"], seen.Lessons.Select(l => l.Start));

        // A criança vê a sua e não muda o horário nem os contactos.
        var own = Assert.Single(await School(child, household));
        Assert.False(own.CanEdit);
        Assert.Equal(2, own.Lessons.Count);
        Assert.Equal(HttpStatusCode.Forbidden, (await child.PutAsJsonAsync($"{url}/{childId}/card", card)).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await child.PutAsJsonAsync($"{url}/{childId}/lessons", new TimetableRequest([]), TestJson.Options)).StatusCode);

        // Um adulto que estuda: só ele vê a sua escola. O convidado não vê a das crianças.
        Assert.Equal(HttpStatusCode.OK, (await dad.PutAsJsonAsync($"{url}/{dadId}/card", card)).StatusCode);
        Assert.DoesNotContain(await School(mum, household), s => s.UserId == dadId);
        Assert.Equal(HttpStatusCode.NotFound, (await mum.PutAsJsonAsync($"{url}/{dadId}/card", card)).StatusCode);
        Assert.Equal(guestId, Assert.Single(await School(guest, household)).UserId);
        Assert.Equal(HttpStatusCode.NotFound, (await guest.PutAsJsonAsync($"{url}/{childId}/card", card)).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await stranger.GetAsync(url)).StatusCode);
        Assert.NotEqual(mumAuth.User.Id, dadId);
    }

    [Fact]
    public async Task Children_add_and_finish_work_but_only_change_their_own_and_today_shows_what_is_left()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var (dad, dadId) = await Fase1.MemberAsync(factory, mum, household, "Pai", HouseholdRole.Adult);
        var (child, childId, _) = await Fase1.ChildProfileAsync(factory, mum, household, "Rita");
        var (other, otherId, _) = await Fase1.ChildProfileAsync(factory, mum, household, "Tomás");
        var url = $"/api/households/{household}/school";
        var today = factory.Today;

        var testId = Guid.NewGuid();
        var test = new SchoolWorkRequest(testId, SchoolWorkKind.Test, "Frações", today.AddDays(2), "Matemática");
        Assert.Equal(HttpStatusCode.Created, (await mum.PostAsJsonAsync($"{url}/{childId}/work", test, TestJson.Options)).StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await mum.PostAsJsonAsync($"{url}/{childId}/work", test, TestJson.Options)).StatusCode);

        var homeworkId = Guid.NewGuid();
        var homework = new SchoolWorkRequest(homeworkId, SchoolWorkKind.Homework, "Ficha 3", today.AddDays(1), "Português", Result: "18");
        var created = await child.PostAsJsonAsync($"{url}/{childId}/work", homework, TestJson.Options);
        Assert.Equal(HttpStatusCode.Created, created.StatusCode);
        Assert.Null((await created.Content.ReadFromJsonAsync<SchoolWorkDto>(TestJson.Options))!.Result);

        // Só muda o que juntou; o teste que a mãe marcou não. Os irmãos não veem nem mexem.
        Assert.Equal(HttpStatusCode.OK, (await child.PutAsJsonAsync($"{url}/work/{homeworkId}", homework with { Title = "Ficha 4" }, TestJson.Options)).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await child.PutAsJsonAsync($"{url}/work/{testId}", test, TestJson.Options)).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await child.DeleteAsync($"{url}/work/{testId}")).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await other.PutAsync($"{url}/work/{homeworkId}/done", null)).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await other.PostAsJsonAsync($"{url}/{childId}/work", homework with { Id = null }, TestJson.Options)).StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, (await child.PostAsJsonAsync($"{url}/{childId}/work", homework with { Id = null, Title = " " }, TestJson.Options)).StatusCode);

        // Um trabalho por fazer de anteontem conta; um teste que já passou e o que é para daqui a um mês, não.
        await mum.PostAsJsonAsync($"{url}/{childId}/work", new SchoolWorkRequest(null, SchoolWorkKind.Homework, "Atrasado", today.AddDays(-2)), TestJson.Options);
        await mum.PostAsJsonAsync($"{url}/{childId}/work", new SchoolWorkRequest(null, SchoolWorkKind.Test, "Passado", today.AddDays(-2)), TestJson.Options);
        await mum.PostAsJsonAsync($"{url}/{childId}/work", new SchoolWorkRequest(null, SchoolWorkKind.Test, "Longe", today.AddDays(30)), TestJson.Options);
        var student = Assert.Single((await Today(dad, household)).EnumerateArray());
        Assert.Equal(childId, student.GetProperty("userId").GetGuid());
        Assert.Equal(["Atrasado", "Ficha 4", "Frações"], student.GetProperty("work").EnumerateArray().Select(w => w.GetProperty("title").GetString()));
        Assert.Equal(0, (await Today(other, household)).GetArrayLength());
        Assert.Equal(JsonValueKind.Null, (await Today(mum, household, "?audience=household")).ValueKind);

        // Feito: sai do Hoje; desmarcar volta a pô-lo.
        Assert.Equal(HttpStatusCode.NoContent, (await child.PutAsync($"{url}/work/{homeworkId}/done", null)).StatusCode);
        Assert.Equal(2, (await Today(child, household))[0].GetProperty("work").GetArrayLength());
        Assert.Equal(HttpStatusCode.NoContent, (await mum.DeleteAsync($"{url}/work/{homeworkId}/done")).StatusCode);
        Assert.Equal(3, (await Today(child, household))[0].GetProperty("work").GetArrayLength());

        // As aulas de hoje aparecem, menos nas férias (os feriados testam-se pela data do relógio).
        List<LessonDto> lessons = [new(today.DayOfWeek, "08:30", "10:00", "Matemática")];
        await mum.PutAsJsonAsync($"{url}/{otherId}/lessons", new TimetableRequest(lessons), TestJson.Options);
        var isHoliday = Kubico.Domain.Calendar.PortugueseHolidays.Between(today, today).Any();
        Assert.Equal(isHoliday ? 0 : 1, (await Today(other, household)).GetArrayLength());
        await mum.PutAsJsonAsync($"{url}/{otherId}/card", new SchoolCardDto(PausedUntil: today));
        Assert.Equal(0, (await Today(other, household)).GetArrayLength());

        // Quem sai leva a sua escola.
        await dad.PostAsJsonAsync($"{url}/{dadId}/work", new SchoolWorkRequest(null, SchoolWorkKind.Test, "Exame", today.AddDays(3)), TestJson.Options);
        (await mum.DeleteAsync($"/api/households/{household}/members/{dadId}")).EnsureSuccessStatusCode();
        await using var scope = factory.Services.CreateAsyncScope();
        Assert.False(await scope.ServiceProvider.GetRequiredService<KubicoDbContext>().SchoolWorks.AnyAsync(w => w.UserId == dadId));
    }
}

/// <summary>Os lembretes da escola, com um servidor próprio (o relógio avança).</summary>
public class SchoolReminderTests : IDisposable
{
    private readonly KubicoApiFactory _factory = new();

    public void Dispose()
    {
        _factory.Dispose();
        GC.SuppressFinalize(this);
    }

    [Fact]
    public async Task At_six_the_student_and_the_adults_hear_about_tomorrow_and_about_tests_once()
    {
        var (mum, mumAuth, household) = await Fase1.HouseholdAsync(_factory);
        var (_, childId, _) = await Fase1.ChildProfileAsync(_factory, mum, household, "Rita");
        var url = $"/api/households/{household}/school";
        var today = _factory.Today;
        async Task<Guid> Add(SchoolWorkKind kind, string title, int inDays, string? subject = null)
        {
            var id = Guid.NewGuid();
            (await mum.PostAsJsonAsync($"{url}/{childId}/work", new SchoolWorkRequest(id, kind, title, today.AddDays(inDays), subject), TestJson.Options)).EnsureSuccessStatusCode();
            return id;
        }

        await Add(SchoolWorkKind.Homework, "Ficha 3", 1, "Português");
        await Add(SchoolWorkKind.Bring, "Autorização assinada", 1);
        await Add(SchoolWorkKind.Test, "Frações", 3, "Matemática");
        await Add(SchoolWorkKind.Test, "Verbos", 2, "Português");
        var done = await Add(SchoolWorkKind.Homework, "Já feito", 1);
        await mum.PutAsync($"{url}/work/{done}/done", null);

        var zone = TimeZoneInfo.FindSystemTimeZoneById("Europe/Lisbon");
        async Task RunAt(int days, int hour)
        {
            var local = today.AddDays(days).ToDateTime(new TimeOnly(hour, 1));
            _factory.Clock.SetUtcNow(new DateTimeOffset(local, zone.GetUtcOffset(local)).ToUniversalTime());
            await using var scope = _factory.Services.CreateAsyncScope();
            await scope.ServiceProvider.GetRequiredService<ReminderService>().RunAsync(default);
        }

        await RunAt(0, 17);
        await RunAt(0, 18);
        await RunAt(0, 18);
        await RunAt(0, 23);
        await using var check = _factory.Services.CreateAsyncScope();
        var db = check.ServiceProvider.GetRequiredService<KubicoDbContext>();
        async Task<List<string>> TitlesOf(Guid user)
        {
            var titles = await db.Notifications.AsNoTracking()
                .Where(n => n.Kind == NotificationKind.SchoolReminder && n.UserId == user)
                .Select(n => n.Title)
                .ToListAsync();
            return [.. titles.Order(StringComparer.Ordinal)];
        }

        var childTitles = await TitlesOf(childId);
        Assert.Equal(2, childTitles.Count);
        Assert.Contains("Teste daqui a 3 dias: Matemática: Frações", childTitles);
        var tomorrow = childTitles.Single(t => t.StartsWith("Para a escola amanhã: ", StringComparison.Ordinal));
        Assert.Contains("Português: Ficha 3", tomorrow);
        Assert.Contains("Autorização assinada", tomorrow);
        Assert.DoesNotContain("Já feito", tomorrow);
        Assert.Contains("Rita tem teste daqui a 3 dias: Matemática: Frações", await TitlesOf(mumAuth.User.Id));

        // Na véspera de cada teste, outra vez.
        await RunAt(1, 18);
        Assert.Contains("Teste amanhã: Português: Verbos", await TitlesOf(childId));
        Assert.Contains("Rita tem teste amanhã: Português: Verbos", await TitlesOf(mumAuth.User.Id));
    }
}
