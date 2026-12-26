namespace Kubico.Domain.Assistant;

/// <summary>
/// Os outros dois contadores do assistente num dia (UTC), além do da casa (<see cref="AssistantUsage"/>): o de cada
/// pessoa (criar casas novas não dá mais pedidos) e o do servidor todo (um teto para a conta da API). Não estão presos
/// à casa, para apagá-la não os repor.
/// </summary>
public class AssistantBudget
{
    public const string Server = "server";

    public static string User(Guid userId) => $"user:{userId:N}";

    public required string Scope { get; set; }
    public DateOnly Day { get; set; }
    public int Count { get; set; }
}
