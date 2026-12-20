using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using Kubico.Api.Home;
using Kubico.Api.Notifications;
using Kubico.Domain.Home;
using Kubico.Domain.Households;
using Kubico.Domain.Notifications;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;

namespace Kubico.Api.Tests;

/// <summary>A área Casa (F4-07, F4-08, F4-12, F4-13): equipamentos, cofre, ficheiros, recados, contactos e Portugal.</summary>
public class HomeTests(KubicoApiFactory factory) : IClassFixture<KubicoApiFactory>
{
    [Theory]
    [InlineData("2026-05-05", "2026-05-01", "2026-05-10")] // até 2026, o mês da matrícula
    [InlineData("2026-11-03", "2027-10-01", "2028-05-10")] // 2027: outubro (Decreto-Lei 161/2026, artigo 6.º)
    [InlineData("2027-10-31", "2027-10-01", "2028-05-10")]
    [InlineData("2027-11-01", "2028-04-01", "2028-05-10")] // desde 2028: abril (artigo 17.º do Código do IUC)
    [InlineData("2030-01-01", "2030-04-01", "2030-05-10")]
    [InlineData("2030-05-01", "2031-04-01", "2030-05-10")]
    public void Road_tax_follows_the_2027_calendar_and_inspections_follow_the_4_2_2_1_rule(
        string today, string iuc, string inspection)
    {
        var registered = new DateOnly(2020, 5, 10);
        var day = DateOnly.Parse(today);

        Assert.Equal(DateOnly.Parse(iuc), PortugalCalendar.NextIuc(registered, day));
        Assert.Equal(DateOnly.Parse(inspection), PortugalCalendar.NextInspection(registered, day));
    }

    [Fact]
    public void A_car_registered_this_year_only_pays_the_yearly_road_tax_from_the_next()
    {
        Assert.Equal(new DateOnly(2028, 4, 1), PortugalCalendar.NextIuc(new DateOnly(2027, 2, 3), new DateOnly(2027, 3, 1)));
        Assert.Empty(PortugalCalendar.IucDates(2026));
        Assert.Equal([7, 10], PortugalCalendar.IucDates(2027).Select(d => d.Date.Month));
        Assert.Equal([4, 7, 10], PortugalCalendar.IucDates(2028).Select(d => d.Date.Month));
    }

    [Fact]
    public async Task The_documents_of_whoever_leaves_are_deleted_with_their_files_and_the_others_stay()
    {
        var (mum, auth, household) = await Fase1.HouseholdAsync(factory);
        var url = $"/api/households/{household}/home";
        var (leaver, leaverId) = await Fase1.MemberAsync(factory, mum, household, "Ana", HouseholdRole.Adult);
        var (_, removedId) = await Fase1.MemberAsync(factory, mum, household, "Rui", HouseholdRole.Adult);
        var (deleted, deletedId) = await Fase1.MemberAsync(factory, mum, household, "Zé", HouseholdRole.Adult);
        var (_, childId, _) = await Fase1.ChildProfileAsync(factory, mum, household, "Rita");
        var gone = new List<Guid>();
        foreach (var owner in new[] { leaverId, removedId, deletedId, childId })
        {
            gone.Add(await DocumentWithFileAsync(mum, url, "Cartão de cidadão", owner));
        }

        var mine = await DocumentWithFileAsync(mum, url, "O meu passaporte", auth.User.Id);
        var shared = await DocumentWithFileAsync(mum, url, "Seguro da casa", null);

        (await leaver.PostAsync($"/api/households/{household}/leave", null)).EnsureSuccessStatusCode();
        (await mum.DeleteAsync($"/api/households/{household}/members/{removedId}")).EnsureSuccessStatusCode();
        (await mum.DeleteAsync($"/api/households/{household}/members/{childId}")).EnsureSuccessStatusCode();
        using var deleteAccount = new HttpRequestMessage(HttpMethod.Delete, "/api/account")
        {
            Content = JsonContent.Create(new Kubico.Api.Auth.DeleteAccountRequest("palavra-passe-segura")),
        };
        (await deleted.SendAsync(deleteAccount)).EnsureSuccessStatusCode();

        await using var scope = factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<KubicoDbContext>();
        var left = await db.HomeDocuments.Where(d => d.HouseholdId == household).Select(d => d.Id).ToListAsync();
        Assert.Equal(new[] { mine, shared }.Order(), left.Order());
        Assert.False(await db.HomeFiles.AnyAsync(f => gone.Contains(f.OwnerId)));
        Assert.Equal(2, await db.HomeFiles.CountAsync(f => f.OwnerId == mine || f.OwnerId == shared));
    }

