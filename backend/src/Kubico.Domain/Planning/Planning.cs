using Kubico.Domain.Households;

namespace Kubico.Domain.Planning;

/// <summary>Os assuntos da casa que alguém pode ter por inteiro. <see cref="Other"/> são os que a família escreve.</summary>
public enum ResponsibilityTopic
{
    /// <summary>Horários, testes e o que é preciso levar.</summary>
    School,

    /// <summary>Consultas e medicamentos das crianças.</summary>
    Health,

    /// <summary>Contas, mesadas e IRS.</summary>
    Bills,

    /// <summary>Refeições e compras.</summary>
    Food,

    /// <summary>Equipamentos, manutenções, garantias e documentos.</summary>
    Home,

    /// <summary>Inspeção, IUC e revisões.</summary>
    Car,
    Pets,
    Other,
}

/// <summary>
/// Quem trata de um assunto da casa: pensar nele, combinar e fazer (ou pedir). Os avisos desse assunto vão só para essa
/// pessoa. Os assuntos fixos têm no máximo uma linha por casa; sem linha, ninguém ficou com ele.
/// </summary>
public class Responsibility : IVersioned
{
    public const int MaxTitle = 60;

    /// <summary>Quantos assuntos próprios (<see cref="ResponsibilityTopic.Other"/>) uma casa pode ter.</summary>
    public const int MaxOther = 30;

    public Guid Id { get; set; } = Guid.NewGuid();
    public Guid Version { get; set; }
    public Guid HouseholdId { get; set; }
    public ResponsibilityTopic Topic { get; set; }

    /// <summary>O nome, só nos assuntos que a família escreveu.</summary>
    public string? Title { get; set; }

    public Guid? UserId { get; set; }
    public DateTimeOffset CreatedAt { get; set; }
    public DateTimeOffset UpdatedAt { get; set; }
}

/// <summary>A reunião da semana, uma por casa e por semana: fica o que se combinou, para ver na seguinte.</summary>
public class WeeklyMeeting
{
    public const int MaxNotes = 1000;

    /// <summary>Guardam-se este tempo.</summary>
    public static readonly TimeSpan KeepFor = TimeSpan.FromDays(400);

    public Guid Id { get; set; } = Guid.NewGuid();
    public Guid HouseholdId { get; set; }

    /// <summary>A segunda-feira da semana que se preparou.</summary>
    public DateOnly WeekOf { get; set; }

    public string? Notes { get; set; }
    public Guid? FinishedByUserId { get; set; }
    public DateTimeOffset FinishedAt { get; set; }

    /// <summary>De sexta a domingo prepara-se a semana seguinte; nos outros dias, a que está a decorrer.</summary>
    public static DateOnly WeekFor(DateOnly day)
    {
        var monday = day.AddDays(-(((int)day.DayOfWeek + 6) % 7));
        return day.DayOfWeek is DayOfWeek.Friday or DayOfWeek.Saturday or DayOfWeek.Sunday ? monday.AddDays(7) : monday;
    }
}
