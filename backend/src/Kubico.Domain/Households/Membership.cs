using Kubico.Domain.Users;

namespace Kubico.Domain.Households;

public class Membership : IVersioned
{
    public Guid Id { get; set; } = Guid.NewGuid();

    /// <summary>
    /// Muda em cada gravação. Serve também de cadeado do saldo de pontos deste membro nesta casa: quem gasta ou tira
    /// pontos (pedir uma recompensa, desfazer ou não aceitar uma tarefa) grava-a, e dois pedidos em simultâneo não
    /// passam os dois.
    /// </summary>
    public Guid Version { get; set; }
    public Guid HouseholdId { get; set; }
    public Household Household { get; set; } = null!;
    public Guid UserId { get; set; }
    public User User { get; set; } = null!;
    public HouseholdRole Role { get; set; }

    /// <summary>Cor do membro em hexadecimal (#RRGGBB), usada no calendário, tarefas, etc.</summary>
    public string Color { get; set; } = "#2F64A8";
    public DateTimeOffset JoinedAt { get; set; }

    /// <summary>
    /// Até quando está na casa (só convidados: a avó que fica duas semanas). Passada a hora, o <c>HouseholdAccess</c> já
    /// não a deixa ver nada e o <c>ReminderService</c> tira-a. Null: sem fim.
    /// </summary>
    public DateTimeOffset? AccessUntil { get; set; }

    /// <summary>
    /// Segredo do endereço pessoal para subscrever o calendário da casa (Google, Outlook, Apple). Null = sem endereço.
    /// </summary>
    public string? CalendarFeedToken { get; set; }

    /// <summary>Se o endereço subscrito leva também os eventos que são só desta pessoa (por omissão, não).</summary>
    public bool CalendarFeedIncludesPrivate { get; set; }
}