    [Fact]
    public async Task The_daily_cleanup_deletes_the_documents_left_behind_before_this_rule()
    {
        var (mum, auth, household) = await Fase1.HouseholdAsync(factory);
        var url = $"/api/households/{household}/home";
        var mine = await DocumentWithFileAsync(mum, url, "O meu passaporte", auth.User.Id);
        var orphan = await DocumentWithFileAsync(mum, url, "De quem já saiu", auth.User.Id);
        await using var scope = factory.Services.CreateAsyncScope();
        var db = scope.ServiceProvider.GetRequiredService<KubicoDbContext>();
        await db.HomeDocuments.Where(d => d.Id == orphan)
            .ExecuteUpdateAsync(s => s.SetProperty(d => d.OwnerUserId, Guid.NewGuid()));

        var report = await scope.ServiceProvider.GetRequiredService<Kubico.Api.Common.MaintenanceService>().RunAsync(default);

        Assert.Equal(1, report.HomeDocuments);
        Assert.Equal([mine], await db.HomeDocuments.Where(d => d.HouseholdId == household).Select(d => d.Id).ToListAsync());
        Assert.False(await db.HomeFiles.AnyAsync(f => f.OwnerId == orphan));
        Assert.True(await db.HomeFiles.AnyAsync(f => f.OwnerId == mine));
    }

    private static async Task<string?> NumberAsync(HttpClient client, string url, Guid document) =>
        (await client.GetFromJsonAsync<DocumentNumberDto>($"{url}/documents/{document}/number", TestJson.Options))!.Number;

    [Fact]
    public async Task Two_maintenance_tasks_with_the_same_name_are_refused_and_old_ones_can_still_be_fixed()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var url = $"/api/households/{household}/home";
        var boiler = await NotificationTests.Post<ApplianceDto>(mum, $"{url}/appliances",
            new SaveApplianceRequest("Caldeira", Maintenance: [new("Revisão", 365)]));
        await using (var scope = factory.Services.CreateAsyncScope())
        {
            // Como ficaram os que se gravaram antes de os nomes repetidos serem recusados.
            var db = scope.ServiceProvider.GetRequiredService<KubicoDbContext>();
            var stored = await db.Appliances.SingleAsync(a => a.Id == boiler.Id);
            stored.Maintenance = [.. stored.Maintenance, new MaintenanceTask { Title = "revisão", IntervalDays = 30, NextDue = factory.Today }];
            await db.SaveChangesAsync();
        }

        var repeated = await mum.PutAsJsonAsync($"{url}/appliances/{boiler.Id}",
            new SaveApplianceRequest("Caldeira", Maintenance: [new("Revisão", 365), new(" revisão ", 30)]), TestJson.Options);
        var corrected = await mum.PutAsJsonAsync($"{url}/appliances/{boiler.Id}",
            new SaveApplianceRequest("Caldeira", Maintenance: [new("Revisão", 365), new("Purgar", 30)]), TestJson.Options);

