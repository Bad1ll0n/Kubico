namespace Kubico.Domain.Households;

/// <summary>As áreas da app cujo acesso se escolhe por papel.</summary>
public enum HouseholdModule
{
    Shopping = 0,
    Chores = 1,
    Calendar = 2,
    Rewards = 3,
    Meals = 4,
    Expenses = 5,
    Home = 6,
}

/// <summary>
/// O que um papel pode fazer numa área, do menos para o mais: não a vê; só vê; usa (adiciona e marca artigos,
/// conclui as suas tarefas, pede recompensas); gere tudo (cria, altera, apaga e aprova).
/// </summary>
public enum ModuleAccess
{
    None = 0,
    View = 1,
    Participate = 2,
    Manage = 3,
}

/// <summary>Uma escolha do administrador: o acesso de um papel a uma área. O que não está escolhido usa o habitual.</summary>
public class HouseholdPermission
{
    public Guid HouseholdId { get; set; }
    public HouseholdRole Role { get; set; }
    public HouseholdModule Module { get; set; }
    public ModuleAccess Access { get; set; }
}

public static class ModulePermissions
{
    public static readonly HouseholdModule[] Modules = Enum.GetValues<HouseholdModule>();

    /// <summary>Os papéis cujo acesso se escolhe (o administrador tem sempre tudo).</summary>
    public static readonly HouseholdRole[] ConfigurableRoles = [HouseholdRole.Adult, HouseholdRole.Child, HouseholdRole.Guest];

    /// <summary>
    /// O habitual: adultos gerem tudo; crianças e convidados usam (no calendário, as crianças marcam as suas coisas e os
    /// convidados só veem). As despesas não aparecem às crianças nem aos convidados (a ama não tem de ver as contas da
    /// casa); o administrador pode abri-las, por exemplo numa casa partilhada.
    /// </summary>
    public static ModuleAccess Default(HouseholdRole role, HouseholdModule module) => (role, module) switch
    {
        (HouseholdRole.Admin or HouseholdRole.Adult, _) => ModuleAccess.Manage,
        (HouseholdRole.Child or HouseholdRole.Guest, HouseholdModule.Expenses) => ModuleAccess.None,
        (HouseholdRole.Guest, HouseholdModule.Calendar) => ModuleAccess.View,
        _ => ModuleAccess.Participate,
    };

    public static ModuleAccess Resolve(HouseholdRole role, HouseholdModule module, IEnumerable<HouseholdPermission> chosen) =>
        role == HouseholdRole.Admin
            ? ModuleAccess.Manage
            : chosen.FirstOrDefault(p => p.Role == role && p.Module == module)?.Access ?? Default(role, module);

    /// <summary>O acesso de um papel a todas as áreas.</summary>
    public static Dictionary<HouseholdModule, ModuleAccess> ResolveAll(HouseholdRole role, IEnumerable<HouseholdPermission> chosen)
    {
        var list = chosen.ToList();
        return Modules.ToDictionary(m => m, m => Resolve(role, m, list));
    }

    /// <summary>O nome da área, para as mensagens.</summary>
    public static string Label(HouseholdModule module) => module switch
    {
        HouseholdModule.Shopping => "Compras",
        HouseholdModule.Chores => "Tarefas",
        HouseholdModule.Calendar => "Calendário",
        HouseholdModule.Meals => "Refeições",
        HouseholdModule.Expenses => "Despesas",
        HouseholdModule.Home => "Casa",
        _ => "Recompensas",
    };
}
