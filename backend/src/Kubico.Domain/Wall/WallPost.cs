namespace Kubico.Domain.Wall;

/// <summary>
/// Uma mensagem no mural da família: texto, uma fotografia, ou os dois. Quem gere a casa (administrador e adultos)
/// pode fixá-la no topo como aviso para todos.
/// </summary>
public class WallPost
{
    public const int MaxText = 1000;

    /// <summary>Fotografias por pessoa e por casa nas últimas 24 horas (o mural não é um álbum sem fundo).</summary>
    public const int MaxPhotosPerDay = 20;

    public Guid Id { get; set; } = Guid.NewGuid();
    public Guid HouseholdId { get; set; }
    public Guid AuthorUserId { get; set; }
    public string? Text { get; set; }
    public bool HasPhoto { get; set; }
    public bool IsPinned { get; set; }
    public DateTimeOffset CreatedAt { get; set; }
    public DateTimeOffset UpdatedAt { get; set; }
    public List<WallReaction> Reactions { get; set; } = [];
}

/// <summary>A fotografia de uma mensagem, à parte (as listas não a carregam).</summary>
public class WallPhoto
{
    public Guid PostId { get; set; }
    public required string ContentType { get; set; }
    public required byte[] Data { get; set; }
}

/// <summary>A reação de uma pessoa a uma mensagem (uma por pessoa, de uma lista fixa de emojis).</summary>
public class WallReaction
{
    public static readonly IReadOnlyList<string> Allowed = ["❤️", "👍", "😂", "😮", "🎉", "🙏"];

    public Guid PostId { get; set; }
    public Guid UserId { get; set; }
    public required string Emoji { get; set; }
    public DateTimeOffset CreatedAt { get; set; }
}
