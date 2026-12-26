namespace Kubico.Domain.Calendar;

/// <summary>Um intervalo em que toda a gente escolhida está livre.</summary>
public readonly record struct FreeSlot(DateTimeOffset Start, DateTimeOffset End);

/// <summary>
/// Tempo livre comum: os intervalos de cada dia em que ninguém está ocupado. Ocupam uma pessoa os eventos com hora em que
/// participa (ou que são da casa toda) e as boleias, com a mesma margem dos conflitos. Os de dia inteiro não ocupam
/// ninguém, também como nos conflitos; as ausências entram à parte.
/// </summary>
public static class FreeTime
{
    public const int MaxSuggestions = 5;

    /// <summary>As sugestões começam a horas certas (17:15, e não 17:08).</summary>
    private static readonly TimeSpan Step = TimeSpan.FromMinutes(15);

    /// <summary>Quando é que uma ocorrência ocupa alguma destas pessoas.</summary>
    public static IEnumerable<FreeSlot> BusyTimes(EventOccurrence o, IReadOnlySet<Guid> people)
    {
        if (o.IsAllDay)
        {
            yield break;
        }

        var (e, margin) = (o.Event, CalendarConflicts.DefaultRideMargin);
        if (e.ParticipantUserIds.Count == 0 || e.ParticipantUserIds.Any(people.Contains))
        {
            yield return new(o.Start, o.End);
        }

        if (e.DropOffUserId is { } dropOff && people.Contains(dropOff))
        {
            yield return new(o.Start - margin, o.Start + margin);
        }

        if (e.PickUpUserId is { } pickUp && people.Contains(pickUp))
        {
            yield return new(o.End - margin, o.End + margin);
        }
    }

    /// <summary>
    /// Os intervalos livres com pelo menos <paramref name="duration"/> entre <paramref name="earliest"/> e
    /// <paramref name="latest"/> (meia-noite é o fim do dia), de <paramref name="from"/> a <paramref name="to"/> e nunca
    /// antes de <paramref name="now"/>. Primeiro um por dia, para haver escolha; se não chegarem, os outros de cada dia.
    /// </summary>
    public static IReadOnlyList<FreeSlot> Find(
        IEnumerable<FreeSlot> busy, DateOnly from, DateOnly to, TimeOnly earliest, TimeOnly latest, TimeSpan duration,
        DateTimeOffset now, TimeZoneInfo zone)
    {
        var taken = busy.OrderBy(b => b.Start).ToList();
        var found = new List<(int Order, FreeSlot Slot)>();
        for (var day = from; day <= to; day = day.AddDays(1))
        {
            var cursor = RoundUp(Max(ZonedTime.ToInstant(day.ToDateTime(earliest), zone), now));
            var end = latest == TimeOnly.MinValue
                ? ZonedTime.StartOfDay(day.AddDays(1), zone)
                : ZonedTime.ToInstant(day.ToDateTime(latest), zone);
            var order = 0;
            foreach (var b in taken.Where(b => b.End > cursor && b.Start < end))
            {
                if (b.Start - cursor >= duration)
                {
                    found.Add((order++, new(cursor, b.Start)));
                }

                cursor = RoundUp(Max(cursor, b.End));
            }

            if (end - cursor >= duration)
            {
                found.Add((order, new(cursor, end)));
            }
        }

        return [.. found.OrderBy(f => f.Order).ThenBy(f => f.Slot.Start).Take(MaxSuggestions).Select(f => f.Slot).OrderBy(s => s.Start)];
    }

    private static DateTimeOffset RoundUp(DateTimeOffset t)
    {
        var over = t.UtcTicks % Step.Ticks;
        return over == 0 ? t : t.AddTicks(Step.Ticks - over);
    }

    private static DateTimeOffset Max(DateTimeOffset a, DateTimeOffset b) => a >= b ? a : b;
}
