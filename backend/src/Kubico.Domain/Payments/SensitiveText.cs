using System.Text.RegularExpressions;

namespace Kubico.Domain.Payments;

/// <summary>
/// O que não se guarda nos textos dos pagamentos: números de conta (IBAN), cartões e credenciais. Quem chama recusa sem
/// repetir o valor, nem no erro nem nos registos.
/// </summary>
public static partial class SensitiveText
{
    public static bool IsIn(string? text) =>
        !string.IsNullOrWhiteSpace(text)
        && (Iban().Matches(text.ToUpperInvariant()).Any(m => IsIban(m.Value))
            || Card().Matches(text).Any(m => IsCard(m.Value))
            || Credential().IsMatch(text));

    /// <summary>Um IBAN certo dá resto 1 na divisão por 97 (ISO 13616).</summary>
    private static bool IsIban(string candidate)
    {
        var compact = string.Concat(candidate.Where(char.IsAsciiLetterOrDigit));
        // O que vem a seguir ao IBAN pode ter sido apanhado com ele: experimentam-se os comprimentos possíveis.
        for (var length = Math.Min(34, compact.Length); length >= 15; length--)
        {
            var rest = 0;
            foreach (var c in compact[4..length] + compact[..4])
            {
                rest = char.IsAsciiDigit(c) ? (rest * 10 + (c - '0')) % 97 : (rest * 100 + (c - 'A' + 10)) % 97;
            }

            if (rest == 1)
            {
                return true;
            }
        }

        return false;
    }

    /// <summary>13 a 19 algarismos que passam a verificação de Luhn.</summary>
    private static bool IsCard(string candidate)
    {
        var digits = candidate.Where(char.IsAsciiDigit).Select(c => c - '0').Reverse().ToList();
        return digits.Count is >= 13 and <= 19 && digits.Distinct().Count() > 1
            && digits.Select((d, i) => i % 2 == 0 ? d : d * 2 > 9 ? d * 2 - 9 : d * 2).Sum() % 10 == 0;
    }

    [GeneratedRegex(@"\b[A-Z]{2}\d{2}(?:[ \-.]?[A-Z0-9]){11,40}")]
    private static partial Regex Iban();

    [GeneratedRegex(@"(?<!\d)\d(?:[ \-]?\d){12,18}(?!\d)")]
    private static partial Regex Card();

    [GeneratedRegex(@"\b(?:pin|cvv|cvc|password|palavra-passe|palavra passe|senha)\b\s*(?:[:=]|é|e|is)?\s*\S*\d", RegexOptions.IgnoreCase)]
    private static partial Regex Credential();
}
