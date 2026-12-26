using System.ComponentModel.DataAnnotations;
using System.Security.Claims;
using Kubico.Api.Calendar;
using Kubico.Api.Common;
using Kubico.Domain.Calendar;
using Kubico.Domain.Households;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Households;

/// <summary>O que se encontra; a app sabe por aqui que área abrir.</summary>
public enum SearchKind
{
    Event,
    Chore,
    Item,
    Recipe,
    Expense,
    Payment,
    Appliance,
    Document,
    Contact,
    Note,
    Pet,
    School,
    Wall,
    Memory,

    /// <summary>Um evento de um calendário de fora: abre o calendário nesse dia.</summary>
    Outside,
    Meter,
    Pantry,
}

public record SearchRequest([property: Required, StringLength(100, MinimumLength = 1)] string Query);

/// <summary><paramref name="ListId"/> só vai nos artigos; <paramref name="IsDone"/>: tarefa feita, artigo no carrinho, já passou.</summary>
public record SearchHitDto(
    SearchKind Kind,
    Guid Id,
    string Title,
    string? Detail = null,
    DateOnly? Date = null,
    TimeOnly? Time = null,
    int? AmountCents = null,
    Guid? UserId = null,
    Guid? ListId = null,
    bool IsDone = false);

/// <param name="HasMore">Havia mais do que se mostra: vale a pena escrever mais uma palavra.</param>
public record SearchDto(IReadOnlyList<SearchHitDto> Hits, bool HasMore);

/// <summary>
/// Procurar em tudo o que é da casa (fase 7). Cada área entra só com as permissões e as regras dela: o que a pessoa não
/// veria ao abrir a área também não aparece aqui. A saúde e os números dos documentos nunca se procuram: o ecrã pode
/// estar à vista de outros. É um POST para o que se escreve não ficar em endereços nem em registos.
/// </summary>
public static class SearchEndpoints
{
    private const int PerKind = 8;

    private sealed record Found(int Score, SearchHitDto Hit);

    public static RouteGroupBuilder MapSearchEndpoints(this RouteGroupBuilder api)
    {
        api.MapPost("/households/{householdId:guid}/search", Search)
            .WithTags("Households")
            .RequireAuthorization();
        return api;
    }