        Assert.Equal(HttpStatusCode.BadRequest, repeated.StatusCode);
        Assert.Equal(HttpStatusCode.OK, corrected.StatusCode);
    }

    private static async Task<Guid> DocumentWithFileAsync(HttpClient client, string url, string name, Guid? owner)
    {
        var document = await NotificationTests.Post<DocumentDto>(client, $"{url}/documents",
            new SaveDocumentRequest(DocumentKind.CitizenCard, name, owner, "12345678"));
        using var pdf = new MultipartFormDataContent { { new ByteArrayContent("%PDF-1.4 cópia"u8.ToArray()), "file", "copia.pdf" } };
        (await client.PostAsync($"{url}/files?ownerId={document.Id}", pdf)).EnsureSuccessStatusCode();
        return document.Id;
    }

    [Fact]
    public async Task Document_numbers_are_secret_to_their_owner_and_managers_and_strangers_get_404()
    {
        var (mum, auth, household) = await Fase1.HouseholdAsync(factory);
        var (dad, dadId) = await Fase1.MemberAsync(factory, mum, household, "Pai", HouseholdRole.Adult);
        var (guest, guestId) = await Fase1.MemberAsync(factory, mum, household, "Rui", HouseholdRole.Guest);
        var (stranger, _, _) = await Fase1.HouseholdAsync(factory);
        var url = $"/api/households/{household}/home";

        await NotificationTests.Post<DocumentDto>(guest, $"{url}/documents",
            new SaveDocumentRequest(DocumentKind.CitizenCard, "Cartão do Rui", guestId, "12345678", factory.Today.AddYears(3)));
        await NotificationTests.Post<DocumentDto>(mum, $"{url}/documents",
            new SaveDocumentRequest(DocumentKind.Passport, "Passaporte da Mãe", auth.User.Id, "P999"));
        var guestForOther = await guest.PostAsJsonAsync($"{url}/documents",
            new SaveDocumentRequest(DocumentKind.Passport, "Do Pai", dadId, "X"), TestJson.Options);

        var asGuest = await guest.GetFromJsonAsync<HomeDto>(url, TestJson.Options);
        var asDad = await dad.GetFromJsonAsync<HomeDto>(url, TestJson.Options);
        var strangerSees = await stranger.GetAsync(url);

        Assert.Equal(HttpStatusCode.Forbidden, guestForOther.StatusCode);
        var his = Assert.Single(asGuest!.Documents);
        Assert.True(his.HasNumber);
        Assert.Equal("12345678", await NumberAsync(guest, url, his.Id));
        Assert.Equal(2, asDad!.Documents.Count);
        var passport = Assert.Single(asDad.Documents, d => d.Name == "Passaporte da Mãe");
        Assert.Equal("P999", await NumberAsync(dad, url, passport.Id));
        Assert.Equal(HttpStatusCode.NotFound, (await guest.GetAsync($"{url}/documents/{passport.Id}/number")).StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, (await stranger.GetAsync($"{url}/documents/{passport.Id}/number")).StatusCode);

        // O número nunca vem na leitura da Casa (a app guarda-a no aparelho).
        Assert.DoesNotContain("P999", await dad.GetStringAsync(url));

        // Guardar sem número deixa o que lá está; vazio apaga-o.
        (await mum.PutAsJsonAsync($"{url}/documents/{passport.Id}",
            new SaveDocumentRequest(DocumentKind.Passport, "Passaporte", auth.User.Id), TestJson.Options)).EnsureSuccessStatusCode();
        Assert.Equal("P999", await NumberAsync(mum, url, passport.Id));
        (await mum.PutAsJsonAsync($"{url}/documents/{passport.Id}",
            new SaveDocumentRequest(DocumentKind.Passport, "Passaporte", auth.User.Id, ""), TestJson.Options)).EnsureSuccessStatusCode();
        Assert.Null(await NumberAsync(mum, url, passport.Id));
        Assert.Equal(HttpStatusCode.NotFound, strangerSees.StatusCode);
    }

    [Fact]
    public async Task Appliance_files_are_pdfs_or_images_and_a_car_shows_its_road_tax_and_inspection()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var (child, _, _) = await Fase1.ChildProfileAsync(factory, mum, household, "Rita");
        var url = $"/api/households/{household}/home";
        var car = await NotificationTests.Post<ApplianceDto>(mum, $"{url}/appliances", new SaveApplianceRequest(
            "Carro", ApplianceKind.Car, Plate: "aa-00-bb", FirstRegistration: new DateOnly(2020, 5, 10),
            Maintenance: [new SaveMaintenanceRequest("Revisão", 365)]));

        using var pdf = new MultipartFormDataContent { { new ByteArrayContent("%PDF-1.4 fatura"u8.ToArray()), "file", "fatura.pdf" } };
        var uploaded = await mum.PostAsync($"{url}/files?ownerId={car.Id}", pdf);
        using var text = new MultipartFormDataContent { { new ByteArrayContent("isto não"u8.ToArray()), "file", "x.txt" } };
        var notAFile = await mum.PostAsync($"{url}/files?ownerId={car.Id}", text);
        using var childPdf = new MultipartFormDataContent { { new ByteArrayContent("%PDF-1.4"u8.ToArray()), "file", "a.pdf" } };
        var childUpload = await child.PostAsync($"{url}/files?ownerId={car.Id}", childPdf);
        var home = await child.GetFromJsonAsync<HomeDto>(url, TestJson.Options);
        var file = Assert.Single(Assert.Single(home!.Appliances).Files);
        var download = await child.GetAsync($"{url}/files/{file.Id}");

        Assert.Equal("AA-00-BB", car.Plate);
        Assert.NotNull(car.NextIuc);
        Assert.NotNull(car.NextInspection);
        Assert.Equal(HttpStatusCode.Created, uploaded.StatusCode);
        Assert.Equal(HttpStatusCode.BadRequest, notAFile.StatusCode);
        Assert.Equal(HttpStatusCode.NotFound, childUpload.StatusCode);
        Assert.Equal("application/pdf", download.Content.Headers.ContentType!.MediaType);
    }

    [Fact]
    public async Task Everyone_leaves_notes_but_only_removes_their_own()
    {
        var (mum, _, household) = await Fase1.HouseholdAsync(factory);
        var (child, _, _) = await Fase1.ChildProfileAsync(factory, mum, household, "Rita");
        var url = $"/api/households/{household}/home";

        var mumsNote = await NotificationTests.Post<NoteDto>(mum, $"{url}/notes", new SaveNoteRequest("Hoje há jantar fora"));
        var childNote = await NotificationTests.Post<NoteDto>(child, $"{url}/notes", new SaveNoteRequest("Preciso de cartolina"));
        var childDeletesMums = await child.DeleteAsync($"{url}/notes/{mumsNote.Id}");
        var childDeletesOwn = await child.DeleteAsync($"{url}/notes/{childNote.Id}");
        var expired = await NotificationTests.Post<NoteDto>(mum, $"{url}/notes", new SaveNoteRequest("Ontem", factory.Today.AddDays(-1)));
        var home = await mum.GetFromJsonAsync<HomeDto>(url, TestJson.Options);

        Assert.Equal(HttpStatusCode.Forbidden, childDeletesMums.StatusCode);
        Assert.Equal(HttpStatusCode.NoContent, childDeletesOwn.StatusCode);
        Assert.Equal("Hoje há jantar fora", Assert.Single(home!.Notes).Text);
        _ = expired;
    }
}

