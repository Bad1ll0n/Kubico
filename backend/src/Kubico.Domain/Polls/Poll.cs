using Kubico.Domain.Households;

namespace Kubico.Domain.Polls;

/// <summary>
/// Uma votação rápida da família: uma pergunta e 2 a 10 respostas. Fecha à hora marcada (<see cref="ClosesAt"/>) ou
/// quando quem a criou (ou um adulto) a fecha. A pergunta e as respostas não mudam depois de criadas: um voto vale
/// sempre para o que a pessoa leu.
/// </summary>
public class Poll : IVersioned
{
    public const int MaxQuestion = 200;
    public const int MaxOption = 80;
    public const int MinOptions = 2;
    public const int MaxOptions = 10;

    /// <summary>Votações abertas ao mesmo tempo numa casa.</summary>
    public const int MaxOpen = 20;

    /// <summary>O prazo mais longo que se pode marcar.</summary>
    public const int MaxDays = 30;

    /// <summary>As fechadas guardam-se este tempo.</summary>
    public static readonly TimeSpan KeepFor = TimeSpan.FromDays(180);

    public Guid Id { get; set; } = Guid.NewGuid();
    public Guid Version { get; set; }
    public Guid HouseholdId { get; set; }
    public Guid CreatedByUserId { get; set; }
    public required string Question { get; set; }
    public List<string> Options { get; set; } = [];

    /// <summary>Cada pessoa pode escolher mais do que uma resposta.</summary>
    public bool MultipleChoice { get; set; }

    public DateTimeOffset? ClosesAt { get; set; }

    /// <summary>Quando ficou fechada (à mão, ou pelo servidor depois do prazo, ao avisar do resultado).</summary>
    public DateTimeOffset? ClosedAt { get; set; }

    public DateTimeOffset CreatedAt { get; set; }
    public List<PollVote> Votes { get; set; } = [];

    public bool IsOpen(DateTimeOffset now) => ClosedAt is null && (ClosesAt is null || ClosesAt > now);

    /// <summary>As respostas com mais votos (mais do que uma num empate, nenhuma sem votos) e quantos tiveram.</summary>
    public (IReadOnlyList<string> Options, int Votes) Winners()
    {
        var counts = Options.Select((_, i) => Votes.Count(v => v.Choices.Contains(i))).ToList();
        var best = counts.DefaultIfEmpty().Max();
        return best == 0 ? ([], 0) : ([.. Options.Where((_, i) => counts[i] == best)], best);
    }
}

/// <summary>O voto de uma pessoa (uma linha por pessoa e votação), com as posições das respostas que escolheu.</summary>
public class PollVote
{
    public Guid PollId { get; set; }
    public Guid UserId { get; set; }
    public List<int> Choices { get; set; } = [];
    public DateTimeOffset VotedAt { get; set; }
}
