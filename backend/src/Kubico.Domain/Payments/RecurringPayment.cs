using Kubico.Domain.Calendar;

namespace Kubico.Domain.Payments;

public enum PaymentCategory
{
    Other = 0,
    Housing = 1,
    Energy = 2,
    Water = 3,
    Telecom = 4,
    Streaming = 5,
    Health = 6,
    Insurance = 7,
    Education = 8,
    Transport = 9,
    Loan = 10,
}

/// <summary>Como se paga. É só um rótulo: o Kubico lembra, não paga, e não guarda IBAN, cartões nem credenciais.</summary>
public enum PaymentMethod
{
    Other = 0,
    DirectDebit = 1,
    Card = 2,
    Multibanco = 3,
    MbWay = 4,
    Transfer = 5,
    Cash = 6,
}

public enum PaymentUnit
{
    Week = 0,
    Month = 1,
    Year = 2,
}

/// <summary>Em que dia do mês vence: sempre o mesmo, o último, ou o primeiro dia útil (a renda).</summary>
public enum DueRule
{
    FixedDay = 0,
    LastDay = 1,
    FirstWorkday = 2,
}

/// <summary>
/// Um pagamento que se repete (fase 5E): a renda, a luz, o streaming. As datas calculam-se de <see cref="FirstDue"/>
/// (<see cref="Dates"/>); em <see cref="PaymentOccurrence"/> fica só o que há a guardar de cada uma. Com
/// <see cref="OwnerUserId"/> é pessoal: só essa pessoa o vê, nem o administrador.
/// </summary>
public class RecurringPayment : IVersioned
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public Guid HouseholdId { get; set; }
    public required string Name { get; set; }
    public PaymentCategory Category { get; set; }
    public string? Notes { get; set; }

    /// <summary>Preenchido, é só desta pessoa.</summary>
    public Guid? OwnerUserId { get; set; }

    /// <summary>Quem trata dele (e recebe os avisos); null = quem gere as despesas.</summary>
    public Guid? ResponsibleUserId { get; set; }

    public Guid CreatedByUserId { get; set; }

    /// <summary>O valor certo ou, se <see cref="IsVariable"/>, uma estimativa (pode faltar).</summary>
    public int? AmountCents { get; set; }

    public bool IsVariable { get; set; }
    public PaymentMethod Method { get; set; }
    public PaymentUnit Unit { get; set; } = PaymentUnit.Month;
    public int Interval { get; set; } = 1;
    public DueRule Rule { get; set; }

    /// <summary>O primeiro vencimento deste plano: as datas partem sempre daqui, nunca do vencimento anterior.</summary>
    public DateOnly FirstDue { get; set; }

    /// <summary>O dia do mês escolhido (31 volta a 31 depois de fevereiro).</summary>
    public int DueDay { get; set; }

    /// <summary>O último dia em que ainda vence (uma prestação que acaba); null = sem fim.</summary>
    public DateOnly? EndDate { get; set; }

    /// <summary>Quantos dias antes se avisa (e no próprio dia); null = não avisar.</summary>
    public int? RemindDaysBefore { get; set; } = 3;

    /// <summary>O fim do contrato, da fidelização ou (com <see cref="IsTrial"/>) da experiência grátis.</summary>
    public DateOnly? ContractEnd { get; set; }

    /// <summary>Com quantos dias de antecedência se tem de avisar para não renovar.</summary>
    public int NoticeDays { get; set; }

    public bool IsTrial { get; set; }

    /// <summary>Entre quem se divide, em partes iguais (vazio = não cria despesa).</summary>
    public List<Guid> SplitWith { get; set; } = [];

    /// <summary>Terminado: sai das contas e dos avisos, e o histórico fica.</summary>
    public DateTimeOffset? ArchivedAt { get; set; }

    public DateTimeOffset CreatedAt { get; set; }
    public DateTimeOffset UpdatedAt { get; set; }
    public Guid Version { get; set; }

    /// <summary>Sai sozinho da conta: não se paga, confere-se ("deve ter saído").</summary>
    public bool IsAutomatic => Method is PaymentMethod.DirectDebit or PaymentMethod.Card;

    /// <summary>Até quando se tem de decidir para não renovar.</summary>
    public DateOnly? DecideBy => ContractEnd?.AddDays(-NoticeDays);

    /// <summary>
    /// Muda o plano de datas a partir de <paramref name="nextDue"/>. Se a data é a que já estava prevista
    /// (<paramref name="sameDate"/>), guarda-se o dia escolhido: 28 de fevereiro de quem paga a 31 continua a ser 31.
    /// </summary>
    public void Plan(PaymentUnit unit, int interval, DueRule rule, DateOnly nextDue, bool sameDate = false)
    {
        (Unit, Interval, Rule) = (unit, interval, unit == PaymentUnit.Week ? DueRule.FixedDay : rule);
        DueDay = sameDate && DueDay > 0 ? DueDay : nextDue.Day;
        FirstDue = nextDue;
        if (Rule != DueRule.FixedDay)
        {
            var first = InMonth(nextDue.Year, nextDue.Month);
            FirstDue = first >= nextDue ? first : InMonth(nextDue.AddMonths(1).Year, nextDue.AddMonths(1).Month);
        }
    }

    /// <summary>Os vencimentos do plano entre dois dias (inclusive), por ordem.</summary>
    public IEnumerable<DateOnly> Dates(DateOnly from, DateOnly to)
    {
        var last = EndDate is { } end && end < to ? end : to;
        var months = Interval * (Unit == PaymentUnit.Year ? 12 : 1);
        var passed = Unit == PaymentUnit.Week
            ? (from.DayNumber - FirstDue.DayNumber) / (7 * Interval)
            : ((from.Year - FirstDue.Year) * 12 + from.Month - FirstDue.Month) / months;
        for (var k = Math.Max(0, passed - 1); ; k++)
        {
            DateOnly date;
            if (Unit == PaymentUnit.Week)
            {
                date = FirstDue.AddDays(7 * Interval * k);
            }
            else
            {
                var month = new DateOnly(FirstDue.Year, FirstDue.Month, 1).AddMonths(months * k);
                date = InMonth(month.Year, month.Month);
            }

            if (date > last)
            {
                yield break;
            }

            if (date >= from)
            {
                yield return date;
            }
        }
    }

    private DateOnly InMonth(int year, int month)
    {
        var days = DateTime.DaysInMonth(year, month);
        switch (Rule)
        {
            case DueRule.LastDay:
                return new DateOnly(year, month, days);
            case DueRule.FirstWorkday:
                var first = new DateOnly(year, month, 1);
                var holidays = PortugueseHolidays.Between(first, first.AddDays(9)).Select(h => h.Date).ToHashSet();
                while (first.DayOfWeek is DayOfWeek.Saturday or DayOfWeek.Sunday || holidays.Contains(first))
                {
                    first = first.AddDays(1);
                }

                return first;
            default:
                return new DateOnly(year, month, Math.Min(DueDay, days));
        }
    }

    /// <summary>
    /// O que está por resolver até <paramref name="to"/>: os vencimentos do plano e os que ficaram em aberto de um plano
    /// anterior, menos os pagos e os saltados.
    /// </summary>
    public IEnumerable<DateOnly> Unresolved(IReadOnlyCollection<PaymentOccurrence> occurrences, DateOnly to)
    {
        var resolved = occurrences.Where(o => o.Status != OccurrenceStatus.Open).Select(o => o.DueDate).ToHashSet();
        return Dates(FirstDue, to)
            .Concat(occurrences.Where(o => o.Status == OccurrenceStatus.Open && o.DueDate <= to).Select(o => o.DueDate))
            .Where(d => !resolved.Contains(d))
            .Distinct()
            .Order();
    }

    /// <summary>O próximo vencimento por resolver, de <paramref name="today"/> em diante; null se já não há mais.</summary>
    public DateOnly? Next(IReadOnlyCollection<PaymentOccurrence> occurrences, DateOnly today)
    {
        var resolved = occurrences.Where(o => o.Status != OccurrenceStatus.Open).Select(o => o.DueDate).ToHashSet();
        return Dates(today, today.AddYears(Unit == PaymentUnit.Year ? Interval * 3 : 12))
            .Where(d => !resolved.Contains(d))
            .Select(d => (DateOnly?)d)
            .FirstOrDefault();
    }

    /// <summary>
    /// Quanto custa por ano, para comparar o que se paga em ritmos diferentes. Um valor que varia usa a estimativa ou,
    /// sem ela, o último pago.
    /// </summary>
    public long YearlyCents(int? lastPaidCents)
    {
        decimal amount = AmountCents ?? lastPaidCents ?? 0;
        return (long)Math.Round(amount * Unit switch
        {
            PaymentUnit.Week => 365.25m / 7 / Interval,
            PaymentUnit.Year => 1m / Interval,
            _ => 12m / Interval,
        });
    }
}

