namespace Kubico.Domain.Health;

/// <summary>
/// A ficha de saúde de uma pessoa numa casa (alergias, médico, contacto de emergência…). Os dados vão cifrados com o
/// Data Protection em <see cref="ProtectedData"/> (JSON), porque são dados de saúde.
/// </summary>
public class HealthProfile
{
    public Guid HouseholdId { get; set; }
    public Guid UserId { get; set; }

    /// <summary>A ficha em JSON, cifrada.</summary>
    public string ProtectedData { get; set; } = "";

    /// <summary>Se os outros adultos da casa também a veem (as crianças e quem as gere veem-se sempre).</summary>
    public bool SharedWithAdults { get; set; }

    public DateTimeOffset UpdatedAt { get; set; }
}

/// <summary>Um medicamento que alguém toma, às horas indicadas, entre duas datas.</summary>
public class Medication
{
    public const int MaxName = 80;
    public const int MaxDose = 80;
    public const int MaxNotes = 500;
    public const int MaxTimes = 6;

    public Guid Id { get; set; } = Guid.NewGuid();
    public Guid HouseholdId { get; set; }

    /// <summary>Quem o toma.</summary>
    public Guid UserId { get; set; }

    public string Name { get; set; } = "";
    public string? Dose { get; set; }

    /// <summary>As horas do dia, por ordem, como "08:00,20:00" (no fuso da casa).</summary>
    public string Times { get; set; } = "";

    public DateOnly StartDate { get; set; }

    /// <summary>O último dia (inclusive); null enquanto durar.</summary>
    public DateOnly? EndDate { get; set; }

    public string? Notes { get; set; }
    public DateTimeOffset CreatedAt { get; set; }
    public DateTimeOffset UpdatedAt { get; set; }

    public IReadOnlyList<TimeOnly> TimesOfDay => Times.Split(',', StringSplitOptions.RemoveEmptyEntries)
        .Select(t => TimeOnly.ParseExact(t, "HH:mm", System.Globalization.CultureInfo.InvariantCulture))
        .ToList();

    public bool IsActiveOn(DateOnly day) => StartDate <= day && (EndDate is null || day <= EndDate);
}

/// <summary>Uma toma feita ("já tomou?"): uma por medicamento, dia e hora.</summary>
public class MedicationDose
{
    public Guid MedicationId { get; set; }
    public DateOnly Date { get; set; }
    public TimeOnly Time { get; set; }
    public DateTimeOffset TakenAt { get; set; }

    /// <summary>Quem marcou (a própria pessoa ou um adulto).</summary>
    public Guid TakenByUserId { get; set; }
}
