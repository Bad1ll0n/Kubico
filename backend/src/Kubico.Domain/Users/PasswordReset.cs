namespace Kubico.Domain.Users;

/// <summary>
/// Um pedido para escolher uma palavra-passe nova ("Esqueci-me da palavra-passe"): o código vai por email e aqui fica
/// só o hash. Serve uma vez, durante <see cref="Lifetime"/>, e com no máximo <see cref="MaxAttempts"/> tentativas.
/// </summary>
public class PasswordReset
{
    public static readonly TimeSpan Lifetime = TimeSpan.FromMinutes(30);
    public const int MaxAttempts = 5;

    /// <summary>Quantos códigos se podem pedir por hora para a mesma conta (cada um é um email).</summary>
    public const int PerHour = 3;

    public Guid Id { get; set; } = Guid.NewGuid();
    public Guid UserId { get; set; }
    public User User { get; set; } = null!;

    /// <summary>SHA-256 do id e do código, em hexadecimal.</summary>
    public required string CodeHash { get; set; }

    public DateTimeOffset CreatedAt { get; set; }
    public DateTimeOffset ExpiresAt { get; set; }

    /// <summary>Tentativas feitas com este código (reservadas antes de comparar).</summary>
    public int Attempts { get; set; }

    public DateTimeOffset? UsedAt { get; set; }
}
