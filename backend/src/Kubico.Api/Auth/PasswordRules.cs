namespace Kubico.Api.Auth;

/// <summary>
/// Palavras-passe que se adivinham à primeira: as mais usadas (também com números ou símbolos à volta), repetições,
/// seguidas do teclado e o próprio email ou nome. Não se pedem maiúsculas nem símbolos: só tornam a palavra-passe mais
/// difícil de decorar, não de adivinhar. Vale ao criar a conta e ao mudar a palavra-passe; quem já tem uma entra na mesma.
/// </summary>
public static class PasswordRules
{
    public const string TooEasy = "Essa palavra-passe é fácil de adivinhar. Junta três ou quatro palavras à tua escolha.";

    private static readonly HashSet<string> Common = new(StringComparer.Ordinal)
    {
        // As mais usadas em Portugal e no mundo, sem os números e símbolos do princípio e do fim.
        "password", "passw0rd", "p@ssw0rd", "p@ssword", "pa$$word", "palavrapasse", "palavra-passe", "palavra passe", "senha",
        "minhasenha", "segredo", "secret", "admin", "administrador", "administrator", "root", "user", "utilizador", "guest", "convidado",
        "teste", "test", "testing", "changeme", "mudar", "welcome", "bemvindo", "letmein", "login", "entrar", "master", "default",
        "qwerty", "qwertyuiop", "qwertz", "azerty", "asdfgh", "asdfghjkl", "zxcvbn", "zxcvbnm", "qazwsx", "qazwsxedc", "1q2w3e4r",
        "1q2w3e4r5t", "1qaz2wsx", "q1w2e3r4", "q1w2e3r4t5", "abcdef", "abc", "abcd", "iloveyou", "amote", "amo-te", "teamo", "amor",
        "amorzinho", "love", "princesa", "princess", "sunshine", "monkey", "dragon", "football", "futebol", "baseball", "superman",
        "batman", "pokemon", "starwars", "shadow", "michael", "jordan", "jessica", "ashley", "benfica", "slbenfica", "sporting", "sportingcp",
        "fcporto", "porto", "portugal", "lisboa", "braga", "coimbra", "cristiano", "ronaldo", "cristianoronaldo", "familia", "família", "family",
        "minhafamilia", "acasa", "casa", "minhacasa", "kubico", "carlos", "maria", "joao", "joão", "ana", "pedro", "antonio", "antónio",
        "manuel", "jose", "josé", "miguel", "francisco", "beatriz", "mariana", "carolina", "catarina", "daniel", "rodrigo", "goncalo",
        "gonçalo", "computador", "computer", "internet", "samsung", "iphone", "google", "facebook", "instagram", "whatever", "trustno",
        "freedom", "hello", "ola", "olaola", "bomdia", "obrigado", "natal", "verao", "verão", "inverno", "chocolate", "caralho", "fuckyou",
    };

    private static readonly string[] Runs = ["01234567890123456789", "98765432109876543210", "abcdefghijklmnopqrstuvwxyz", "qwertyuiopasdfghjklzxcvbnm"];

    public static bool IsTooEasy(string password, string? email, string? name)
    {
        var plain = password.Trim().ToLowerInvariant();
        var core = plain.Trim([.. "0123456789!?.,;:-_*#@$%&/+= "]);
        return plain.Distinct().Count() < 4
            || Runs.Any(r => r.Contains(plain, StringComparison.Ordinal))
            || Common.Contains(plain)
            || (core.Length > 0 && Common.Contains(core))
            || Same(core, plain, email?.Split('@')[0])
            || Same(core, plain, email)
            || Same(core, plain, name);
    }

    /// <summary>Null se serve; senão, a resposta com a explicação no campo <paramref name="field"/>.</summary>
    public static IResult? Check(string password, string? email, string? name, string field) =>
        IsTooEasy(password, email, name)
            ? Results.ValidationProblem(new Dictionary<string, string[]> { [field] = [TooEasy] })
            : null;

    private static bool Same(string core, string plain, string? own)
    {
        var other = own?.Trim().ToLowerInvariant();
        return !string.IsNullOrEmpty(other)
            && (plain == other || (core.Length > 2 && (core == other || core == other.Replace(" ", "", StringComparison.Ordinal))));
    }
}
