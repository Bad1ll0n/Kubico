namespace Kubico.Domain.School;

/// <summary>A escola de uma pessoa da casa: a turma, os contactos e até quando está de férias.</summary>
public class SchoolCard
{
    public Guid HouseholdId { get; set; }
    public Guid UserId { get; set; }
    public string? School { get; set; }
    public string? ClassName { get; set; }

    /// <summary>O diretor de turma ou o professor, e como falar com ele.</summary>
    public string? Teacher { get; set; }
    public string? TeacherContact { get; set; }
    public string? SchoolPhone { get; set; }
    public string? Notes { get; set; }

    /// <summary>De férias até este dia (inclusive): as aulas não aparecem no Hoje.</summary>
    public DateOnly? PausedUntil { get; set; }

    public DateTimeOffset UpdatedAt { get; set; }
}

/// <summary>Uma aula do horário: um dia da semana, das tantas às tantas (no fuso da casa).</summary>
public class SchoolLesson
{
    public const int MaxSubject = 60;
    public const int MaxRoom = 40;

    /// <summary>Aulas por semana, no máximo.</summary>
    public const int MaxPerWeek = 80;

    public Guid HouseholdId { get; set; }
    public Guid UserId { get; set; }
    public DayOfWeek Day { get; set; }
    public TimeOnly StartTime { get; set; }
    public TimeOnly EndTime { get; set; }
    public string Subject { get; set; } = "";
    public string? Room { get; set; }
}

public enum SchoolWorkKind
{
    Homework = 0,
    Test,

    /// <summary>Algo a levar (material, autorização assinada…).</summary>
    Bring,
}

/// <summary>Um trabalho de casa, um teste ou algo a levar, com o dia para que é.</summary>
public class SchoolWork
{
    public const int MaxTitle = 200;
    public const int MaxNotes = 1000;
    public const int MaxResult = 20;

    /// <summary>Durante quantos dias se guarda depois do dia.</summary>
    public const int KeepDays = 400;

    public Guid Id { get; set; } = Guid.NewGuid();
    public Guid HouseholdId { get; set; }

    /// <summary>De quem é.</summary>
    public Guid UserId { get; set; }

    public SchoolWorkKind Kind { get; set; }
    public string? Subject { get; set; }
    public string Title { get; set; } = "";
    public DateOnly DueDate { get; set; }
    public string? Notes { get; set; }

    /// <summary>A nota, num teste.</summary>
    public string? Result { get; set; }

    /// <summary>Quando ficou feito (nos testes, estudado).</summary>
    public DateTimeOffset? DoneAt { get; set; }

    public Guid CreatedByUserId { get; set; }
    public DateTimeOffset CreatedAt { get; set; }
    public DateTimeOffset UpdatedAt { get; set; }

    /// <summary>"Matemática: ficha 3", o que se lê num aviso.</summary>
    public string Label => Subject is null ? Title : $"{Subject}: {Title}";
}