    private static async Task<IResult> Search(
        Guid householdId, SearchRequest request, ClaimsPrincipal principal, KubicoDbContext db, HouseholdAccess access,
        TimeProvider clock, CancellationToken ct)
    {
        var me = principal.GetUserId();
        var (role, error) = await access.RequireMemberAsync(me, householdId, ct);
        if (error is not null)
        {
            return error;
        }

        var words = TextSearch.Words(request.Query);
        if (words.Sum(w => w.Length) < 2)
        {
            return Results.Ok(new SearchDto([], false));
        }

        var household = await db.Households.AsNoTracking().SingleAsync(h => h.Id == householdId, ct);
        var now = clock.GetUtcNow();
        var today = household.Today(now);
        var names = await db.Memberships.AsNoTracking()
            .Where(m => m.HouseholdId == householdId)
            .Select(m => new { m.UserId, m.User.DisplayName })
            .ToDictionaryAsync(m => m.UserId, m => m.DisplayName, ct);
        string? NameOf(Guid? id) => id is { } known ? names.GetValueOrDefault(known) : null;

        var found = new List<Found>();
        void Add(SearchHitDto hit, params string?[] rest)
        {
            if (TextSearch.Score(words, hit.Title, [hit.Detail, .. rest]) is { } score)
            {
                found.Add(new Found(score, hit));
            }
        }

        async Task<(bool Sees, ModuleAccess Level)> SeesAsync(HouseholdModule module)
        {
            var (_, level, denied) = await access.RequireAsync(me, householdId, module, ModuleAccess.View, ct);
            return (denied is null, level);
        }

        if ((await SeesAsync(HouseholdModule.Calendar)).Sees)
        {
            await AddEventsAsync();
            // Uma coisa que se repete é uma só resposta: a próxima vez ou, se já acabou, a última.
            foreach (var same in (await OutsideCalendarEndpoints.OpenEventsAsync(db, householdId, me, ct)).GroupBy(x => (x.Calendar.Id, x.Event.Title)))
            {
                var (hit, day, at, past) = same.Select(x => WhenOutside(x.Event)).OrderBy(w => w.Past)
                    .ThenBy(w => w.Past ? -w.Date.DayNumber : w.Date.DayNumber).ThenBy(w => w.Time).First();
                var calendar = same.First().Calendar;
                Add(new(SearchKind.Outside, hit.Id, hit.Title!, calendar.Name, day, at, UserId: calendar.MemberUserId, IsDone: past),
                    hit.Location, NameOf(calendar.MemberUserId));
            }
        }

        if ((await SeesAsync(HouseholdModule.Chores)).Sees)
        {
            foreach (var c in await db.Chores.AsNoTracking()
                         .Where(c => c.HouseholdId == householdId && c.ArchivedAt == null)
                         .Select(c => new { c.Id, c.Title, c.Notes, c.DueDate, c.AssigneeUserId, c.CompletedAt })
                         .ToListAsync(ct))
            {
                Add(new(SearchKind.Chore, c.Id, c.Title, Date: c.DueDate, UserId: c.AssigneeUserId, IsDone: c.CompletedAt is not null),
                    c.Notes, NameOf(c.AssigneeUserId));
            }
        }

        if ((await SeesAsync(HouseholdModule.Shopping)).Sees)
        {
            foreach (var i in await db.ShoppingItems.AsNoTracking()
                         .Where(i => i.List.HouseholdId == householdId)
                         .Select(i => new { i.Id, i.Name, i.ListId, List = i.List.Name, i.IsChecked })
                         .ToListAsync(ct))
            {
                Add(new(SearchKind.Item, i.Id, i.Name, i.List, ListId: i.ListId, IsDone: i.IsChecked));
            }
        }

        if ((await SeesAsync(HouseholdModule.Meals)).Sees)
        {
            foreach (var r in await db.Recipes.AsNoTracking().Where(r => r.HouseholdId == householdId).ToListAsync(ct))
            {
                Add(new(SearchKind.Recipe, r.Id, r.Title), [.. r.Ingredients.Select(i => i.Name), .. r.Tags]);
            }

            foreach (var i in await db.PantryItems.AsNoTracking().Where(i => i.HouseholdId == householdId).ToListAsync(ct))
            {
                Add(new(SearchKind.Pantry, i.Id, i.Name, i.Quantity, i.ExpiresOn), i.Category);
            }
        }

        if ((await SeesAsync(HouseholdModule.Expenses)).Sees)
        {
            foreach (var e in await db.Expenses.AsNoTracking()
                         .Where(e => e.HouseholdId == householdId)
                         .Select(e => new { e.Id, e.Description, e.AmountCents, e.Date, e.PaidByUserId })
                         .ToListAsync(ct))
            {
                Add(new(SearchKind.Expense, e.Id, e.Description, Date: e.Date, AmountCents: e.AmountCents, UserId: e.PaidByUserId),
                    NameOf(e.PaidByUserId));
            }

            foreach (var m in await db.Meters.AsNoTracking().Where(m => m.HouseholdId == householdId).ToListAsync(ct))
            {
                Add(new(SearchKind.Meter, m.Id, m.Name, m.Reference), m.Notes, m.Phone);
            }
        }

        // As crianças nunca veem os pagamentos, e os pessoais são só do dono (PaymentViewer).
        var (viewer, noPayments) = await Payments.PaymentEndpoints.RequireAsync(me, householdId, ModuleAccess.View, access, ct);
        if (noPayments is null)
        {
            foreach (var (p, occurrences) in await Payments.PaymentQueries.LoadAsync(db, householdId, viewer, ended: false, ct))
            {
                Add(new(SearchKind.Payment, p.Id, p.Name, Date: p.Next(occurrences, today), AmountCents: p.AmountCents, UserId: p.ResponsibleUserId),
                    p.Notes, NameOf(p.ResponsibleUserId));
            }
        }

        var home = await SeesAsync(HouseholdModule.Home);
        if (home.Sees)
        {
            await AddHomeAsync(home.Level >= ModuleAccess.Manage);
        }

        var students = await School.SchoolEndpoints.VisibleToAsync(db, householdId, me, role!.Value, ct);
        foreach (var w in await db.SchoolWorks.AsNoTracking()
                     .Where(w => w.HouseholdId == householdId && students.Contains(w.UserId))
                     .ToListAsync(ct))
        {
            Add(new(SearchKind.School, w.Id, w.Title, w.Subject, w.DueDate, UserId: w.UserId, IsDone: w.DoneAt is not null || w.DueDate < today),
                w.Notes, NameOf(w.UserId));
        }

        // O mural e as memórias são de todos os membros.
        foreach (var p in await db.WallPosts.AsNoTracking()
                     .Where(p => p.HouseholdId == householdId && p.Text != null)
                     .Select(p => new { p.Id, p.Text, p.AuthorUserId, p.MemoryDate, p.IsMemory, p.CreatedAt })
                     .ToListAsync(ct))
        {
            Add(new(p.IsMemory ? SearchKind.Memory : SearchKind.Wall, p.Id, p.Text!,
                Date: p.MemoryDate ?? DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(p.CreatedAt, household.TimeZone).DateTime),
                UserId: p.AuthorUserId), NameOf(p.AuthorUserId));
        }

