using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using Kubico.Api.Calendar;
using Kubico.Api.Care;
using Kubico.Api.Chores;
using Kubico.Api.Common;
using Kubico.Api.Health;
using Kubico.Api.Households;
using Kubico.Api.Notifications;
using Kubico.Api.Planning;
using Kubico.Domain.Calendar;
using Kubico.Domain.Chores;
using Kubico.Domain.Households;
using Kubico.Domain.Notifications;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;

namespace Kubico.Api.Tests;

/// <summary>"Fica com as crianças": quem vê a folha e quando, o convite com fim, e o que acontece quando acaba.</summary>
public sealed class CareTests : IDisposable
{
    private readonly KubicoApiFactory _factory = new();

    public void Dispose() => _factory.Dispose();

    [Fact]
    public async Task The_caregiver_sees_the_sheet_from_the_day_before_until_the_end_and_nobody_else_does()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(_factory);
        var (gran, granId) = await Fase1.MemberAsync(_factory, mum, household, "Avó", HouseholdRole.Guest);
        var (guest, _) = await Fase1.MemberAsync(_factory, mum, household, "Tio", HouseholdRole.Guest);
        var (rita, ritaId, _) = await Fase1.ChildProfileAsync(_factory, mum, household, "Rita");
        var (_, tomasId, _) = await Fase1.ChildProfileAsync(_factory, mum, household, "Tomás");
        var (stranger, _) = await _factory.CreateUserAsync("Vizinho");
        var house = $"/api/households/{household}";
        var day = _factory.Today.AddDays(3);

        await Ok(mum.PutAsJsonAsync($"{house}/care/info", new CareInfoDto("Rua das Flores 1", "Alarme: 4711",
            [new("Vizinha Ana", "912 000 000")], [new(ritaId, "Deita-se às 21h"), new(tomasId, "Só com o urso")])));
        await Ok(mum.PutAsJsonAsync($"{house}/health/{ritaId}/card", new HealthCardRequest(new HealthCard(Allergies: "Amendoim"))));
        var medicine = Guid.NewGuid();
        await Ok(mum.PostAsJsonAsync($"{house}/health/{ritaId}/medications", new MedicationRequest(medicine, "Xarope", "5 ml", ["08:00", "20:00"])));
        await Ok(mum.PostAsJsonAsync($"{house}/health/{tomasId}/medications", new MedicationRequest(null, "Gotas", null, ["20:00"])));
        await Ok(mum.PostAsJsonAsync($"{house}/chores", new SaveChoreRequest(
            "Rotina da noite", DueDate: day, Recurrence: ChoreRecurrence.Daily, AssigneeUserId: ritaId, TimeOfDay: ChoreTimeOfDay.Evening, Steps: ["Dentes", "Pijama"]), TestJson.Options));
        await Ok(mum.PostAsJsonAsync($"{house}/events", new SaveEventRequest(
            "Natação", StartsAt: At(day, 17), EndsAt: At(day, 18), ParticipantUserIds: [ritaId], PickUpUserId: granId), TestJson.Options));
        await Ok(mum.PostAsJsonAsync($"{house}/events", new SaveEventRequest(
            "Jantar surpresa", StartsAt: At(day, 19), EndsAt: At(day, 20), Visibility: EventVisibility.Private), TestJson.Options));
        await Ok(mum.PostAsJsonAsync($"{house}/events", new SaveEventRequest(
            "Futebol", StartsAt: At(day, 17), EndsAt: At(day, 18), ParticipantUserIds: [tomasId]), TestJson.Options));

