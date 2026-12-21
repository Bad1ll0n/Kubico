using Kubico.Domain.Payments;

namespace Kubico.Domain.Budget;

/// <summary>As categorias das despesas (para o orçamento do mês). Guardam-se pelo nome em <c>Expense.Category</c>.</summary>
public enum SpendingCategory
{
    Other = 0,
    Groceries = 1,
    Home = 2,
    Bills = 3,
    Transport = 4,
    Health = 5,
    Education = 6,
    Leisure = 7,
    Restaurants = 8,
    Clothing = 9,
    Kids = 10,
}

public static class SpendingCategories
{
    /// <summary>O nome em português (traduz-se com o catálogo do servidor).</summary>
    public static string Label(this SpendingCategory category) => category switch
    {
        SpendingCategory.Groceries => "Supermercado",
        SpendingCategory.Home => "Casa",
        SpendingCategory.Bills => "Contas da casa",
        SpendingCategory.Transport => "Transportes",
        SpendingCategory.Health => "Saúde",
        SpendingCategory.Education => "Educação",
        SpendingCategory.Leisure => "Lazer",
        SpendingCategory.Restaurants => "Restaurantes",
        SpendingCategory.Clothing => "Roupa",
        SpendingCategory.Kids => "Crianças",
        _ => "Outros",
    };

    /// <summary>A categoria de uma despesa (as antigas, sem categoria ou com texto livre, contam em "Outros").</summary>
    public static SpendingCategory Of(string? stored) =>
        Enum.TryParse<SpendingCategory>(stored, out var category) && Enum.IsDefined(category) ? category : SpendingCategory.Other;

    /// <summary>A categoria da despesa que um pagamento dividido cria.</summary>
    public static SpendingCategory From(PaymentCategory payment) => payment switch
    {
        PaymentCategory.Health => SpendingCategory.Health,
        PaymentCategory.Education => SpendingCategory.Education,
        PaymentCategory.Transport => SpendingCategory.Transport,
        PaymentCategory.Other => SpendingCategory.Other,
        _ => SpendingCategory.Bills,
    };
}

/// <summary>O limite por mês de uma categoria.</summary>
public class BudgetLimit
{
    public Guid HouseholdId { get; set; }
    public SpendingCategory Category { get; set; }
    public int MonthlyCents { get; set; }
    public DateTimeOffset UpdatedAt { get; set; }
}

/// <summary>Um alerta já dado (80 % ou 100 % de uma categoria num mês): reserva-se para não sair duas vezes.</summary>
public class BudgetAlert
{
    public Guid HouseholdId { get; set; }
    public SpendingCategory Category { get; set; }

    /// <summary>O primeiro dia do mês.</summary>
    public DateOnly Month { get; set; }

    public int Percent { get; set; }
    public DateTimeOffset SentAt { get; set; }
}

/// <summary>
/// Um objetivo de poupança: da família (<see cref="OwnerUserId"/> null: as férias, o carro novo) ou o mealheiro de uma
/// pessoa (normalmente uma criança, com o que poupa da mesada).
/// </summary>
public class SavingsGoal : IVersioned
{
    /// <summary>Tranca o objetivo ao mexer no que está poupado (dois levantamentos ao mesmo tempo não o põem negativo).</summary>
    public Guid Version { get; set; }

    public const int MaxName = 60;

    public Guid Id { get; set; } = Guid.NewGuid();
    public Guid HouseholdId { get; set; }
    public string Name { get; set; } = "";
    public int TargetCents { get; set; }
    public Guid? OwnerUserId { get; set; }
    public DateOnly? Deadline { get; set; }
    public Guid CreatedByUserId { get; set; }
    public DateTimeOffset CreatedAt { get; set; }
    public DateTimeOffset UpdatedAt { get; set; }
}

/// <summary>Um movimento num objetivo: pôr (positivo) ou tirar (negativo). O que está poupado é a soma.</summary>
public class SavingsMovement
{
    public const int MaxNote = 100;

    public Guid Id { get; set; } = Guid.NewGuid();
    public Guid HouseholdId { get; set; }
    public Guid GoalId { get; set; }
    public Guid UserId { get; set; }
    public int AmountCents { get; set; }
    public string? Note { get; set; }
    public DateOnly Date { get; set; }
    public DateTimeOffset CreatedAt { get; set; }
}