/// <summary>Os avisos da Casa às 9h (avança o relógio: servidor próprio).</summary>
public sealed class HomeReminderTests : IDisposable
{
    private readonly KubicoApiFactory _factory = new();

    [Fact]
    public async Task On_the_first_of_february_the_household_hears_about_irs_warranty_documents_and_birthdays()
    {
        var (mum, auth, household) = await Fase1.HouseholdAsync(_factory);
        var (child, _, _) = await Fase1.ChildProfileAsync(_factory, mum, household, "Rita");
        var url = $"/api/households/{household}/home";
        var day = new DateOnly(_factory.Today.Year + 1, 2, 1);
        await NotificationTests.Post<ApplianceDto>(mum, $"{url}/appliances", new SaveApplianceRequest(
            "Carro", ApplianceKind.Car, FirstRegistration: new DateOnly(2019, 2, 20)));
        await NotificationTests.Post<ApplianceDto>(mum, $"{url}/appliances", new SaveApplianceRequest(
            "Máquina da loiça", WarrantyUntil: day.AddDays(30)));
        await NotificationTests.Post<DocumentDto>(mum, $"{url}/documents", new SaveDocumentRequest(
            DocumentKind.Passport, "Passaporte da Mãe", auth.User.Id, ExpiresOn: day.AddDays(60)));
        await NotificationTests.Post<ContactDto>(mum, $"{url}/contacts", new SaveContactRequest("Avó", Birthday: new DateOnly(1950, 2, 2)));

        _factory.Clock.SetUtcNow(new DateTimeOffset(day.ToDateTime(new TimeOnly(9, 2)), TimeSpan.Zero));
        await using (var scope = _factory.Services.CreateAsyncScope())
        {
            await scope.ServiceProvider.GetRequiredService<ReminderService>().RunAsync(default);
        }

        await using var check = _factory.Services.CreateAsyncScope();
        var db = check.ServiceProvider.GetRequiredService<KubicoDbContext>();
        var titles = await db.Notifications.AsNoTracking()
            .Where(n => n.Kind == NotificationKind.HomeReminder)
            .Select(n => new { n.UserId, n.Title })
            .ToListAsync();
        var mine = titles.Where(t => t.UserId == auth.User.Id).Select(t => t.Title).ToList();

        Assert.Contains("IRS: valida as faturas no e-Fatura até 25 de fevereiro", mine);
        // O IUC já não é no mês da matrícula (Decreto-Lei 161/2026).
        Assert.DoesNotContain(mine, t => t.StartsWith("IUC"));
        Assert.Contains("A garantia de «Máquina da loiça» acaba daqui a 30 dias", mine);
        Assert.Contains("«Passaporte da Mãe» caduca daqui a 60 dias", mine);
        Assert.Contains("Amanhã faz anos: Avó", mine);
        // A Rita vê a área, por isso sabe do aniversário; os avisos do carro e do IRS são para quem gere.
        Assert.Contains(titles, t => t.UserId != auth.User.Id && t.Title == "Amanhã faz anos: Avó");
        Assert.DoesNotContain(titles, t => t.UserId != auth.User.Id && t.Title.StartsWith("IRS"));
        _ = child;
    }

