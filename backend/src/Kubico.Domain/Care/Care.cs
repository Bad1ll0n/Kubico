using Kubico.Domain.Households;

namespace Kubico.Domain.Care;

/// <summary>
/// Alguém fica com as crianças (a avó, a ama) de uma hora a outra. Essa pessoa vê a folha com o que é preciso saber,
/// incluindo a saúde dessas crianças, só desde a véspera (<see cref="OpensBefore"/>) até ao fim.
/// </summary>
public class CareStay : IVersioned
{
    public const int MaxName = 60;
    public const int MaxNotes = 1000;
    public const int MaxDays = 31;

    /// <summary>Quantas podem estar marcadas ao mesmo tempo numa casa.</summary>
    public const int MaxUpcoming = 50;

    public static readonly TimeSpan OpensBefore = TimeSpan.FromDays(1);

    /// <summary>Guardam-se este tempo depois de acabarem.</summary>
    public static readonly TimeSpan KeepFor = TimeSpan.FromDays(30);

    public Guid Id { get; set; } = Guid.NewGuid();
    public Guid Version { get; set; }
    public Guid HouseholdId { get; set; }

    /// <summary>Quem fica, se estiver na casa (membro ou convidado); null se só se sabe o nome.</summary>
    public Guid? CaregiverUserId { get; set; }

    public string CaregiverName { get; set; } = "";
    public DateTimeOffset StartsAt { get; set; }
    public DateTimeOffset EndsAt { get; set; }
    public List<Guid> ChildIds { get; set; } = [];

    /// <summary>O que há de especial desta vez, cifrado.</summary>
    public string? ProtectedNotes { get; set; }

    public Guid? CreatedByUserId { get; set; }
    public DateTimeOffset CreatedAt { get; set; }
    public DateTimeOffset UpdatedAt { get; set; }

    /// <summary>Se quem fica já pode ver a folha, e ainda pode.</summary>
    public bool IsOpen(DateTimeOffset now) => StartsAt - OpensBefore <= now && now < EndsAt;
}

/// <summary>
/// O que quem fica com as crianças precisa de saber e que não está noutro sítio: a morada, os telefones, as regras da
/// casa e o que cada criança gosta. Uma por casa, cifrada (pode ter o código do alarme).
/// </summary>
public class CareInfo
{
    public Guid HouseholdId { get; set; }
    public string ProtectedData { get; set; } = "";
    public DateTimeOffset UpdatedAt { get; set; }
}
