namespace Kubico.Domain.Meters;

/// <summary>O que se gastou entre duas leituras seguidas.</summary>
public readonly record struct ConsumptionPeriod(DateOnly From, DateOnly To, long Amount)
{
    public int Days => To.DayNumber - From.DayNumber;
    public double PerDay => (double)Amount / Days;
}

/// <summary>O gasto de um mês; com menos <paramref name="Days"/> do que o mês, faltam leituras para o saber todo.</summary>
public readonly record struct MonthConsumption(DateOnly Month, decimal Amount, int Days);

/// <summary>
/// As contas dos contadores. As leituras raramente são no dia 1: o que se gastou entre duas reparte-se por igual pelos
/// dias, e cada mês soma os seus.
/// </summary>
public static class Consumption
{
    /// <summary>Mais do que isto acima do habitual (em %), avisa-se: pode ser uma fuga.</summary>
    public const int UnusualFrom = 50;

    public static List<ConsumptionPeriod> Periods(IEnumerable<MeterReading> readings)
    {
        var ordered = readings.OrderBy(r => r.Date).ToList();
        return [.. ordered.Zip(ordered.Skip(1))
            .Where(p => !p.Second.StartsOver(p.First))
            .Select(p => new ConsumptionPeriod(p.First.Date, p.Second.Date, p.Second.Values.Sum(v => (long)v) - p.First.Values.Sum(v => (long)v)))];
    }

    /// <summary>Os meses com alguma coisa medida, do mais antigo ao mais recente, no máximo os últimos <paramref name="max"/>.</summary>
    public static List<MonthConsumption> ByMonth(IReadOnlyCollection<ConsumptionPeriod> periods, int max = 24)
    {
        var months = new SortedDictionary<DateOnly, (decimal Amount, int Days)>();
        foreach (var p in periods)
        {
            // Os dias do período são os seguintes à primeira leitura, até ao da segunda.
            for (var from = p.From.AddDays(1); from <= p.To;)
            {
                var month = new DateOnly(from.Year, from.Month, 1);
                var next = month.AddMonths(1);
                var until = next <= p.To ? next : p.To.AddDays(1);
                var days = until.DayNumber - from.DayNumber;
                var so = months.GetValueOrDefault(month);
                months[month] = (so.Amount + (decimal)p.Amount * days / p.Days, so.Days + days);
                from = until;
            }
        }

        return [.. months.TakeLast(max).Select(m => new MonthConsumption(m.Key, Math.Round(m.Value.Amount, 1), m.Value.Days))];
    }

    /// <summary>
    /// Quanto o último período gastou por dia acima do habitual (os seis anteriores), em %; null se está dentro do normal
    /// ou se ainda não há com que comparar.
    /// </summary>
    public static int? UnusualPercent(IReadOnlyList<ConsumptionPeriod> periods)
    {
        var before = periods.SkipLast(1).TakeLast(6).ToList();
        if (before.Count < 2 || before.Sum(p => p.Days) < 40 || periods[^1].Days < 5)
        {
            return null;
        }

        var usual = (double)before.Sum(p => p.Amount) / before.Sum(p => p.Days);
        if (usual <= 0)
        {
            return null;
        }

        var over = (int)Math.Min(9999, Math.Round((periods[^1].PerDay / usual - 1) * 100));
        return over >= UnusualFrom ? over : null;
    }
}
