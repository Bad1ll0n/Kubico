namespace Kubico.Domain.Shopping;

/// <summary>Uma lista guardada pela casa para voltar a usar ("Mala da praia", "Compras do mês").</summary>
public class ListTemplate
{
    public const int MaxName = 100;
    public const int MaxItems = 200;

    /// <summary>Modelos por casa, no máximo.</summary>
    public const int MaxPerHousehold = 50;

    public Guid Id { get; set; } = Guid.NewGuid();
    public Guid HouseholdId { get; set; }
    public string Name { get; set; } = "";

    /// <summary>Os artigos, pela ordem em que aparecem.</summary>
    public List<ListTemplateItem> Items { get; set; } = [];

    public Guid CreatedByUserId { get; set; }
    public DateTimeOffset CreatedAt { get; set; }
}

public class ListTemplateItem
{
    public string Name { get; set; } = "";
    public string? Quantity { get; set; }
    public string? Category { get; set; }
}
