using System.Net;
using System.Net.Http.Json;
using Kubico.Api.Calendar;
using Kubico.Api.Chores;
using Kubico.Api.Common;
using Kubico.Api.Expenses;
using Kubico.Api.Home;
using Kubico.Api.Households;
using Kubico.Api.Payments;
using Kubico.Api.School;
using Kubico.Domain.Calendar;
using Kubico.Domain.Chores;
using Kubico.Domain.Home;
using Kubico.Domain.Households;
using Kubico.Domain.School;

namespace Kubico.Api.Tests;

/// <summary>Procurar em tudo (fase 7): encontra como as pessoas escrevem, e nunca o que a área não lhes mostrava.</summary>
public class SearchTests(KubicoApiFactory factory) : IClassFixture<KubicoApiFactory>
{
    private DateOnly Today => DateOnly.FromDateTime(factory.Clock.GetUtcNow().UtcDateTime);

    private static async Task<SearchDto> SearchAsync(HttpClient client, Guid household, string query)
    {
        var response = await client.PostAsJsonAsync($"/api/households/{household}/search", new SearchRequest(query));
        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        return (await response.Content.ReadFromJsonAsync<SearchDto>(TestJson.Options))!;
    }

    private static async Task PostAsync(HttpClient client, Guid household, string path, object body) =>
        (await client.PostAsJsonAsync($"/api/households/{household}/{path}", body, TestJson.Options)).EnsureSuccessStatusCode();

    private SaveEventRequest AllDay(string title, int inDays = 1) =>
        new(title, IsAllDay: true, StartDate: Today.AddDays(inDays), EndDate: Today.AddDays(inDays));

    [Fact]
    public async Task Finds_things_from_every_area_without_accents_or_capitals()
    {
        var (admin, auth, home) = await Fase1.HouseholdAsync(factory);
        await PostAsync(admin, home, "events", AllDay("Pão da avó"));
        await Fase1.ChoreAsync(admin, home, new SaveChoreRequest("Cozer pão"));
        await PostAsync(admin, home, "expenses", new SaveExpenseRequest("PÃO e bolos", 350, auth.User.Id, Today, SplitWith: [auth.User.Id]));
        await PostAsync(admin, home, "payments/", new SavePaymentRequest("Pão ao domicílio", Today.AddDays(3), 1200));
        await PostAsync(admin, home, "home/appliances", new SaveApplianceRequest("Máquina do pão", Brand: "Moulinex"));
        await PostAsync(admin, home, "home/documents", new SaveDocumentRequest(DocumentKind.Other, "Garantia da máquina do pão"));
        await PostAsync(admin, home, "home/contacts", new SaveContactRequest("Padaria Pão Quente", Phone: "210000000"));
        await PostAsync(admin, home, "home/notes", new SaveNoteRequest("Falta pão"));
        await PostAsync(admin, home, $"school/{auth.User.Id}/work", new SchoolWorkRequest(Guid.NewGuid(), SchoolWorkKind.Homework, "Texto sobre o pão", Today.AddDays(2)));

        var result = await SearchAsync(admin, home, "pao");

        Assert.Equal(
            [SearchKind.Event, SearchKind.Chore, SearchKind.Expense, SearchKind.Payment, SearchKind.Appliance, SearchKind.Document,
                SearchKind.Contact, SearchKind.Note, SearchKind.School],
            result.Hits.Select(h => h.Kind).Distinct().Order());
        Assert.False(result.HasMore);
        Assert.Contains("210000000", result.Hits.Single(h => h.Kind == SearchKind.Contact).Detail);
        // Todas as palavras têm de lá estar, no título ou no resto.
        Assert.Equal("Máquina do pão", Assert.Single((await SearchAsync(admin, home, "moulinex pão")).Hits).Title);
        Assert.Empty((await SearchAsync(admin, home, "pão chocolate")).Hits);
        Assert.Empty((await SearchAsync(admin, home, "p")).Hits);
    }

    [Fact]
    public async Task A_repeating_event_is_one_answer_with_its_next_date()
    {
        var (admin, _, home) = await Fase1.HouseholdAsync(factory);
        await PostAsync(admin, home, "events", AllDay("Natação", -10) with { Recurrence = "FREQ=DAILY;INTERVAL=7" });
        await PostAsync(admin, home, "events", AllDay("Natação: festa", -20));

        var hits = (await SearchAsync(admin, home, "natacao")).Hits;

        Assert.Equal(2, hits.Count);
        Assert.Equal((Today.AddDays(4), false), (hits[0].Date!.Value, hits[0].IsDone));
        Assert.Equal((Today.AddDays(-20), true), (hits[1].Date!.Value, hits[1].IsDone));
    }