        // Dentro de cada tipo: o que responde melhor, o que ainda está por fazer, e o mais próximo de hoje.
        var kinds = found.GroupBy(f => f.Hit.Kind)
            .Select(g => g.OrderByDescending(f => f.Score)
                .ThenBy(f => f.Hit.IsDone)
                .ThenBy(f => f.Hit.Date is { } date ? Math.Abs(date.DayNumber - today.DayNumber) : int.MaxValue)
                .ThenBy(f => f.Hit.Title, StringComparer.CurrentCultureIgnoreCase)
                .ToList())
            .OrderByDescending(g => g[0].Score)
            .ThenBy(g => g[0].Hit.Kind)
            .ToList();
        return Results.Ok(new SearchDto([.. kinds.SelectMany(g => g.Take(PerKind)).Select(f => f.Hit)], kinds.Any(g => g.Count > PerKind)));

        // Só os que a pessoa vê por inteiro: um "ocupado" ou um privado de outra pessoa não se encontra pelo título.
        async Task AddEventsAsync()
        {
            var candidates = await db.CalendarEvents.AsNoTracking()
                .OpenTo(me)
                .Where(e => e.HouseholdId == householdId)
                .Select(e => new { e.Id, e.Title, e.Location, e.Notes, e.ParticipantUserIds })
                .ToListAsync(ct);
            var ids = candidates
                .Where(e => TextSearch.Score(words, e.Title, [e.Location, e.Notes, .. e.ParticipantUserIds.Select(p => NameOf(p))]) is not null)
                .Select(e => e.Id)
                .ToList();
            var events = await db.CalendarEvents.AsNoTracking().OpenTo(me)
                .Where(e => e.HouseholdId == householdId && ids.Contains(e.Id)).ToListAsync(ct);

            // Uma série e os seus dias alterados são uma só resposta: a próxima vez ou, se já acabou, a última.
            foreach (var series in events.GroupBy(e => e.SeriesId ?? e.Id))
            {
                var (e, date, time, past) = series.Select(When).OrderBy(w => w.Past).ThenBy(w => w.Past ? -w.Date.DayNumber : w.Date.DayNumber)
                    .ThenBy(w => w.Time).First();
                Add(new(SearchKind.Event, e.Id, e.Title, e.Location, date, time, UserId: e.ParticipantUserIds is [var only] ? only : null, IsDone: past),
                    [e.Notes, .. e.ParticipantUserIds.Select(p => NameOf(p))]);
            }
        }

