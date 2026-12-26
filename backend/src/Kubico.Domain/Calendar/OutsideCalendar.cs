namespace Kubico.Domain.Calendar;

/// <summary>
/// Um calendário de fora que a casa segue pelo endereço (.ics): a escola, o clube, o trabalho. É só para ver: não conta
/// para os conflitos, não vai no endereço subscrito nem nas contas ligadas, e não se muda no Kubico.
/// </summary>
public class OutsideCalendar : IVersioned
{
    public const int MaxName = 60;
    public const int MaxUrl = 2000;
    public const int MaxPerHousehold = 10;

    /// <summary>De quanto em quanto tempo se volta a ler.</summary>
    public static readonly TimeSpan Every = TimeSpan.FromHours(3);

    /// <summary>As ocorrências guardam-se desde estes dias atrás até estes dias à frente.</summary>
    public const int DaysBehind = 60;
    public const int DaysAhead = 400;

    public Guid Id { get; set; } = Guid.NewGuid();
    public Guid Version { get; set; }
    public Guid HouseholdId { get; set; }
    public required string Name { get; set; }

    /// <summary>O endereço, cifrado: quem o tem lê o calendário inteiro.</summary>
    public string ProtectedUrl { get; set; } = "";

    /// <summary>De quem são estes compromissos (o horário da Rita); null: da casa toda.</summary>
    public Guid? MemberUserId { get; set; }

    /// <summary>Como nos eventos: a casa toda, só "Ocupado", ou só quem o juntou.</summary>
    public EventVisibility Visibility { get; set; }

    /// <summary>Quem o juntou, quando não é da casa.</summary>
    public Guid? OwnerUserId { get; set; }

    public Guid CreatedByUserId { get; set; }
    public DateTimeOffset CreatedAt { get; set; }
    public DateTimeOffset NextCheckAt { get; set; }

    /// <summary>A última vez que se leu bem.</summary>
    public DateTimeOffset? ReadAt { get; set; }

    /// <summary>Desde quando não se consegue ler; null se está tudo bem.</summary>
    public DateTimeOffset? FailingSince { get; set; }

    public string? ETag { get; set; }
    public string? ContentHash { get; set; }

    /// <summary>Quando se calcularam as ocorrências (a janela anda com os dias).</summary>
    public DateTimeOffset? ExpandedAt { get; set; }

    /// <summary>Eventos que se repetem de uma forma que o Kubico não sabe mostrar: só aparece o primeiro dia.</summary>
    public int Unsupported { get; set; }

    /// <summary>O que esta pessoa vê; <paramref name="viewer"/> a null é um ecrã que toda a casa vê.</summary>
    public bool IsOpenTo(Guid? viewer) => Visibility == EventVisibility.Household || (viewer is not null && OwnerUserId == viewer);
}

/// <summary>Uma ocorrência de um calendário de fora: só o que se mostra.</summary>
public class OutsideEvent
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public Guid CalendarId { get; set; }

    /// <summary>Null: está marcado como privado lá, e mostra-se só como ocupado.</summary>
    public string? Title { get; set; }

    public string? Location { get; set; }
    public DateTimeOffset? StartsAt { get; set; }
    public DateTimeOffset? EndsAt { get; set; }
    public DateOnly? StartDate { get; set; }
    public DateOnly? EndDate { get; set; }
}