        var id = Guid.NewGuid();
        var request = new SaveStayRequest(id, granId, null, At(day, 16), At(day, 23), [ritaId], "Há sopa no frigorífico");
        Assert.Equal(HttpStatusCode.Created, (await mum.PostAsJsonAsync($"{house}/care/stays", request)).StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await mum.PostAsJsonAsync($"{house}/care/stays", request)).StatusCode);
        var notice = Assert.Single((await gran.GetFromJsonAsync<JsonElement>("/api/notifications")).GetProperty("items").EnumerateArray(),
            n => n.GetProperty("kind").GetString() == "CareStay");
        Assert.Equal("Ficas com: Rita", notice.GetProperty("title").GetString());

        // Três dias antes, a avó sabe que fica, mas ainda não vê a folha, as notas nem a saúde.
        var sheet = $"{house}/care/stays/{id}/sheet";
        var early = Assert.Single((await CareAsync(gran, house)).Stays);
        Assert.Equal((false, null), (early.IsOpen, early.Notes));
        Assert.Null((await CareAsync(gran, house)).Info);
        Assert.Equal(HttpStatusCode.NotFound, (await gran.GetAsync(sheet)).StatusCode);
        Assert.DoesNotContain("Xarope", await gran.GetStringAsync($"{house}/health"));
        Assert.Equal(HttpStatusCode.OK, (await mum.GetAsync(sheet)).StatusCode);

        // Na véspera já vê, e só o que é da Rita.
        _factory.Clock.SetUtcNow(At(day.AddDays(-1), 16));
        var text = await gran.GetStringAsync(sheet);
        foreach (var expected in new[] { "Amendoim", "Xarope", "4711", "Deita-se", "Dentes", "sopa", "912 000 000" })
        {
            Assert.Contains(expected, text);
        }

        foreach (var hidden in new[] { "Gotas", "urso", "surpresa", "Futebol" })
        {
            Assert.DoesNotContain(hidden, text);
        }

        var dto = (await gran.GetFromJsonAsync<CareSheetDto>(sheet, TestJson.Options))!;
        var only = Assert.Single(dto.Days);
        Assert.Equal(day, only.Date);
        Assert.Equal(("Natação", granId), (Assert.Single(only.Events).Title, only.Events[0].PickUpUserId));
        // Só a toma que calha enquanto ela fica.
        Assert.Equal("20:00", Assert.Single(only.Doses).Time);
        Assert.Equal(1, (await gran.GetFromJsonAsync<JsonElement>($"{house}/today")).GetProperty("care").GetArrayLength());

        foreach (var other in new[] { guest, rita, stranger })
        {
            Assert.Equal(HttpStatusCode.NotFound, (await other.GetAsync(sheet)).StatusCode);
        }

        Assert.Empty((await CareAsync(guest, house)).Stays);
        Assert.Equal(HttpStatusCode.Forbidden, (await gran.PutAsJsonAsync($"{house}/care/info", new CareInfoDto())).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await gran.DeleteAsync($"{house}/care/stays/{id}")).StatusCode);

        // Marca a toma, mas não muda a ficha; a do irmão nem existe para ela.
        _factory.Clock.SetUtcNow(At(day, 20));
        await Ok(gran.PutAsync($"{house}/health/medications/{medicine}/doses/{day:yyyy-MM-dd}/20:00", null));
        Assert.Equal(HttpStatusCode.Forbidden, (await gran.PutAsJsonAsync($"{house}/health/{ritaId}/card", new HealthCardRequest(new HealthCard()))).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await gran.PutAsJsonAsync($"{house}/health/{tomasId}/card", new HealthCardRequest(new HealthCard()))).StatusCode);

        // Acabou: nada disto se vê, e no histórico nunca esteve.
        _factory.Clock.SetUtcNow(At(day, 23));
        Assert.Equal(HttpStatusCode.NotFound, (await gran.GetAsync(sheet)).StatusCode);
        Assert.DoesNotContain("Xarope", await gran.GetStringAsync($"{house}/health"));
        Assert.DoesNotContain("4711", await mum.GetStringAsync($"{house}/activity"));

        await using var scope = _factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<KubicoDbContext>();
        Assert.DoesNotContain("4711", (await db.CareInfos.SingleAsync(i => i.HouseholdId == household)).ProtectedData);
        _factory.Clock.Advance(TimeSpan.FromDays(31));
        Assert.Equal(1, (await scope.ServiceProvider.GetRequiredService<MaintenanceService>().RunAsync(default)).CareStays);
    }

    [Fact]
    public async Task A_sitters_invite_opens_the_house_only_until_the_end()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(_factory);
        var (dad, _) = await Fase1.MemberAsync(_factory, mum, household, "Pai", HouseholdRole.Adult);
        var (_, ritaId, _) = await Fase1.ChildProfileAsync(_factory, mum, household, "Rita");
        var (sitter, sitterAuth) = await _factory.CreateUserAsync("Joana");
        var house = $"/api/households/{household}";
        var day = _factory.Today.AddDays(1);
        var id = Guid.NewGuid();
        await Ok(dad.PostAsJsonAsync($"{house}/care/stays", new SaveStayRequest(id, null, "Ama", At(day, 18), At(day, 23), [ritaId])));

        // Convidar é de quem administra; pedir outra vez troca o convite.
        Assert.Equal(HttpStatusCode.Forbidden, (await dad.PostAsync($"{house}/care/stays/{id}/invite", null)).StatusCode);
        var first = await InviteAsync();
        var invite = await InviteAsync();
        Assert.Equal((HouseholdRole.Guest, At(day, 23)), (invite.Role, invite.AccessUntil));
        Assert.Equal(HttpStatusCode.NotFound, (await sitter.PostAsync($"/api/invites/{first.Code}/accept", null)).StatusCode);

        // Mudar a hora antes de ela entrar muda o convite.
        await Ok(dad.PutAsJsonAsync($"{house}/care/stays/{id}", new SaveStayRequest(null, null, "Ama", At(day, 18), At(day, 22), [ritaId])));
        await Ok(sitter.PostAsync($"/api/invites/{invite.Code}/accept", null));
        var stay = Assert.Single((await CareAsync(sitter, house)).Stays);
        Assert.Equal((sitterAuth.User.Id, "Joana"), (stay.CaregiverUserId, stay.CaregiverName));
        Assert.Equal(At(day, 22), await UntilAsync());
        Assert.Equal(HttpStatusCode.Conflict, (await mum.PostAsync($"{house}/care/stays/{id}/invite", null)).StatusCode);

        // O pai encurta, mas prolongar o acesso é de quem administra.
        Assert.Equal(HttpStatusCode.Conflict, (await SaveAsync(dad, 23)).StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await SaveAsync(dad, 21)).StatusCode);
        Assert.Equal(At(day, 21), await UntilAsync());
        Assert.Equal(HttpStatusCode.OK, (await SaveAsync(mum, 23)).StatusCode);
        Assert.Equal(At(day, 23), await UntilAsync());

        // Um segundo depois do fim já não vê nada, mesmo antes de ser tirada.
        _factory.Clock.SetUtcNow(At(day, 23));
        Assert.Equal(HttpStatusCode.NotFound, (await sitter.GetAsync(house)).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await sitter.GetAsync($"{house}/care")).StatusCode);
        await RemindAsync();
        Assert.DoesNotContain((await Fase1.HouseholdDetailsAsync(mum, household)).Members, m => m.UserId == sitterAuth.User.Id);
        Assert.Contains("o acesso acabou", await mum.GetStringAsync($"{house}/activity"));

        async Task<InviteDto> InviteAsync()
        {
            var response = await mum.PostAsync($"{house}/care/stays/{id}/invite", null);
            Assert.Equal(HttpStatusCode.OK, response.StatusCode);
            return (await response.Content.ReadFromJsonAsync<InviteDto>(TestJson.Options))!;
        }

        Task<HttpResponseMessage> SaveAsync(HttpClient who, int end) => who.PutAsJsonAsync($"{house}/care/stays/{id}",
            new SaveStayRequest(null, sitterAuth.User.Id, null, At(day, 18), At(day, end), [ritaId]));

        async Task<DateTimeOffset?> UntilAsync() =>
            (await Fase1.HouseholdDetailsAsync(mum, household)).Members.Single(m => m.UserId == sitterAuth.User.Id).AccessUntil;
    }

    [Fact]
    public async Task Only_guests_have_an_end_and_an_administrator_sets_it()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(_factory);
        var (dad, dadId) = await Fase1.MemberAsync(_factory, mum, household, "Pai", HouseholdRole.Adult);
        var house = $"/api/households/{household}";
        var end = _factory.Clock.GetUtcNow().AddDays(14);

        Assert.Equal(HttpStatusCode.BadRequest, (await InviteAsync(HouseholdRole.Adult, end)).StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, (await InviteAsync(HouseholdRole.Guest, end.AddDays(-20))).StatusCode);
        var invite = (await (await InviteAsync(HouseholdRole.Guest, end)).Content.ReadFromJsonAsync<InviteDto>(TestJson.Options))!;
        var (gran, granAuth) = await _factory.CreateUserAsync("Avó");
        var preview = await gran.GetFromJsonAsync<InvitePreviewDto>($"/api/invites/{invite.Code}", TestJson.Options);
        Assert.Equal(end, preview!.AccessUntil);
        await Ok(gran.PostAsync($"/api/invites/{invite.Code}/accept", null));
        var granId = granAuth.User.Id;

        Assert.Equal(HttpStatusCode.Forbidden, (await SetAsync(dad, granId, end.AddDays(1))).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await SetAsync(gran, granId, null)).StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, (await SetAsync(mum, dadId, end)).StatusCode);
        Assert.Equal(HttpStatusCode.OK, (await SetAsync(mum, granId, end.AddDays(1))).StatusCode);
        Assert.Equal(end.AddDays(1), await UntilAsync());

        // Passa a adulta: deixa de ter fim.
        await Ok(mum.PutAsJsonAsync($"{house}/members/{granId}/role", new UpdateMemberRoleRequest(HouseholdRole.Adult), TestJson.Options));
        Assert.Null(await UntilAsync());
        _factory.Clock.Advance(TimeSpan.FromDays(20));
        await RemindAsync();
        Assert.Equal(HttpStatusCode.OK, (await gran.GetAsync(house)).StatusCode);

        Task<HttpResponseMessage> InviteAsync(HouseholdRole role, DateTimeOffset until) =>
            mum.PostAsJsonAsync($"{house}/invites", new CreateInviteRequest(role, 7, null, until), TestJson.Options);
        Task<HttpResponseMessage> SetAsync(HttpClient who, Guid person, DateTimeOffset? until) =>
            who.PutAsJsonAsync($"{house}/members/{person}/access-until", new MemberAccessRequest(until));
        async Task<DateTimeOffset?> UntilAsync() =>
            (await Fase1.HouseholdDetailsAsync(mum, household)).Members.Single(m => m.UserId == granId).AccessUntil;
    }

    [Fact]
    public async Task A_medicine_during_the_stay_is_reminded_to_the_caregiver_first()
    {
        var (mum, mumAuth, household) = await Fase1.HouseholdAsync(_factory);
        var (_, granId) = await Fase1.MemberAsync(_factory, mum, household, "Avó", HouseholdRole.Guest);
        var (_, ritaId, _) = await Fase1.ChildProfileAsync(_factory, mum, household, "Rita");
        var house = $"/api/households/{household}";
        var day = _factory.Today.AddDays(1);
        await Ok(mum.PostAsJsonAsync($"{house}/health/{ritaId}/medications", new MedicationRequest(null, "Xarope", null, ["20:00"])));
        await Ok(mum.PostAsJsonAsync($"{house}/care/stays", new SaveStayRequest(null, granId, null, At(day, 18), At(day, 23), [ritaId])));

        _factory.Clock.SetUtcNow(At(day, 20).AddMinutes(1));
        Assert.Equal(new HashSet<Guid> { ritaId, granId }, await RemindAsync());
        _factory.Clock.SetUtcNow(At(day, 20).AddMinutes(31));
        Assert.Equal(new HashSet<Guid> { mumAuth.User.Id }, await RemindAsync());

        // No dia seguinte a avó já não fica: volta a ser com os pais.
        _factory.Clock.SetUtcNow(At(day.AddDays(1), 20).AddMinutes(1));
        Assert.Equal(new HashSet<Guid> { ritaId, mumAuth.User.Id }, await RemindAsync());
    }

    [Fact]
    public async Task Nonsense_is_refused_and_someone_who_leaves_is_forgotten()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(_factory);
        var (gran, granId) = await Fase1.MemberAsync(_factory, mum, household, "Avó", HouseholdRole.Guest);
        var (rita, ritaId, _) = await Fase1.ChildProfileAsync(_factory, mum, household, "Rita");
        var (_, tomasId, _) = await Fase1.ChildProfileAsync(_factory, mum, household, "Tomás");
        var (other, _, otherHouse) = await Fase1.HouseholdAsync(_factory);
        var stays = $"/api/households/{household}/care/stays";
        var day = _factory.Today.AddDays(1);
        SaveStayRequest Stay(Guid? who, string? name, int from, int to, params Guid[] children) => new(null, who, name, At(day, from), At(day, to), children);

        foreach (var bad in new[]
                 {
                     Stay(null, null, 9, 10, ritaId), Stay(null, " ", 9, 10, ritaId), Stay(null, "Ama", 10, 9, ritaId), Stay(null, "Ama", 9, 10),
                     Stay(null, "Ama", 9, 10, granId), Stay(ritaId, null, 9, 10, tomasId), Stay(Guid.NewGuid(), null, 9, 10, ritaId),
                     Stay(null, "Ama", 9, 10, ritaId) with { EndsAt = At(day.AddDays(60), 9) },
                 })
        {
            Assert.Equal(HttpStatusCode.BadRequest, (await mum.PostAsJsonAsync(stays, bad)).StatusCode);
        }

        Assert.Equal(HttpStatusCode.Forbidden, (await rita.PostAsJsonAsync(stays, Stay(granId, null, 9, 10, ritaId))).StatusCode);
        Assert.Equal(HttpStatusCode.Forbidden, (await gran.PostAsJsonAsync(stays, Stay(granId, null, 9, 10, ritaId))).StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest,
            (await other.PostAsJsonAsync($"/api/households/{otherHouse}/care/stays", Stay(null, "Ama", 9, 10, ritaId))).StatusCode);

        var house = $"/api/households/{household}";
        // Um pedido mal feito dá 400, nunca 500.
        Assert.Equal(HttpStatusCode.BadRequest, (await mum.PutAsJsonAsync($"{house}/care/info", new { contacts = new object?[] { null } })).StatusCode);
        await Ok(mum.PutAsJsonAsync($"{house}/care/info", new { children = new object?[] { null } }));
        Assert.Equal(HttpStatusCode.BadRequest, (await mum.PutAsJsonAsync($"{house}/health/{ritaId}/card", new { })).StatusCode);
        await Ok(mum.PutAsJsonAsync($"{house}/care/info", new CareInfoDto(Children: [new(ritaId, "Sono"), new(tomasId, "Urso")])));
        await Ok(mum.PostAsJsonAsync(stays, Stay(granId, null, 9, 10, ritaId)));
        await Ok(mum.PostAsJsonAsync(stays, Stay(granId, null, 11, 12, ritaId, tomasId)));
        (await mum.DeleteAsync($"{house}/members/{ritaId}")).EnsureSuccessStatusCode();
        (await mum.DeleteAsync($"{house}/members/{granId}")).EnsureSuccessStatusCode();
        var care = await CareAsync(mum, house);
        var left = Assert.Single(care.Stays);
        Assert.Equal([tomasId], left.ChildIds);
        Assert.Equal((null, "Avó"), (left.CaregiverUserId, left.CaregiverName));
        Assert.Equal("Urso", Assert.Single(care.Info!.Children!).Text);
    }

    private static DateTimeOffset At(DateOnly day, int hour)
    {
        var local = day.ToDateTime(new TimeOnly(hour, 0));
        return new DateTimeOffset(local, TimeZoneInfo.FindSystemTimeZoneById("Europe/Lisbon").GetUtcOffset(local)).ToUniversalTime();
    }

    private static async Task<CareDto> CareAsync(HttpClient client, string house) =>
        (await client.GetFromJsonAsync<CareDto>($"{house}/care", TestJson.Options))!;

    private static async Task Ok(Task<HttpResponseMessage> request)
    {
        using var response = await request;
        Assert.True(response.IsSuccessStatusCode, $"{response.StatusCode}: {await response.Content.ReadAsStringAsync()}");
    }

    /// <summary>Uma volta dos lembretes; devolve quem foi avisado de um medicamento.</summary>
    private async Task<HashSet<Guid>> RemindAsync()
    {
        await using var scope = _factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<KubicoDbContext>();
        var before = await db.Notifications.Select(n => n.Id).ToListAsync();
        var reminders = scope.ServiceProvider.GetRequiredService<ReminderService>();
        await reminders.RunAsync(default);
        Assert.Equal(0, reminders.Failures);
        return [.. (await db.Notifications.AsNoTracking().ToListAsync())
            .Where(n => !before.Contains(n.Id) && n.Kind == NotificationKind.MedicationReminder).Select(n => n.UserId)];
    }
}