        (OutsideEvent Event, DateOnly Date, TimeOnly? Time, bool Past) WhenOutside(OutsideEvent e)
        {
            if (e.StartDate is { } start)
            {
                return (e, start, null, e.EndDate < today);
            }

            var local = TimeZoneInfo.ConvertTime(e.StartsAt!.Value, household.TimeZone).DateTime;
            return (e, DateOnly.FromDateTime(local), TimeOnly.FromDateTime(local), e.EndsAt < now);
        }

        (CalendarEvent Event, DateOnly Date, TimeOnly? Time, bool Past) When(CalendarEvent e)
        {
            var next = e.Occurrences(now, now.AddYears(2), household.TimeZone).FirstOrDefault();
            // Já acabou: o último dia da série (com a margem da RecurrenceEndDate), ou o próprio dia.
            var last = next ?? e.Occurrences(DateTimeOffset.UnixEpoch, now, household.TimeZone).LastOrDefault();
            if (last is null)
            {
                return (e, e.StartDate ?? DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(e.StartsAt!.Value, household.TimeZone).DateTime), null, e.IsAllDay ? e.EndDate < today : e.EndsAt < now);
            }

            TimeOnly? time = last.IsAllDay ? null : TimeOnly.FromDateTime(TimeZoneInfo.ConvertTime(last.Start, household.TimeZone).DateTime);
            return (e, last.Date, time, next is null);
        }

        async Task AddHomeAsync(bool manager)
        {
            foreach (var a in await db.Appliances.AsNoTracking().Where(a => a.HouseholdId == householdId).ToListAsync(ct))
            {
                var detail = string.Join(" · ", new[] { a.Brand, a.Model, a.Plate, a.Room }.Where(t => !string.IsNullOrWhiteSpace(t)));
                Add(new(SearchKind.Appliance, a.Id, a.Name, detail.Length > 0 ? detail : null), [a.Notes, .. a.Maintenance.Select(m => m.Title)]);
            }

            // Os documentos de outra pessoa só os vê quem gere a área (como em GetHome).
            foreach (var d in await db.HomeDocuments.AsNoTracking()
                         .Where(d => d.HouseholdId == householdId && (manager || d.OwnerUserId == me || d.OwnerUserId == null))
                         .Select(d => new { d.Id, d.Name, d.OwnerUserId, d.ExpiresOn })
                         .ToListAsync(ct))
            {
                Add(new(SearchKind.Document, d.Id, d.Name, Date: d.ExpiresOn, UserId: d.OwnerUserId), NameOf(d.OwnerUserId));
            }

            foreach (var c in await db.HouseContacts.AsNoTracking().Where(c => c.HouseholdId == householdId).ToListAsync(ct))
            {
                var detail = string.Join(" · ", new[] { c.Role, c.Phone }.Where(t => !string.IsNullOrWhiteSpace(t)));
                Add(new(SearchKind.Contact, c.Id, c.Name, detail.Length > 0 ? detail : null), c.Notes);
            }

            foreach (var n in await db.HouseNotes.AsNoTracking()
                         .Where(n => n.HouseholdId == householdId && (n.Until == null || n.Until >= today)).ToListAsync(ct))
            {
                Add(new(SearchKind.Note, n.Id, n.Text, Date: n.Until, UserId: n.CreatedByUserId), NameOf(n.CreatedByUserId));
            }

            var cares = (await db.PetCares.AsNoTracking().Where(c => c.HouseholdId == householdId && !c.IsFinished).ToListAsync(ct)).ToLookup(c => c.PetId);
            foreach (var p in await db.Pets.AsNoTracking().Where(p => p.HouseholdId == householdId).ToListAsync(ct))
            {
                Add(new(SearchKind.Pet, p.Id, p.Name, p.Breed), [p.VetName, p.Food, p.Notes, .. cares[p.Id].Select(c => c.Title)]);
            }
        }
    }
}