public enum OccurrenceStatus
{
    /// <summary>Por pagar, com algo já guardado (o valor da fatura, a referência).</summary>
    Open = 0,
    Paid = 1,

    /// <summary>Desta vez não houve nada a pagar.</summary>
    Skipped = 2,
}

/// <summary>
/// O que se sabe de um vencimento. O índice único (pagamento, dia) impede que se pague duas vezes; guarda o valor que
/// tinha nesse momento.
/// </summary>
public class PaymentOccurrence
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public Guid HouseholdId { get; set; }
    public Guid PaymentId { get; set; }
    public DateOnly DueDate { get; set; }
    public OccurrenceStatus Status { get; set; }
    public int? AmountCents { get; set; }
    public DateOnly? PaidOn { get; set; }
    public Guid? PaidByUserId { get; set; }
    public Guid? RecordedByUserId { get; set; }

    /// <summary>A despesa criada ao pagar, se for dividido.</summary>
    public Guid? ExpenseId { get; set; }

    /// <summary>O pedido que o deu como pago: repeti-lo (a resposta perdeu-se) devolve o mesmo, sem pagar outra vez.</summary>
    public Guid? RequestId { get; set; }

    /// <summary>Entidade e referência Multibanco, cifradas. A limpeza diária apaga-as depois de pago.</summary>
    public string? ProtectedReference { get; set; }

    public DateTimeOffset UpdatedAt { get; set; }
}
