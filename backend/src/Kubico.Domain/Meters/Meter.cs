namespace Kubico.Domain.Meters;

/// <summary>O que o contador conta: decide a unidade (m³ ou kWh) e o símbolo.</summary>
public enum MeterKind
{
    Water,
    Electricity,
    Gas,

    /// <summary>Outro que conta em kWh (por exemplo, o que os painéis solares produzem).</summary>
    Other,
}

/// <summary>
/// Um contador da casa. As leituras são números inteiros, como se comunicam. É <see cref="IVersioned"/> porque uma
/// leitura só se valida com as outras à volta: quem escreve uma toca no contador, para duas ao mesmo tempo não se cruzarem.
/// </summary>
public class Meter : IVersioned
{
    public const int MaxPerHousehold = 20;
    public const int MaxName = 60;
    public const int MaxReadings = 1000;

    /// <summary>Uma leitura até este número de dias antes da data já conta para ela.</summary>
    public const int EarlyDays = 5;

    /// <summary>Passados estes dias, a leitura que faltou sai do Hoje: o fornecedor já a estimou.</summary>
    public const int LateDays = 7;

    public Guid Id { get; set; } = Guid.NewGuid();
    public Guid HouseholdId { get; set; }
    public required string Name { get; set; }
    public MeterKind Kind { get; set; }

    /// <summary>Quantos números tem: 1 ou, na luz, 2 (bi-horário) ou 3 (tri-horário).</summary>
    public int Registers { get; set; } = 1;

    /// <summary>O preço de uma unidade em décimas de milésimo de euro (0,1585 € = 1585); null = sem estimativa.</summary>
    public int? UnitPrice { get; set; }

    /// <summary>O que é preciso ter à mão ao comunicar: CPE, CUI ou número de cliente.</summary>
    public string? Reference { get; set; }
    public string? Phone { get; set; }
    public string? Notes { get; set; }

    /// <summary>A primeira data de leitura; as outras partem sempre daqui (dia 31 volta a 31). Null = sem lembrete.</summary>
    public DateOnly? FirstDue { get; set; }
    public int EveryMonths { get; set; } = 1;

    /// <summary>Quando se escolheu a data: as leituras escritas antes disso não contam para ela.</summary>
    public DateTimeOffset ScheduleSetAt { get; set; }

    public Guid? CreatedByUserId { get; set; }
    public DateTimeOffset CreatedAt { get; set; }
    public DateTimeOffset UpdatedAt { get; set; }
    public Guid Version { get; set; }

    /// <summary>
    /// A data da leitura que falta fazer, vista de <paramref name="today"/>: a primeira que as leituras feitas ainda não
    /// cobrem. Nunca mais do que uma em atraso: quem falhou três meses só vê a última.
    /// </summary>
    public DateOnly? NextDue(IEnumerable<MeterReading> readings, DateOnly today)
    {
        if (FirstDue is not { } first)
        {
            return null;
        }

        DateOnly? last = readings.Where(r => r.CreatedAt >= ScheduleSetAt).Select(r => (DateOnly?)r.Date).Max();
        var step = 0;
        DateOnly At(int n) => first.AddMonths(n * EveryMonths);
        while (last is { } done && At(step).AddDays(-EarlyDays) <= done || At(step + 1) <= today)
        {
            step++;
        }

        return At(step);
    }
}

/// <summary>Os números que o contador marcava num dia: um por contador e por dia.</summary>
public class MeterReading
{
    public const int MaxValue = 999_999_999;

    public Guid Id { get; set; } = Guid.NewGuid();
    public Guid MeterId { get; set; }
    public Guid HouseholdId { get; set; }
    public DateOnly Date { get; set; }
    public int Value1 { get; set; }
    public int? Value2 { get; set; }
    public int? Value3 { get; set; }

    /// <summary>O contador foi trocado (ou deu a volta): o que gastou desde a leitura anterior não se sabe.</summary>
    public bool IsNewMeter { get; set; }

    /// <summary>Null quando quem a escreveu apagou a conta.</summary>
    public Guid? CreatedByUserId { get; set; }
    public DateTimeOffset CreatedAt { get; set; }

    public int[] Values => [Value1, .. new[] { Value2, Value3 }.OfType<int>()];

    public void Set(IReadOnlyList<int> values) =>
        (Value1, Value2, Value3) = (values[0], values.Count > 1 ? values[1] : null, values.Count > 2 ? values[2] : null);

    /// <summary>
    /// Se esta leitura pode vir a seguir à outra: nenhum número desce. Um contador novo, ou uma tarifa com outros números,
    /// começa a contar do princípio.
    /// </summary>
    public bool Follows(MeterReading previous) =>
        StartsOver(previous) || Values.Zip(previous.Values).All(v => v.First >= v.Second);

    public bool StartsOver(MeterReading previous) => IsNewMeter || Values.Length != previous.Values.Length;
}
