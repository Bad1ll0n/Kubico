namespace Kubico.Domain.Households;

/// <summary>Onde se chegou: os sítios de todos os dias, ou outro com um nome.</summary>
public enum CheckInPlace
{
    Home = 0,
    School = 1,
    Work = 2,
    Other = 3,
}

/// <summary>
/// "Cheguei bem": um toque diz à casa que a pessoa chegou a um sítio. Não há localização nem seguimento: é a própria
/// pessoa que avisa. Guarda-se 30 dias (a app só mostra os de hoje).
/// </summary>
public class CheckIn
{
    public const int MaxLabel = 60;
    public const int MaxPerDay = 30;
    public static readonly TimeSpan KeepFor = TimeSpan.FromDays(30);

    public Guid Id { get; set; } = Guid.NewGuid();
    public Guid HouseholdId { get; set; }
    public Guid UserId { get; set; }
    public CheckInPlace Place { get; set; }

    /// <summary>O nome do sítio quando é <see cref="CheckInPlace.Other"/> ("Natação", "Casa da avó").</summary>
    public string? Label { get; set; }

    public DateTimeOffset CreatedAt { get; set; }
}
