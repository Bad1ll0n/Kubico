namespace Kubico.Domain.Pets;

public enum PetSpecies
{
    Dog = 0,
    Cat = 1,
    Rabbit = 2,
    Bird = 3,
    Fish = 4,
    Other = 5,
}

public enum PetCareKind
{
    Vaccine = 0,
    Deworming = 1,
    Vet = 2,
    Medicine = 3,
    Grooming = 4,

    /// <summary>Comprar ração.</summary>
    Food = 5,
    Weight = 6,
    Other = 7,
}

public enum PetCareUnit
{
    Day = 0,
    Week = 1,
    Month = 2,
    Year = 3,
}

/// <summary>Um animal da casa, com os dados que se pedem no veterinário.</summary>
public class Pet
{
    public const int MaxName = 60;
    public const int MaxMealsPerDay = 6;

    /// <summary>Animais por casa, no máximo.</summary>
    public const int MaxPerHousehold = 30;

    public Guid Id { get; set; } = Guid.NewGuid();
    public Guid HouseholdId { get; set; }
    public string Name { get; set; } = "";
    public PetSpecies Species { get; set; }
    public string? Breed { get; set; }
    public DateOnly? BirthDate { get; set; }
    public string? Chip { get; set; }
    public string? VetName { get; set; }
    public string? VetPhone { get; set; }

    /// <summary>A ração e a quantidade ("80 g de manhã e à noite").</summary>
    public string? Food { get; set; }
    public string? Notes { get; set; }

    /// <summary>Quantas vezes come por dia; com 0 não se marca se já comeu.</summary>
    public int MealsPerDay { get; set; }

    public Guid CreatedByUserId { get; set; }
    public DateTimeOffset CreatedAt { get; set; }
    public DateTimeOffset UpdatedAt { get; set; }
}

/// <summary>Um cuidado com data (vacina, desparasitação, consulta, ração…), que pode repetir-se.</summary>
public class PetCare : IVersioned
{
    public const int MaxTitle = 100;
    public const int MaxPerPet = 50;

    public Guid Id { get; set; } = Guid.NewGuid();
    public Guid PetId { get; set; }
    public Guid HouseholdId { get; set; }
    public PetCareKind Kind { get; set; }
    public string Title { get; set; } = "";

    /// <summary>Quando é a próxima vez.</summary>
    public DateOnly NextDate { get; set; }

    /// <summary>De quanto em quanto tempo (null: só uma vez).</summary>
    public int? Every { get; set; }
    public PetCareUnit Unit { get; set; } = PetCareUnit.Month;

    /// <summary>Feito e sem repetição: já não se mostra nem se lembra.</summary>
    public bool IsFinished { get; set; }

    /// <summary>O último registo feito por este cuidado: apagá-lo repõe a data anterior.</summary>
    public Guid? LastRecordId { get; set; }

    public DateTimeOffset UpdatedAt { get; set; }
    public Guid Version { get; set; }

    /// <summary>Feito em <paramref name="on"/>: a próxima conta-se a partir desse dia (como nas vacinas).</summary>
    public void Complete(DateOnly on)
    {
        if (Every is not { } every)
        {
            IsFinished = true;
            return;
        }

        NextDate = Unit switch
        {
            PetCareUnit.Day => on.AddDays(every),
            PetCareUnit.Week => on.AddDays(7 * every),
            PetCareUnit.Month => on.AddMonths(every),
            _ => on.AddYears(every),
        };
    }
}

/// <summary>O que já se fez: a vacina que levou, a consulta, o peso.</summary>
public class PetRecord
{
    public const int MaxNotes = 1000;

    public Guid Id { get; set; } = Guid.NewGuid();
    public Guid PetId { get; set; }
    public Guid HouseholdId { get; set; }

    /// <summary>O cuidado que se marcou como feito (null: registado à parte).</summary>
    public Guid? CareId { get; set; }

    /// <summary>A data que o cuidado tinha antes, para se poder desfazer.</summary>
    public DateOnly? PreviousDate { get; set; }

    public PetCareKind Kind { get; set; }
    public string Title { get; set; } = "";
    public DateOnly Date { get; set; }
    public int? WeightGrams { get; set; }
    public string? Notes { get; set; }
    public Guid CreatedByUserId { get; set; }
    public DateTimeOffset CreatedAt { get; set; }
}

/// <summary>Já comeu: uma linha por animal, dia e refeição (a primeira, a segunda…).</summary>
public class PetMeal
{
    /// <summary>Só interessa no dia; guarda-se este tempo.</summary>
    public const int KeepDays = 30;

    public Guid PetId { get; set; }
    public DateOnly Date { get; set; }
    public int Number { get; set; }
    public Guid HouseholdId { get; set; }
    public Guid UserId { get; set; }
    public DateTimeOffset At { get; set; }
}