    [Fact]
    public async Task On_the_first_of_april_the_road_tax_and_the_irs_are_two_warnings_and_two_cars_are_only_one()
    {
        var (mum, auth, household) = await Fase1.HouseholdAsync(_factory);
        var year = Math.Max(_factory.Today.Year + 1, 2028);
        foreach (var car in new[] { "Carro", "Carrinha" })
        {
            await NotificationTests.Post<ApplianceDto>(mum, $"/api/households/{household}/home/appliances", new SaveApplianceRequest(
                car, ApplianceKind.Car, FirstRegistration: new DateOnly(2019, 2, 20)));
        }

        var zone = TimeZoneInfo.FindSystemTimeZoneById("Europe/Lisbon");
        var local = new DateTime(year, 4, 1, 9, 2, 0);
        _factory.Clock.SetUtcNow(new DateTimeOffset(local, zone.GetUtcOffset(local)).ToUniversalTime());
        for (var run = 0; run < 2; run++)
        {
            await using var scope = _factory.Services.CreateAsyncScope();
            await scope.ServiceProvider.GetRequiredService<ReminderService>().RunAsync(default);
        }

        await using var check = _factory.Services.CreateAsyncScope();
        var titles = await check.ServiceProvider.GetRequiredService<KubicoDbContext>().Notifications.AsNoTracking()
            .Where(n => n.Kind == NotificationKind.HomeReminder && n.UserId == auth.User.Id)
            .Select(n => n.Title)
            .ToListAsync();
        Assert.Equal(
            [
                "IRS: a entrega da declaração começa hoje (até 30 de junho)",
                "IUC para pagar até ao fim deste mês (acima de 100 €, pode ser em prestações)",
            ],
            titles.Order(StringComparer.Ordinal));
    }

    public void Dispose() => _factory.Dispose();
}
