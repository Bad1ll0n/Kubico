namespace Kubico.Domain.Calendar;

/// <summary>
/// O lembrete que uma pessoa escolheu para si num evento, em vez do lembrete do evento (<see cref="CalendarEvent.ReminderMinutes"/>).
/// Sem linha, vale o do evento; com a lista vazia, a pessoa não quer ser lembrada. Só ela o sabe.
/// </summary>
public class EventReminder
{
    public Guid EventId { get; set; }
    public Guid UserId { get; set; }
    public Guid HouseholdId { get; set; }

    /// <summary>Minutos antes do início, como em <see cref="CalendarEvent.ReminderMinutes"/>.</summary>
    public List<int> Minutes { get; set; } = [];

    /// <summary>Quando se escolheu: um lembrete cuja hora já tinha passado não se recupera.</summary>
    public DateTimeOffset UpdatedAt { get; set; }

    /// <summary>
    /// A escolha que vale em cada evento: a do próprio evento ou, num dia alterado de uma série, a da série.
    /// </summary>
    public static EventReminder? For(CalendarEvent e, IReadOnlyDictionary<Guid, EventReminder> byEvent) =>
        byEvent.GetValueOrDefault(e.Id) ?? (e.SeriesId is { } series ? byEvent.GetValueOrDefault(series) : null);
}
