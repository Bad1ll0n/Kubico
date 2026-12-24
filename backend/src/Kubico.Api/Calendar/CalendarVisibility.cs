using System.Security.Cryptography;
using Kubico.Api.Common;
using Kubico.Domain.Calendar;
using Kubico.Domain.Households;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Calendar;

/// <summary>O que alguém vê de um evento.</summary>
public enum EventSight
{
    None,
    Busy,
    Full,
}

/// <summary>
/// O único sítio que decide quem vê cada evento (fase 5F). Quem lê <c>db.CalendarEvents</c> para mostrar, copiar ou
/// mudar passa por aqui; o <c>EventPrivacyTests</c> falha se aparecer uma leitura num ficheiro que não esteja na lista.
/// <c>viewer</c> a null é a casa toda à volta de um ecrã partilhado (o painel de cozinha): ninguém é o dono.
/// </summary>
public static class CalendarVisibility
{
    /// <summary>Baralha os ids do que se mostra só como ocupado; muda ao reiniciar, o que não faz mal (a app recarrega).</summary>
    private static readonly byte[] Key = RandomNumberGenerator.GetBytes(32);

    public static EventSight SightOf(CalendarEvent e, Guid? viewer) => e.Visibility switch
    {
        EventVisibility.Household => EventSight.Full,
        _ when viewer is not null && e.OwnerUserId == viewer => EventSight.Full,
        EventVisibility.Busy => EventSight.Busy,
        _ => EventSight.None,
    };

    /// <summary>O que esta pessoa vê, por inteiro ou só como ocupado (ver <see cref="SightOf"/> antes de o mostrar).</summary>
    public static IQueryable<CalendarEvent> VisibleTo(this IQueryable<CalendarEvent> events, Guid? viewer) =>
        events.Where(e => e.Visibility != EventVisibility.Private || (viewer != null && e.OwnerUserId == viewer));

    /// <summary>Só o que esta pessoa vê por inteiro: os da casa e os seus. É também o que pode mudar, se gerir o calendário.</summary>
    public static IQueryable<CalendarEvent> OpenTo(this IQueryable<CalendarEvent> events, Guid viewer) =>
        events.Where(e => e.Visibility == EventVisibility.Household || e.OwnerUserId == viewer);

    /// <summary>
    /// "Ocupado": as horas e a pessoa, sem título, notas, local, lembretes nem a que série pertence, e com um id que
    /// não serve para mais nada.
    /// </summary>
    public static CalendarEventDto Redact(EventOccurrence o, string language) => new(
        OpaqueId(o), o.Event.HouseholdId, Texts.Translate("Ocupado", language), null, null, o.IsAllDay,
        o.IsAllDay ? null : o.Start, o.IsAllDay ? null : o.End, o.StartDate, o.EndDate, null, [o.Event.OwnerUserId!.Value],
        null, null, null, null, DateTimeOffset.UnixEpoch, null, EventVisibility.Busy, o.Event.OwnerUserId, IsRedacted: true);

    private static Guid OpaqueId(EventOccurrence o)
    {
        Span<byte> source = stackalloc byte[20];
        o.Event.Id.TryWriteBytes(source);
        BitConverter.TryWriteBytes(source[16..], o.Date.DayNumber);
        return new Guid(HMACSHA256.HashData(Key, source)[..16]);
    }

    /// <summary>
    /// Eventos que eram da casa e passam a ser só de uma pessoa: o histórico que fala deles fica só para ela, e os avisos
    /// que os outros tinham (com o título) apagam-se. Grava-se com o resto da alteração.
    /// </summary>
    public static async Task HideTracesAsync(
        KubicoDbContext db, Guid householdId, Guid ownerUserId, IReadOnlyCollection<Guid> eventIds, CancellationToken ct)
    {
        if (eventIds.Count == 0)
        {
            return;
        }

        var keys = eventIds.SelectMany(id => new[] { $"{nameof(CalendarEvent)}:{id}", $"^{nameof(CalendarEvent)}:{id}" }).ToHashSet();
        var ids = (await db.ActivityEntries.AsNoTracking()
                .Where(a => a.HouseholdId == householdId && a.Module == HouseholdModule.Calendar && !a.IsOwnerOnly)
                .Select(a => new { a.Id, a.EntityKeys })
                .ToListAsync(ct))
            .Where(a => a.EntityKeys.Any(keys.Contains))
            .Select(a => a.Id)
            .ToList();
        foreach (var entry in await db.ActivityEntries.Where(a => ids.Contains(a.Id)).ToListAsync(ct))
        {
            (entry.PrivateToUserId, entry.IsOwnerOnly) = (ownerUserId, true);
        }

        db.EventReminders.RemoveRange(await db.EventReminders
            .Where(r => r.HouseholdId == householdId && r.UserId != ownerUserId && eventIds.Contains(r.EventId)).ToListAsync(ct));
        db.Notifications.RemoveRange(await db.Notifications
            .Where(n => n.HouseholdId == householdId && n.UserId != ownerUserId && n.EntityId != null && eventIds.Contains(n.EntityId.Value))
            .ToListAsync(ct));
    }
}
