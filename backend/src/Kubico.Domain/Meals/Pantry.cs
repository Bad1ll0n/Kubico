using System.Globalization;
using System.Text;

namespace Kubico.Domain.Meals;

public enum PantryPlace
{
    Fridge,
    Freezer,
    Cupboard,
}

/// <summary>Uma coisa que há em casa. Só o nome é preciso: a quantidade é em texto livre e a validade é opcional.</summary>
public class PantryItem
{
    public const int MaxPerHousehold = 500;

    public Guid Id { get; set; } = Guid.NewGuid();
    public Guid HouseholdId { get; set; }
    public required string Name { get; set; }
    public string? Quantity { get; set; }

    /// <summary>A secção da loja, para voltar à lista de compras no sítio certo.</summary>
    public string? Category { get; set; }
    public PantryPlace Place { get; set; }
    public DateOnly? ExpiresOn { get; set; }

    /// <summary>Está a acabar: ainda há, mas é preciso comprar.</summary>
    public bool IsLow { get; set; }

    /// <summary>Null quando quem a pôs apagou a conta.</summary>
    public Guid? AddedByUserId { get; set; }
    public DateTimeOffset CreatedAt { get; set; }
    public DateTimeOffset UpdatedAt { get; set; }
}

/// <summary>Uma receita que gasta o que está a passar do prazo: o que gasta e o que falta comprar.</summary>
public sealed record RecipeIdea(Recipe Recipe, IReadOnlyList<string> Uses, IReadOnlyList<string> Missing);

/// <summary>As contas da despensa: o que se gasta primeiro e o que se pode cozinhar com isso.</summary>
public static class PantryMath
{
    /// <summary>O que acaba o prazo nestes dias entra nas ideias de receitas.</summary>
    public const int UseSoonDays = 5;
    public const int MaxIdeas = 5;

    private static readonly HashSet<string> Small = ["de", "do", "da", "dos", "das", "com", "sem", "em", "a", "o", "e", "para", "of", "the"];

    /// <summary>
    /// As palavras que contam num nome, sem acentos nem plurais: "Ovos" = "ovo", "Limões" = "limão".
    /// </summary>
    public static string[] Words(string name)
    {
        var folded = new StringBuilder();
        foreach (var c in name.Trim().ToLowerInvariant().Normalize(NormalizationForm.FormD))
        {
            if (CharUnicodeInfo.GetUnicodeCategory(c) != UnicodeCategory.NonSpacingMark)
            {
                folded.Append(char.IsLetterOrDigit(c) ? c : ' ');
            }
        }

        return [.. folded.ToString().Split(' ', StringSplitOptions.RemoveEmptyEntries).Where(w => !Small.Contains(w)).Select(Singular).Distinct()];
    }

    private static string Singular(string word) =>
        word.Length > 4 && word.EndsWith("oes", StringComparison.Ordinal) ? word[..^3] + "ao"
        : word.Length > 3 && word.EndsWith('s') ? word[..^1]
        : word;

    /// <summary>
    /// Se é a mesma coisa: começam pela mesma palavra e um dos nomes tem as palavras todas do outro ("Leite" e "Leite
    /// meio-gordo", mas não "Arroz" e "Vinagre de arroz").
    /// </summary>
    public static bool Same(string[] a, string[] b) =>
        a.Length > 0 && b.Length > 0 && a[0] == b[0] && (a.All(b.Contains) || b.All(a.Contains));

    /// <summary>
    /// As receitas que gastam o que acaba o prazo nos próximos dias, primeiro as que gastam mais e a que falta menos. O
    /// que já passou do prazo não se sugere.
    /// </summary>
    public static IReadOnlyList<RecipeIdea> Ideas(IEnumerable<Recipe> recipes, IReadOnlyCollection<PantryItem> pantry, DateOnly today)
    {
        var good = pantry.Where(i => i.ExpiresOn is null || i.ExpiresOn >= today).Select(i => (Item: i, Words: Words(i.Name))).ToList();
        var soon = good.Where(i => i.Item.ExpiresOn <= today.AddDays(UseSoonDays)).ToList();
        if (soon.Count == 0)
        {
            return [];
        }

        return [.. recipes
            .Select(r =>
            {
                var ingredients = r.Ingredients.Select(i => (i.Name, Words: Words(i.Name))).ToList();
                return new RecipeIdea(
                    r,
                    [.. soon.Where(s => ingredients.Any(i => Same(i.Words, s.Words))).OrderBy(s => s.Item.ExpiresOn).Select(s => s.Item.Name).Distinct()],
                    [.. ingredients.Where(i => !good.Any(g => Same(i.Words, g.Words))).Select(i => i.Name).Distinct()]);
            })
            .Where(i => i.Uses.Count > 0)
            .OrderByDescending(i => i.Uses.Count).ThenBy(i => i.Missing.Count).ThenBy(i => i.Recipe.Title, StringComparer.CurrentCultureIgnoreCase)
            .Take(MaxIdeas)];
    }
}