    [Fact]
    public async Task Hidden_events_personal_payments_and_documents_are_found_only_by_their_owner()
    {
        var (admin, _, home) = await Fase1.HouseholdAsync(factory);
        var (rui, ruiId) = await Fase1.MemberAsync(factory, admin, home, "Rui", HouseholdRole.Adult);
        var (guest, _) = await Fase1.MemberAsync(factory, admin, home, "Visita", HouseholdRole.Guest);
        await PostAsync(rui, home, "events", AllDay("Segredo do médico") with { Visibility = EventVisibility.Private, ParticipantUserIds = [ruiId] });
        await PostAsync(rui, home, "events", AllDay("Segredo do ginásio") with { Visibility = EventVisibility.Busy, ParticipantUserIds = [ruiId] });
        await PostAsync(rui, home, "payments/", new SavePaymentRequest("Segredo mensal", Today.AddDays(3), 1200, IsPersonal: true));
        await PostAsync(rui, home, "home/documents", new SaveDocumentRequest(DocumentKind.Other, "Segredo em papel", ruiId, "12345678"));

        Assert.Equal(4, (await SearchAsync(rui, home, "segredo")).Hits.Count);
        // Quem gere a Casa vê os documentos de todos (como na área); o resto nem o administrador encontra.
        Assert.Equal([SearchKind.Document], (await SearchAsync(admin, home, "segredo")).Hits.Select(h => h.Kind));
        Assert.Empty((await SearchAsync(guest, home, "segredo")).Hits);
        // Os números dos documentos nunca se procuram.
        Assert.Empty((await SearchAsync(rui, home, "12345678")).Hits);
    }

    [Fact]
    public async Task Children_find_only_what_their_areas_show()
    {
        var (admin, auth, home) = await Fase1.HouseholdAsync(factory);
        var (rita, ritaId, _) = await Fase1.ChildProfileAsync(factory, admin, home, "Rita");
        var (_, tiagoId, _) = await Fase1.ChildProfileAsync(factory, admin, home, "Tiago", "7351");
        await PostAsync(admin, home, "expenses", new SaveExpenseRequest("Prenda surpresa", 2500, auth.User.Id, Today, SplitWith: [auth.User.Id]));
        await PostAsync(admin, home, "payments/", new SavePaymentRequest("Prenda a prestações", Today.AddDays(3), 1200));
        await PostAsync(admin, home, $"school/{tiagoId}/work", new SchoolWorkRequest(Guid.NewGuid(), SchoolWorkKind.Homework, "Prenda do Tiago", Today.AddDays(2)));
        await PostAsync(admin, home, $"school/{ritaId}/work", new SchoolWorkRequest(Guid.NewGuid(), SchoolWorkKind.Homework, "Prenda da Rita", Today.AddDays(2)));

        Assert.Equal(["Prenda da Rita"], (await SearchAsync(rita, home, "prenda")).Hits.Select(h => h.Title));
        Assert.Equal(4, (await SearchAsync(admin, home, "prenda")).Hits.Count);
    }

    [Fact]
    public async Task An_area_closed_to_a_role_is_closed_here_too_and_other_families_get_404()
    {
        var (admin, _, home) = await Fase1.HouseholdAsync(factory);
        var (guest, _) = await Fase1.MemberAsync(factory, admin, home, "Visita", HouseholdRole.Guest);
        await Fase1.ChoreAsync(admin, home, new SaveChoreRequest("Regar as plantas"));
        Assert.Single((await SearchAsync(guest, home, "regar")).Hits);

        (await admin.PutAsJsonAsync($"/api/households/{home}/permissions",
            new SavePermissionsRequest([PermissionTests.Role(HouseholdRole.Guest, (HouseholdModule.Chores, ModuleAccess.None))]), TestJson.Options)).EnsureSuccessStatusCode();
        Assert.Empty((await SearchAsync(guest, home, "regar")).Hits);

        var (stranger, _) = await factory.CreateUserAsync("Vizinha");
        var response = await stranger.PostAsJsonAsync($"/api/households/{home}/search", new SearchRequest("regar"));
        Assert.Equal(HttpStatusCode.NotFound, response.StatusCode);
    }

    [Fact]
    public async Task Many_answers_are_cut_and_say_so()
    {
        var (admin, _, home) = await Fase1.HouseholdAsync(factory);
        for (var i = 0; i < 10; i++)
        {
            await Fase1.ChoreAsync(admin, home, new SaveChoreRequest($"Limpar {i}"));
        }

        var result = await SearchAsync(admin, home, "limpar");
        Assert.Equal(8, result.Hits.Count);
        Assert.True(result.HasMore);
    }

    [Theory]
    [InlineData("pao", "Pão de forma", 4)]
    [InlineData("forma", "Pão de forma", 3)]
    [InlineData("orma", "Pão de forma", 2)]
    [InlineData("leite", "Pão de forma", 1)]
    [InlineData("queijo", "Pão de forma", null)]
    public void The_beginning_of_the_title_counts_more(string query, string title, int? score) =>
        Assert.Equal(score, TextSearch.Score(TextSearch.Words(query), title, "com Leite"));
}
