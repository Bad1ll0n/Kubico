using System.Globalization;
using System.Text;

namespace Kubico.Api.Common;

/// <summary>Procurar e comparar textos como as pessoas os escrevem: sem maiúsculas nem acentos ("Pão" = "pao").</summary>
public static class TextSearch
{
    private static readonly char[] Separators = [' ', ',', '.', ';', ':', '-', '/', '(', ')', '«', '»', '"', '\n', '\r', '\t'];

    public static string Fold(string text)
    {
        var builder = new StringBuilder(text.Length);
        foreach (var c in text.Trim().Normalize(NormalizationForm.FormD))
        {
            if (CharUnicodeInfo.GetUnicodeCategory(c) != UnicodeCategory.NonSpacingMark)
            {
                builder.Append(char.ToLowerInvariant(c));
            }
        }

        return builder.ToString();
    }

    /// <summary>As palavras do que se procura, sem repetir.</summary>
    public static string[] Words(string text) =>
        [.. Fold(text).Split(Separators, StringSplitOptions.RemoveEmptyEntries).Distinct().Take(8)];

    /// <summary>
    /// Quão bem isto responde ao que se procura; null se faltar alguma palavra. Cada uma tem de aparecer no título ou no
    /// resto; conta mais no início do título, depois no início de uma palavra dele, depois no meio e só então no resto.
    /// </summary>
    public static int? Score(string[] words, string title, params string?[] rest)
    {
        if (words.Length == 0)
        {
            return null;
        }

        var name = Fold(title);
        string? other = null;
        var score = 0;
        foreach (var word in words)
        {
            var at = name.IndexOf(word, StringComparison.Ordinal);
            if (at == 0)
            {
                score += 4;
            }
            else if (at > 0)
            {
                score += Separators.Any(s => name.Contains(s + word, StringComparison.Ordinal)) ? 3 : 2;
            }
            else if ((other ??= Fold(string.Join('\n', rest.Where(r => r is not null)))).Contains(word, StringComparison.Ordinal))
            {
                score += 1;
            }
            else
            {
                return null;
            }
        }

        return score;
    }
}
