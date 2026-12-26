using System.Diagnostics.CodeAnalysis;
using System.Text;
using System.Text.RegularExpressions;
using Microsoft.AspNetCore.Mvc;

namespace Kubico.Api.Common;

/// <summary>
/// Os textos que o servidor mostra às pessoas. No código escrevem-se em português; aqui fica a tradução para
/// inglês. Nos textos com partes variáveis, {0}, {1}… ficam como estão (nomes, títulos, números) e {*0} também se
/// traduz (por exemplo, o resumo de uma alteração dentro de "desfez: …").
/// </summary>
public static partial class Texts
{
    public const string Portuguese = "pt";
    public const string English = "en";

    public static readonly IReadOnlyList<string> Languages = [Portuguese, English];

    /// <summary>"en", "en-GB"… é inglês; tudo o resto é português.</summary>
    public static string Normalize(string? language) =>
        language?.Trim().StartsWith(English, StringComparison.OrdinalIgnoreCase) == true ? English : Portuguese;

    /// <summary>A língua pedida no cabeçalho Accept-Language (a app envia a que a pessoa escolheu).</summary>
    public static string LanguageOf(HttpContext? context) =>
        context?.Request.Headers.AcceptLanguage.ToString() is { Length: > 0 } header
            ? Normalize(header.Split(',')[0].Split(';')[0])
            : Portuguese;

    /// <summary>O texto na língua pedida (o português fica igual; um texto sem tradução também).</summary>
    [return: NotNullIfNotNull(nameof(text))]
    public static string? Translate(string? text, string language)
    {
        if (language != English || string.IsNullOrEmpty(text))
        {
            return text;
        }

        if (Exact.TryGetValue(text, out var english))
        {
            return english;
        }

        // As frases com partes variáveis (o histórico em inglês) percorriam ~70 expressões regulares cada vez: guarda-se
        // o resultado das já vistas (no máximo MaxCached; depois recomeça).
        if (Translated.TryGetValue(text, out var cached))
        {
            return cached;
        }

        var result = text;
        foreach (var pattern in Patterns)
        {
            var match = pattern.Regex.Match(text);
            if (match.Success)
            {
                result = pattern.Format(match, language);
                break;
            }
        }

        if (Translated.Count >= MaxCached)
        {
            Translated.Clear();
        }

        Translated[text] = result;
        return result;
    }

    private const int MaxCached = 4096;

    private static readonly System.Collections.Concurrent.ConcurrentDictionary<string, string> Translated = new(StringComparer.Ordinal);

    /// <summary>Um texto com partes variáveis composto já na língua de quem o vai ler.</summary>
    public static string Format(string language, string portuguese, params object[] args) =>
        string.Format(System.Globalization.CultureInfo.InvariantCulture, Template(portuguese, language), args);

    /// <summary>
    /// Os erros na língua de quem pede: o título e as mensagens de validação. As mensagens das anotações
    /// ([Required], [StringLength]…) vêm do .NET em inglês e passam a frases simples nas duas línguas.
    /// </summary>
    public static void Localize(ProblemDetails problem, string language)
    {
        if (problem is HttpValidationProblemDetails validation)
        {
            foreach (var (key, messages) in validation.Errors.ToList())
            {
                validation.Errors[key] = [.. messages.Select(m => Validation(m, language) ?? Translate(m, language))];
            }
        }

        problem.Title = problem.Title switch
        {
            null => null,
            "One or more validation errors occurred." or "Bad Request" => language == English
                ? "Please check the details you entered."
                : "Verifica os dados introduzidos.",
            var title => Translate(title, language),
        };
    }

    // --- Mensagens das anotações de validação ---------------------------------

    /// <summary>Como se chama cada campo dos pedidos (artigo e nome em português; nome em inglês).</summary>
    private static readonly Dictionary<string, (string Pt, string En)> Fields = new(StringComparer.OrdinalIgnoreCase)
    {
        ["Email"] = ("o email", "email"),
        ["Password"] = ("a palavra-passe", "password"),
        ["NewPassword"] = ("a palavra-passe nova", "new password"),
        ["DisplayName"] = ("o nome", "name"),
        ["Name"] = ("o nome", "name"),
        ["Title"] = ("o título", "title"),
        ["Notes"] = ("as notas", "notes"),
        ["Location"] = ("o local", "location"),
        ["Recurrence"] = ("a repetição", "repetition"),
        ["Pin"] = ("o PIN", "PIN"),
        ["Code"] = ("o código", "code"),
        ["FamilyCode"] = ("o código da família", "family code"),
        ["Reason"] = ("o motivo", "reason"),
        ["Description"] = ("a descrição", "description"),
        ["Points"] = ("os pontos", "points"),
        ["Cost"] = ("o custo", "cost"),
        ["AmountCents"] = ("o valor", "amount"),
        ["BonusPerChoreCents"] = ("o extra por tarefa", "bonus per chore"),
        ["TimeZoneId"] = ("o fuso horário", "time zone"),
        ["Platform"] = ("a plataforma", "platform"),
        ["Token"] = ("o identificador do dispositivo", "device identifier"),
        ["RefreshToken"] = ("a sessão", "session"),
        ["ChallengeToken"] = ("o pedido", "request"),
        ["Roles"] = ("as permissões", "permissions"),
    };

    private static string? Validation(string message, string language)
    {
        var match = AnnotationMessage().Match(message);
        if (!match.Success)
        {
            return null;
        }

        var (pt, en) = Fields.TryGetValue(match.Groups["field"].Value, out var names)
            ? names
            : ($"o campo «{match.Groups["field"].Value}»", $"field “{match.Groups["field"].Value}”");
        var (min, max) = (match.Groups["min"].Value, match.Groups["max"].Value);
        var plural = pt.StartsWith("os ", StringComparison.Ordinal) || pt.StartsWith("as ", StringComparison.Ordinal);
        var feminine = pt.StartsWith("a", StringComparison.Ordinal);
        var valid = "válid" + (feminine ? "a" : "o") + (plural ? "s" : "");
        var has = plural ? "têm" : "tem";
        var subject = char.ToUpperInvariant(pt[0]) + pt[1..];

        var kind = new[] { "required", "between", "maximum", "range" }.FirstOrDefault(k => match.Groups[k].Success) ?? "invalid";
        return (kind, language) switch
        {
            ("required", English) => $"The {en} is required.",
            ("required", _) => $"{(plural ? "Faltam" : "Falta")} {pt}.",
            ("between", English) => $"The {en} must have between {min} and {max} characters.",
            ("between", _) => $"{subject} {has} de ter entre {min} e {max} caracteres.",
            ("maximum", English) => $"The {en} can have at most {max} characters.",
            ("maximum", _) => $"{subject} {has} de ter no máximo {max} caracteres.",
            ("range", English) => $"The {en} must be between {min} and {max}.",
            ("range", _) => $"{subject} {has} de estar entre {min} e {max}.",
            (_, English) => $"The {en} isn't valid.",
            _ => $"{subject} não {(plural ? "são" : "é")} {valid}.",
        };
    }

    [GeneratedRegex(
        @"^(?:The (?<field>\w+) field is required\.(?<required>)|" +
        @"The (?<field>\w+) field is not a valid e-mail address\.|" +
        @"The field (?<field>\w+) must be a string with a minimum length of (?<min>\d+) and a maximum length of (?<max>\d+)\.(?<between>)|" +
        @"The field (?<field>\w+) must be a string with a maximum length of (?<max>\d+)\.(?<maximum>)|" +
        @"The field (?<field>\w+) must be between (?<min>\S+) and (?<max>\S+)\.(?<range>)|" +
        @"The field (?<field>\w+) must match the regular expression .*)$",
        RegexOptions.Singleline | RegexOptions.CultureInvariant)]
    private static partial Regex AnnotationMessage();

    // --- Catálogo ---------------------------------------------------------------

    /// <summary>A tradução de um texto-modelo ("Kubico: {0} novidades"), para depois se preencher.</summary>
    private static string Template(string portuguese, string language) =>
        language == English && Catalog.TryGetValue(portuguese, out var english) ? english : portuguese;

    private static readonly Dictionary<string, string> Catalog = new()
    {
        // Pedidos inválidos, concorrência e limites
        ["Pedido inválido."] = "Invalid request.",
        ["Alguém mudou isto ao mesmo tempo. Atualiza e tenta outra vez."] =
            "Someone changed this at the same time. Refresh and try again.",
        ["Essa palavra-passe é fácil de adivinhar. Junta três ou quatro palavras à tua escolha."] = "That password is easy to guess. Put together three or four words of your choice.",
        ["Demasiados pedidos. Tenta outra vez daqui a {0} segundos."] = "Too many requests. Try again in {0} seconds.",
        ["Demasiadas tentativas erradas. Tenta outra vez daqui a {0} minutos."] = "Too many wrong attempts. Try again in {0} minutes.",
        ["Demasiadas tentativas erradas. Tenta outra vez daqui a um minuto."] = "Too many wrong attempts. Try again in a minute.",
        ["Demasiados códigos errados. Tenta outra vez daqui a {0} minutos."] = "Too many wrong codes. Try again in {0} minutes.",

        // Histórico de alterações
        ["Esta alteração não se pode desfazer."] = "This change can't be undone.",
        ["Esta alteração já foi desfeita."] = "This change has already been undone.",
        ["Só quem fez esta alteração (ou quem gere esta área) a pode desfazer."] =
            "Only the person who made this change (or who manages this area) can undo it.",
        ["Entretanto houve outras alterações a isto. Desfaz primeiro as mais recentes."] =
            "There have been other changes to this since. Undo the most recent ones first.",
        ["desfez: {*0}"] = "undid: {0}",
        ["Já não tens acesso para desfazer esta alteração."] = "You no longer have access to undo this change.",

        // Conta, sessão e verificação em dois passos
        ["Os perfis de criança entram com o PIN e não têm verificação em dois passos."] =
            "Child profiles sign in with a PIN and don't have two-step verification.",
        ["A verificação em dois passos já está ligada."] = "Two-step verification is already on.",
        ["O código não está certo. Confirma que o telemóvel está com a hora certa e tenta outra vez."] =
            "The code isn't right. Check that your phone's clock is correct and try again.",
        ["A palavra-passe não está certa."] = "The password isn't right.",
        ["O código não está certo."] = "The code isn't right.",
        ["Um perfil de criança é apagado por um adulto da casa."] = "A child profile is deleted by an adult in the household.",
        ["Este email já está registado."] = "This email is already registered.",
        ["Email ou palavra-passe incorretos."] = "Incorrect email or password.",
        [Auth.PasswordRecoveryEndpoints.WrongCode] = "The code isn't valid or has expired. Ask for a new one.",
        [Auth.PasswordRecoveryEndpoints.Unavailable] =
            "Email recovery isn't set up on this server yet. Talk to whoever runs Kubico.",
        ["Recuperar a palavra-passe do Kubico"] = "Recover your Kubico password",
        ["A tua palavra-passe do Kubico mudou"] = "Your Kubico password has changed",
        [Auth.PasswordRecoveryEndpoints.CodeEmail] =
            "Hi {0}!\n\nYour code to choose a new Kubico password is:\n\n{1}\n\n" +
            "It works once, for {2} minutes. If you didn't ask for it, ignore this email: your password stays the same.\n\nKubico",
        [Auth.PasswordRecoveryEndpoints.ChangedEmail] =
            "Hi {0}!\n\nYour Kubico account password has just changed, and we signed you out on every device.\n\n" +
            "If it wasn't you, ask for a new code right away under \"Forgot your password?\" and choose another.\n\nKubico",
        ["Passou demasiado tempo. Entra outra vez."] = "Too much time has passed. Sign in again.",
        ["Demasiados códigos errados. Tenta outra vez daqui a 15 minutos."] = "Too many wrong codes. Try again in 15 minutes.",
        ["A sessão terminou. Entra novamente."] = "Your session has ended. Sign in again.",
        ["PIN errado."] = "Wrong PIN.",
        ["Código da família inválido. Pede-o a um adulto da casa."] =
            "Invalid family code. Ask an adult in the household for it.",
        ["A foto é grande demais (no máximo 4096 × 4096 píxeis)."] = "The photo is too large (at most 4096 × 4096 pixels).",
        ["Tens demasiadas fotos por usar. Conclui as tarefas com elas ou espera até amanhã."] = "You have too many unused photos. Complete the chores with them or wait until tomorrow.",
        ["Os perfis de criança entram com o PIN: pede a um adulto para o mudar."] = "Child profiles sign in with a PIN: ask an adult to change it.",
        ["Escreve um nome."] = "Type a name.",
        ["Há períodos da mesada por pagar: paga-os (ou anula a mesada) antes de mudar o valor ou o período."] = "There are allowance periods to pay: pay them (or stop the allowance) before changing the amount or the period.",
        ["O nome de um perfil de criança muda-o um adulto da casa."] = "An adult in the home changes a child profile's name.",
        ["Só se pode não aceitar o que foi feito nos últimos 30 dias."] = "Only chores done in the last 30 days can be turned down.",
        ["Demasiados PINs errados. Tenta outra vez daqui a {0} minutos."] = "Too many wrong PINs. Try again in {0} minutes.",
        ["Demasiados PINs errados. Tenta outra vez daqui a {0} horas ou pede a um adulto para mudar o PIN."] = "Too many wrong PINs. Try again in {0} hours or ask an adult to change the PIN.",
        ["O perfil de {0} ficou bloqueado por PINs errados"] = "{0}'s profile was locked after wrong PINs",
        ["Se não foi a criança, muda o PIN no perfil dela: isso também o desbloqueia."] = "If it wasn't the child, change the PIN on their profile: that also unlocks it.",
        ["Escolhe um PIN mais difícil de adivinhar (não uses algarismos repetidos, seguidos nem um ano)."] = "Choose a PIN that is harder to guess (no repeated or consecutive digits, and not a year).",
        ["Os perfis de criança não podem subscrever o calendário fora da app."] = "Child profiles can't subscribe to the calendar outside the app.",
        ["Escolhe português (pt) ou inglês (en)."] = "Choose Portuguese (pt) or English (en).",
        ["Antes de apagares a conta, passa a administração de «{0}» a um adulto."] =
            "Before you delete your account, hand over the administration of “{0}” to an adult.",

        // Calendário
        ["Indica um intervalo de datas válido, com {0} dias no máximo."] = "Choose a valid date range, of at most {0} days.",
        ["criou o evento «{0}»"] = "created the event “{0}”",
        ["criou o evento «{0}» no {1}"] = "created the event “{0}” in {1}",
        ["mudou o evento «{0}» no {1}"] = "changed the event “{0}” in {1}",
        ["apagou o evento «{0}» no {1}"] = "deleted the event “{0}” in {1}",
        ["criou {0} eventos no {1}"] = "created {0} events in {1}",
        ["mudou {0} eventos no {1}"] = "changed {0} events in {1}",
        ["apagou {0} eventos no {1}"] = "deleted {0} events in {1}",
        ["saiu, e os seus eventos foram apagados"] = "left, and their events were deleted",
        ["apagou os eventos que eram só de {0}"] = "deleted the events that were only for {0}",
        ["mudou o evento «{0}»"] = "changed the event “{0}”",
        ["apagou o evento «{0}»"] = "deleted the event “{0}”",
        ["mudou «{0}» a partir de {1}"] = "changed “{0}” from {1} onwards",
        ["mudou «{0}» no dia {1}"] = "changed “{0}” on {1}",
        ["apagou «{0}» a partir de {1}"] = "deleted “{0}” from {1} onwards",
        ["apagou «{0}» no dia {1}"] = "deleted “{0}” on {1}",
        ["Uma alteração a um só dia de uma série não se pode repetir."] = "A change to a single day of a series can't repeat.",
        ["{0} (todo o dia)"] = "{0} (all day)",
        ["{0} às {1}"] = "{0} at {1}",
        ["Tens de levar e ir buscar: {0}"] = "You're dropping off and picking up: {0}",
        ["Tens de levar: {0}"] = "You're dropping off: {0}",
        ["Tens de ir buscar: {0}"] = "You're picking up: {0}",
        ["Novo evento: {0}"] = "New event: {0}",
        ["Indica se é só este evento (this) ou este e os seguintes (following)."] =
            "Say whether it's just this event (this) or this and the following ones (following).",
        ["Indica o dia do evento."] = "Choose the day of the event.",
        ["O último dia não pode ser antes do primeiro."] = "The last day can't be before the first.",
        ["Indica quando o evento começa e acaba."] = "Choose when the event starts and ends.",
        ["O fim tem de ser depois do início."] = "The end must be after the start.",
        ["Esta repetição não é válida ou ainda não é suportada."] = "This repetition isn't valid or isn't supported yet.",
        ["Os participantes e as boleias têm de ser membros desta casa."] =
            "Participants and rides must be members of this household.",
        ["As datas têm de estar entre 1900 e 2200."] = "Dates must be between 1900 and 2200.",
        ["Participantes: {0}"] = "Participants: {0}",
        ["Uma criança não pode levar nem ir buscar: escolhe um adulto."] = "A child can't drop off or pick up: choose an adult.",
        ["O texto tem caracteres que não se podem usar."] = "The text has characters that can't be used.",
        ["Leva: {0}"] = "Drops off: {0}",
        ["Vai buscar: {0}"] = "Picks up: {0}",

        // Feriados
        ["Ano Novo"] = "New Year's Day",
        ["Sexta-feira Santa"] = "Good Friday",
        ["Páscoa"] = "Easter",
        ["Dia da Liberdade"] = "Freedom Day",
        ["Dia do Trabalhador"] = "Labour Day",
        ["Corpo de Deus"] = "Corpus Christi",
        ["Dia de Portugal"] = "Portugal Day",
        ["Assunção de Nossa Senhora"] = "Assumption Day",
        ["Implantação da República"] = "Republic Day",
        ["Todos os Santos"] = "All Saints' Day",
        ["Restauração da Independência"] = "Restoration of Independence",
        ["Imaculada Conceição"] = "Immaculate Conception",
        ["Natal"] = "Christmas Day",

        // Google Calendar e Outlook
        ["O calendário do Kubico já não existe na conta ligada."] = "The Kubico calendar no longer exists in the connected account.",
        ["A ligação ao {0} ainda não está configurada neste servidor."] = "The connection to {0} isn't set up on this server yet.",
        ["Ligação cancelada"] = "Connection cancelled",
        ["Não foi dada autorização ao Kubico. Podes fechar esta página e tentar outra vez na app."] =
            "Kubico wasn't given permission. You can close this page and try again in the app.",
        ["Pedido inválido"] = "Invalid request",
        ["Este endereço não é válido. Volta à app do Kubico e tenta outra vez."] =
            "This address isn't valid. Go back to the Kubico app and try again.",
        ["O pedido expirou"] = "The request has expired",
        ["Passou demasiado tempo. Volta à app do Kubico e tenta outra vez."] =
            "Too much time has passed. Go back to the Kubico app and try again.",
        ["Sem permissão"] = "No permission",
        ["Já não podes ligar calendários nesta casa."] = "You can no longer connect calendars in this household.",
        ["Indisponível"] = "Unavailable",
        ["A ligação ao {0} não está configurada neste servidor."] = "The connection to {0} isn't set up on this server.",
        ["Não foi possível ligar"] = "Couldn't connect",
        ["O {0} não deu acesso permanente. Tenta outra vez."] = "{0} didn't grant lasting access. Try again.",
        ["O {0} não confirmou a autorização. Tenta outra vez."] = "{0} didn't confirm the authorisation. Try again.",
        ["Calendário ligado"] = "Calendar connected",
        ["Os eventos da casa vão aparecer no calendário «{0}» da conta {1}. Já podes voltar ao Kubico."] =
            "The household's events will appear in the “{0}” calendar of the {1} account. You can go back to Kubico now.",
        ["Este serviço deixou de estar disponível no servidor do Kubico."] = "This service is no longer available on the Kubico server.",
        ["Já não tens acesso ao calendário desta casa."] = "You no longer have access to this household's calendar.",
        ["O calendário do Kubico tinha sido apagado na conta e foi criado de novo."] =
            "The Kubico calendar had been deleted from the account and was created again.",
        ["O acesso à conta expirou ou foi retirado. Volta a ligar a conta."] =
            "Access to the account expired or was removed. Connect the account again.",
        ["Não foi possível sincronizar agora; o Kubico volta a tentar daqui a pouco."] =
            "Couldn't sync right now; Kubico will try again shortly.",
        ["«{0}» repete-se de uma forma que o Kubico ainda não suporta e não foi sincronizado."] =
            "“{0}” repeats in a way Kubico doesn't support yet and wasn't synced.",
        ["«{0}» tem datas fora do que o Kubico aceita (1900 a 2200) e não foi sincronizado."] =
            "“{0}” has dates outside what Kubico accepts (1900 to 2200) and wasn't synced.",
        ["«{0}»: o dia alterado não foi encontrado na cópia da série."] = "“{0}”: the changed day wasn't found in the copy of the series.",
        ["«{0}» não foi copiado; o Kubico volta a tentar."] = "“{0}” wasn't copied; Kubico will try again.",
        ["O Google não devolveu o calendário criado."] = "Google didn't return the created calendar.",
        ["O Google não devolveu o evento."] = "Google didn't return the event.",
        ["O Outlook não devolveu o calendário criado."] = "Outlook didn't return the created calendar.",
        ["O Outlook não devolveu o evento."] = "Outlook didn't return the event.",
        ["O {0} recusou o token de acesso."] = "{0} refused the access token.",
        ["O {0} devolveu uma resposta inválida ({1})."] = "{0} returned an invalid response ({1}).",
        ["O {0} recusou a autorização ({1})."] = "{0} refused the authorisation ({1}).",
        ["O {0} recusou o pedido de token ({1} {2})."] = "{0} refused the token request ({1} {2}).",
        ["O {0} não devolveu um token de acesso."] = "{0} didn't return an access token.",
        ["A ligação ao iCloud ainda não está configurada neste servidor."] = "The iCloud connection isn't set up on this server yet.",
        ["O Apple ID ou a palavra-passe da app não estão certos. Confirma que usas uma palavra-passe específica da app."] =
            "The Apple ID or the app password isn't right. Make sure you're using an app-specific password.",
        ["Não foi possível ligar ao iCloud agora. Tenta outra vez daqui a pouco."] =
            "Couldn't connect to iCloud right now. Try again shortly.",
        ["Confirma a ligação"] = "Confirm the connection",
        ["{0} quer mostrar os eventos da casa «{1}» do Kubico no calendário «{2}» da conta {3}, e o que mudar lá muda também no Kubico. Só confirma se foste tu a pedir esta ligação."] =
            "{0} wants to show the events of the Kubico household “{1}” in the “{2}” calendar of the {3} account, and changes made there will also change Kubico. Only confirm if you asked for this connection.",
        ["Ligar"] = "Connect",
        ["Cancelar"] = "Cancel",

        // Tarefas
        ["criou a tarefa «{0}»"] = "created the chore “{0}”",
        ["mudou a tarefa «{0}»"] = "changed the chore “{0}”",
        ["apagou a tarefa «{0}»"] = "deleted the chore “{0}”",
        ["fez «{0}»"] = "did “{0}”",
        ["marcou «{0}» como feita por {1}"] = "marked “{0}” as done by {1}",
        ["Esta tarefa já está feita. Volta a estar disponível a {0}."] = "This chore is already done. It'll be available again on {0}.",
        ["Quem fez a tarefa tem de ser membro desta casa."] = "The person who did the chore must be a member of this household.",
        ["Só quem gere as tarefas pode marcar uma tarefa como feita por outra pessoa."] =
            "Only people who manage chores can mark a chore as done by someone else.",
        ["Essa repetição não existe."] = "That repetition doesn't exist.",
        ["Essa altura do dia não existe."] = "That time of day doesn't exist.",
        ["Os pontos desta tarefa já foram trocados: {0} ficaria a dever {1} pontos."] =
            "The points for this chore have already been spent: {0} would owe {1} points.",
        ["não aceitou «{0}», feita por {1}"] = "didn't accept “{0}”, done by {1}",
        ["não aceitou «{0}», feita por antigo membro"] = "didn't accept “{0}”, done by a former member",
        ["Tarefa para ti: {0} ({1} está fora)"] = "A chore for you: {0} ({1} is away)",
        ["Tarefa para ti: {0}"] = "A chore for you: {0}",
        ["«{0}» está por pagar desde {1}"] = "“{0}” has been unpaid since {1}",
        ["«{0}» vence hoje"] = "“{0}” is due today",
        ["«{0}» vence amanhã"] = "“{0}” is due tomorrow",
        ["«{0}» vence daqui a {1} dias"] = "“{0}” is due in {1} days",
        ["«{0}» sai da conta hoje"] = "“{0}” will be charged today",
        ["«{0}» sai da conta amanhã"] = "“{0}” will be charged tomorrow",
        ["«{0}» sai da conta daqui a {1} dias"] = "“{0}” will be charged in {1} days",
        ["A experiência de «{0}» acaba: decide até {1}"] = "The “{0}” trial is ending: decide by {1}",
        ["«{0}»: decide até {1} se queres continuar"] = "“{0}”: decide by {1} whether to keep it",
        ["«{0}» ficou sem ninguém que o trate"] = "No one is in charge of “{0}” any more",
        ["{0} pagamentos ficaram sem ninguém que os trate"] = "{0} payments no longer have anyone in charge",
        ["1 pagamento"] = "1 payment",
        ["{0} pagamentos"] = "{0} payments",
        ["criou o pagamento «{0}»"] = "created the payment “{0}”",
        ["mudou o pagamento «{0}»"] = "changed the payment “{0}”",
        ["terminou o pagamento «{0}»"] = "ended the payment “{0}”",
        ["apagou o pagamento «{0}»"] = "deleted the payment “{0}”",
        ["pagou «{0}» ({1})"] = "paid “{0}” ({1})",
        ["saltou o pagamento «{0}» de {1}"] = "skipped the payment “{0}” due {1}",
        ["voltou a pôr por pagar «{0}» de {1}"] = "marked “{0}” due {1} as unpaid again",
        ["Os pagamentos são só para os adultos."] = "Payments are for adults only.",
        ["Esse pagamento já está registado."] = "That payment is already recorded.",
        ["Esse vencimento não faz parte deste pagamento."] = "That due date isn't part of this payment.",
        ["Só quem trata deste pagamento, ou quem gere as Despesas, o pode mudar."] =
            "Only the person in charge of this payment, or someone who manages Expenses, can change it.",
        ["Quem vê um pagamento escolhe-se ao criá-lo. Termina este e cria outro."] =
            "Who sees a payment is chosen when it's created. End this one and create another.",
        ["Esta despesa veio de um pagamento. Para a mudar, desfaz o pagamento e volta a registá-lo."] =
            "This expense came from a payment. To change it, undo the payment and record it again.",
        ["Dá um nome ao pagamento."] = "Give the payment a name.",
        ["Não guardes aqui IBAN, números de cartão, PIN nem palavras-passe: o Kubico só lembra, não paga."] =
            "Don't store IBANs, card numbers, PINs or passwords here: Kubico only reminds, it doesn't pay.",
        ["O último pagamento não pode ser antes do próximo."] = "The last payment can't be before the next one.",
        ["Indica o valor, ou diz que varia."] = "Enter the amount, or say that it varies.",
        ["Indica quanto foi pago."] = "Enter how much was paid.",
        ["O dia em que se pagou não pode ser no futuro."] = "The payment date can't be in the future.",
        ["Quem pagou tem de ser da casa."] = "The payer must be a member of the household.",
        ["Quem trata e quem divide têm de ser adultos da casa."] = "Whoever is in charge or splits it must be an adult in the household.",
        ["A entidade tem 5 algarismos e a referência 9."] = "The entity has 5 digits and the reference has 9.",
        ["Lembrete: {0} às {1}"] = "Reminder: {0} at {1}",
        ["Lembrete: {0} ({1})"] = "Reminder: {0} ({1})",
        ["Lembrete: {0}"] = "Reminder: {0}",
        ["Tens um compromisso às {0}"] = "You have an appointment at {0}",
        ["Tens um compromisso ({0})"] = "You have an appointment ({0})",
        ["compromisso às {0}"] = "appointment at {0}",
        ["compromisso"] = "appointment",
        ["Ocupado"] = "Busy",
        ["Os adultos da casa veem os eventos das crianças: este não pode ser privado."] =
            "The adults in the household can see children's events: this one can't be private.",
        ["Só quem criou este evento o pode tornar privado."] = "Only the person who created this event can make it private.",
        ["Esta série é privada. Para partilhar só um dia, cria um evento à parte."] =
            "This series is private. To share just one day, create a separate event.",
        ["Só podes mudar o que tu marcaste."] = "You can only change what you added.",
        ["Escolhe uma ou mais pessoas desta casa."] = "Choose one or more people in this household.",
        ["Escolhe uma duração entre 15 minutos e 12 horas."] = "Choose a length between 15 minutes and 12 hours.",
        ["O teu dia"] = "Your day",
        ["{0} às {1}"] = "{0} at {1}",
        ["+{0} eventos"] = "+{0} events",
        ["1 tarefa"] = "1 chore",
        ["{0} tarefas"] = "{0} chores",
        ["1 coisa por comprar"] = "1 thing to buy",
        ["{0} coisas por comprar"] = "{0} things to buy",
        ["A semana da casa"] = "The household's week",
        ["{0} tarefas feitas · {1} em atraso · {2} pedidos à espera"] = "{0} chores done · {1} overdue · {2} requests waiting",
        ["Mesada de {0} por pagar"] = "{0}'s allowance is due",
        ["pediu «{0}» (aprovado automaticamente)"] = "asked for “{0}” (approved automatically)",
        ["passou a aprovar sozinho os pedidos até {0} pontos"] = "now approves requests up to {0} points automatically",
        ["deixou de aprovar pedidos sozinho"] = "stopped approving requests automatically",
        ["pôs «{0}» a repetir na lista «{1}»"] = "set “{0}” to repeat on the list “{1}”",
        ["deixou de repetir «{0}»"] = "stopped repeating “{0}”",
        ["criou a receita «{0}»"] = "created the recipe “{0}”",
        ["mudou a receita «{0}»"] = "changed the recipe “{0}”",
        ["apagou a receita «{0}»"] = "deleted the recipe “{0}”",
        ["mudou as refeições de {0}"] = "changed the meals for {0}",
        ["pôs {0} ingredientes das refeições na lista «{1}»"] = "added {0} ingredients from the meal plan to the list “{1}”",
        ["Escolhe um dia válido."] = "Choose a valid day.",
        ["Essa receita não existe nesta casa."] = "That recipe doesn't exist in this household.",
        ["A receita tem ingredientes, passos ou etiquetas a mais ou demasiado compridos."] =
            "The recipe has too many (or too long) ingredients, steps or tags.",
        ["Refeições"] = "Meals",
        ["Despesas"] = "Expenses",
        ["Casa"] = "Home",
        ["Escolhe um só emoji."] = "Choose a single emoji.",
        ["A garantia de «{0}» acaba daqui a {1} dias"] = "The warranty for “{0}” ends in {1} days",
        ["Manutenção: {0} ({1})"] = "Maintenance: {0} ({1})",
        ["IUC de «{0}» para pagar este mês"] = "Road tax (IUC) for “{0}” is due this month",
        ["IUC: se o total dos teus carros passa de 500 €, paga a 1.ª prestação este mês"] =
            "Road tax (IUC): if the total for your cars is over €500, pay the 1st instalment this month",
        ["IUC para pagar até ao fim deste mês"] = "Road tax (IUC) is due by the end of this month",
        ["IUC para pagar até ao fim deste mês (acima de 100 €, pode ser em prestações)"] =
            "Road tax (IUC) is due by the end of this month (over €100, you can pay in instalments)",
        ["IUC: se pagas em três prestações, a 2.ª é este mês"] = "Road tax (IUC): if you pay in three instalments, the 2nd is due this month",
        ["IUC: se pagas em prestações, a última é este mês"] = "Road tax (IUC): if you pay in instalments, the last one is due this month",
        ["Inspeção de «{0}» daqui a {1} dias"] = "Vehicle inspection for “{0}” in {1} days",
        ["IRS: valida as faturas no e-Fatura até 25 de fevereiro"] = "IRS: check your invoices on e-Fatura by 25 February",
        ["IRS: a entrega da declaração começa hoje (até 30 de junho)"] = "IRS: tax returns open today (until 30 June)",
        ["IRS: a entrega da declaração já começou (até 30 de junho)"] = "IRS: tax returns are open (until 30 June)",
        ["IRS: faltam {0} dias para acabar o prazo de entrega"] = "IRS: {0} days left to file your tax return",
        ["«{0}» renova daqui a {1} dias: para mudar, avisa a seguradora até {2}"] =
            "“{0}” renews in {1} days: to change it, tell the insurer by {2}",
        ["«{0}» caduca daqui a {1} dias"] = "“{0}” expires in {1} days",
        ["Amanhã faz anos: {0}"] = "Birthday tomorrow: {0}",
        ["Hoje faz anos: {0}"] = "Birthday today: {0}",
        ["juntou o equipamento «{0}»"] = "added the appliance “{0}”",
        ["Há duas manutenções com o mesmo nome. Dá um nome diferente a cada uma."] =
            "Two maintenance tasks have the same name. Give each one a different name.",
        ["mudou o equipamento «{0}»"] = "changed the appliance “{0}”",
        ["tirou o equipamento «{0}»"] = "removed the appliance “{0}”",
        ["fez a manutenção «{0}» ({1})"] = "did the maintenance “{0}” ({1})",
        ["guardou o documento «{0}»"] = "saved the document “{0}”",
        ["apagou o documento «{0}»"] = "deleted the document “{0}”",
        ["deixou um recado"] = "left a note",
        ["guardou o contacto «{0}»"] = "saved the contact “{0}”",
        ["Confirma o nome, as datas e as manutenções (no máximo 20)."] = "Check the name, the dates and the maintenance tasks (20 at most).",
        ["Confirma o nome, a validade e de quem é o documento."] = "Check the name, the expiry date and whose document it is.",
        ["O ficheiro tem de ter no máximo 10 MB."] = "The file can be at most 10 MB.",
        ["A casa já tem ficheiros a mais. Apaga alguns antes de juntar mais."] = "The household has too many files. Delete some before adding more.",
        ["Junta um PDF ou uma imagem (JPEG, PNG ou WebP)."] = "Add a PDF or an image (JPEG, PNG or WebP).",
        ["Escreve o recado."] = "Write the note.",
        ["Só os adultos fixam avisos no mural."] = "Only adults can pin announcements on the wall.",
        ["A mensagem tem de ter no máximo 1000 caracteres."] = "The message can be at most 1000 characters.",
        ["Escreve uma mensagem ou junta uma fotografia."] = "Write a message or add a photo.",
        ["Já puseste muitas fotografias no mural hoje. Tenta amanhã."] = "You have posted a lot of photos on the wall today. Try again tomorrow.",
        ["Escolhe uma das reações da lista."] = "Choose one of the reactions in the list.",
        ["Só podes apagar as tuas mensagens."] = "You can only delete your own messages.",
        ["Aviso no mural de {0}"] = "Announcement on the wall from {0}",
        ["Diz onde chegaste."] = "Say where you arrived.",
        ["Já avisaste muitas vezes hoje."] = "You have checked in many times today.",
        ["Escolhe alguém da casa."] = "Choose someone in the household.",
        ["{0} pede-te para avisares quando chegares"] = "{0} asks you to let them know when you arrive",
        ["{0} pede-te para avisares quando chegares: {1}"] = "{0} asks you to let them know when you arrive: {1}",
        ["Toca em «Cheguei bem» no Hoje."] = "Tap “I'm here” on Today.",
        ["{0} chegou a casa"] = "{0} got home",
        ["{0} chegou à escola"] = "{0} got to school",
        ["{0} chegou ao trabalho"] = "{0} got to work",
        ["{0} chegou: {1}"] = "{0} arrived: {1}",
        ["Esta toma não existe."] = "This dose does not exist.",
        ["Ainda não chegou o dia desta toma."] = "The day of this dose has not come yet.",
        ["Diz o nome do medicamento."] = "Say the name of the medicine.",
        ["As horas escrevem-se como 08:00."] = "Write times like 08:00.",
        ["Escolhe entre 1 e 6 horas por dia."] = "Choose between 1 and 6 times a day.",
        ["O fim não pode ser antes do início."] = "The end cannot be before the start.",
        ["Só a própria pessoa e os adultos que tratam dela mudam a ficha de saúde."] = "Only the person and the adults who look after them can change the health record.",
        ["Hora do medicamento: {0}"] = "Time for your medicine: {0}",
        ["Hora do medicamento de {0}: {1}"] = "Time for {0}'s medicine: {1}",
        ["Está na hora de um medicamento"] = "It is time for a medicine",
        ["Supermercado"] = "Groceries",
        ["Saúde"] = "Health",
        ["Contas da casa"] = "Household bills",
        ["Transportes"] = "Transport",
        ["Educação"] = "Education",
        ["Lazer"] = "Leisure",
        ["Restaurantes"] = "Restaurants",
        ["Roupa"] = "Clothing",
        ["Crianças"] = "Children",
        ["Outros"] = "Other",
        ["Orçamento de {0}: passou o limite do mês"] = "{*0} budget: over the monthly limit",
        ["Orçamento de {0}: já vão {1} % do mês"] = "{*0} budget: {1}% of the month used",
        ["Gasto: {0} · Limite: {1}"] = "Spent: {0} · Limit: {1}",
        ["Escolhe um mês como 2026-12."] = "Choose a month like 2026-12.",
        ["Escolhe uma das categorias."] = "Choose one of the categories.",
        ["Diz quanto pões ou tiras."] = "Say how much you put in or take out.",
        ["Só há {0} poupados."] = "Only {0} saved.",
        ["Dá um nome ao objetivo."] = "Give the goal a name.",
        ["Escolhe uma data válida."] = "Choose a valid date.",
        ["Toca para marcar que já tomou."] = "Tap to mark it as taken.",
        ["Diz a disciplina de cada aula."] = "Say the subject of each lesson.",
        ["Uma aula acaba depois de começar."] = "A lesson ends after it starts.",
        ["Há duas aulas à mesma hora."] = "Two lessons are at the same time.",
        ["Só mudas os trabalhos que juntaste."] = "You can only change the work you added.",
        ["O horário e os contactos da escola são os adultos que mudam."] = "Adults change the timetable and the school contacts.",
        ["Diz o que é para fazer."] = "Say what needs doing.",
        ["Teste amanhã: {0}"] = "Test tomorrow: {0}",
        ["Teste daqui a 3 dias: {0}"] = "Test in 3 days: {0}",
        ["{0} tem teste amanhã: {1}"] = "{0} has a test tomorrow: {1}",
        ["{0} tem teste daqui a 3 dias: {1}"] = "{0} has a test in 3 days: {1}",
        ["Para a escola amanhã: {0}"] = "For school tomorrow: {0}",
        ["Para a escola de {0} amanhã: {1}"] = "For {0}'s school tomorrow: {1}",
        ["Esta lista está vazia: não há nada para guardar."] = "This list is empty: there is nothing to save.",
        ["Já há 50 modelos. Apaga um para guardar outro."] = "There are already 50 templates. Delete one to save another.",
        ["guardou o modelo «{0}»"] = "saved the template “{0}”",
        ["apagou o modelo «{0}»"] = "deleted the template “{0}”",
        // O resumo semanal por email.
        ["A tua semana em {0}"] = "Your week at {0}",
        ["Olá, {0}! É isto que tens de {1} a {2}."] = "Hi, {0}! This is what you have from {1} to {2}.",
        ["Na semana que passou, a casa fez 1 tarefa."] = "Last week, the household did 1 chore.",
        ["Na semana que passou, a casa fez {0} tarefas."] = "Last week, the household did {0} chores.",
        ["Nada marcado: uma semana livre."] = "Nothing planned: a free week.",
        ["Recebes este email porque o ligaste nas preferências dos avisos do Kubico."] =
            "You get this email because you turned it on in Kubico's notification preferences.",
        ["Deixar de receber"] = "Unsubscribe",
        ["Por fazer"] = "Still to do",
        ["Compromisso"] = "Appointment",
        ["Todo o dia"] = "All day",
        ["até {0}"] = "until {0}",
        ["Tarefa"] = "Chore",
        ["Pagar"] = "Pay",
        ["Um pagamento pessoal"] = "A personal payment",
        ["Faz anos"] = "Birthday",
        ["Animais"] = "Pets",
        ["Teste"] = "Test",
        ["Levar"] = "Bring",
        ["Trabalho"] = "Homework",
        ["mais {0} na app"] = "{0} more in the app",
        ["O email ainda não está ligado neste servidor."] = "Email is not set up on this server yet.",
        ["Este perfil não tem email."] = "This profile has no email address.",
        ["Já pediste vários exemplos hoje. Tenta amanhã."] = "You have asked for several examples today. Try again tomorrow.",
        ["O email não saiu. Tenta outra vez mais tarde."] = "The email could not be sent. Try again later.",
        ["Deixar de receber o resumo semanal?"] = "Unsubscribe from the weekly summary?",
        ["Os outros avisos do Kubico ficam como estão. Podes voltar a ligá-lo nas preferências dos avisos."] =
            "Your other Kubico notifications stay as they are. You can turn it back on in the notification preferences.",
        ["Já não recebes o resumo semanal"] = "You are unsubscribed from the weekly summary",
        ["Podes voltar a ligá-lo quando quiseres, nas preferências dos avisos do Kubico."] =
            "You can turn it back on whenever you like, in Kubico's notification preferences.",
        ["Esta ligação não é válida. Podes desligar o resumo semanal nas preferências dos avisos do Kubico."] =
            "This link is not valid. You can turn off the weekly summary in Kubico's notification preferences.",
        ["Escolhe o dia em que aconteceu."] = "Choose the day it happened.",
        ["Já juntaste muitas memórias hoje. Continua amanhã."] = "You have added a lot of memories today. Carry on tomorrow.",
        ["Escreve a pergunta."] = "Write the question.",
        ["Escreve entre 2 e 10 respostas."] = "Write between 2 and 10 answers.",
        ["Cada resposta tem de ter no máximo 80 caracteres."] = "Each answer can have at most 80 characters.",
        ["Há duas respostas iguais."] = "Two answers are the same.",
        ["Escolhe um prazo até 30 dias."] = "Choose a deadline within 30 days.",
        ["Já há 20 votações abertas. Fecha uma para começar outra."] = "There are already 20 open polls. Close one to start another.",
        ["Esta votação já fechou."] = "This poll has closed.",
        ["Escolhe uma das respostas."] = "Choose one of the answers.",
        ["Nesta votação escolhe-se só uma resposta."] = "In this poll you choose only one answer.",
        ["Só quem criou a votação e os adultos a podem fechar."] = "Only whoever created the poll and the adults can close it.",
        ["Só quem criou a votação e os adultos a podem apagar."] = "Only whoever created the poll and the adults can delete it.",
        ["{0} pergunta: {1}"] = "{0} asks: {1}",
        ["Ficas com: {0}"] = "You're looking after: {0}",
        ["Já há muitas marcações. Apaga as que não são precisas."] = "There are already too many bookings. Delete the ones you don't need.",
        ["Quem fica já está na casa: não precisa de convite."] = "The person looking after them is already in the household: no invite needed.",
        ["Cada contacto precisa de um nome e de um telefone."] = "Each contact needs a name and a phone number.",
        ["Escolhe um fim depois do início e de agora, até {0} dias."] = "Choose an end after the start and after now, up to {0} days.",
        ["Escolhe com que crianças fica."] = "Choose which children they'll look after.",
        ["Quem fica tem de ser um adulto da casa ou um convidado."] = "The person looking after them must be an adult in the household or a guest.",
        ["O acesso desta pessoa à casa acaba antes. Quem administra pode prolongá-lo."] = "This person's access to the household ends before that. An administrator can extend it.",
        ["Diz quem fica com as crianças."] = "Say who's looking after the children.",
        ["Só o acesso dos convidados tem fim marcado."] = "Only guests' access can have an end date.",
        ["Escolhe uma hora daqui para a frente, até um ano."] = "Choose a time from now on, up to one year.",
        ["tirou o fim do acesso de {0}"] = "removed the end of {0}'s access",
        ["marcou o fim do acesso de {0}"] = "set the end of {0}'s access",
        ["saiu da casa: o acesso acabou"] = "left the household: their access ended",
        ["Não consegui ler esse calendário. Confirma que é o endereço de subscrição (costuma acabar em .ics) e que continua ativo."] = "I couldn't read that calendar. Check that it's the subscription address (it usually ends in .ics) and that it's still active.",
        ["Cada casa segue até {0} calendários de fora."] = "Each household can follow up to {0} outside calendars.",
        ["Pede a um adulto para juntar calendários de fora."] = "Ask an adult to add outside calendars.",
        ["Dá um nome ao calendário."] = "Give the calendar a name.",
        ["Só quem juntou este calendário o pode esconder."] = "Only the person who added this calendar can hide it.",
        ["Essa pessoa não está na casa."] = "That person isn't in the household.",
        ["Cola o endereço completo do calendário (começa por https:// ou webcal://)."] = "Paste the calendar's full address (it starts with https:// or webcal://).",
        ["Sem título"] = "Untitled",
        ["Ficaste a tratar de: {0}"] = "You're now in charge of: {0}",
        ["Contas"] = "Bills",
        ["Refeições e compras"] = "Meals and shopping",
        ["Casa e documentos"] = "Home and documents",
        ["Carro"] = "Car",
        ["Escola"] = "School",
        ["Escreve o assunto."] = "Write the topic.",
        ["Já há 30 assuntos. Apaga um para juntar outro."] = "There are already 30 topics. Delete one to add another.",
        ["Essa pessoa não é da casa."] = "That person isn't in this household.",
        ["Este assunto tem de ser de um adulto."] = "This topic has to belong to an adult.",
        ["Esta reunião já é de outra semana. Volta a abri-la."] = "This meeting is for another week now. Open it again.",
        ["Escolhe o dia e a hora."] = "Choose the day and the time.",
        ["Está na hora da reunião da semana"] = "It's time for the weekly meeting",
        ["Cinco minutos para combinar a semana que vem."] = "Five minutes to plan the week ahead.",
        ["Votação fechada: {0}"] = "Poll closed: {0}",
        ["Ninguém votou."] = "Nobody voted.",
        ["Ganhou «{0}», com 1 voto."] = "“{0}” won, with 1 vote.",
        ["Ganhou «{0}», com {1} votos."] = "“{0}” won, with {1} votes.",
        ["Empate: {0}"] = "Tie: {0}",
        ["Escreve o nome do artigo."] = "Enter the item’s name.",
        ["A despensa já tem 500 artigos."] = "The pantry already has 500 items.",
        ["pôs {0} artigos da despensa na lista «{1}»"] = "added {0} pantry items to the list “{1}”",
        ["Para gastar até {0}: {1}"] = "Use by {0}: {1}",
        ["Já há 20 contadores nesta casa."] = "This home already has 20 meters.",
        ["Escreve os números do contador, só a parte inteira."] = "Enter the meter’s numbers, whole part only.",
        ["O dia da leitura não pode ser no futuro."] = "The reading date can’t be in the future.",
        ["Já há uma leitura desse dia."] = "There is already a reading for that day.",
        ["Este contador já tem 1000 leituras."] = "This meter already has 1000 readings.",
        ["É menos do que a leitura de {0}. Confirma os números."] = "It’s lower than the reading from {0}. Check the numbers.",
        ["É mais do que a leitura de {0}. Confirma os números."] = "It’s higher than the reading from {0}. Check the numbers.",
        ["Só podes apagar as leituras que escreveste."] = "You can only delete readings you entered.",
        ["Escreve o nome do contador."] = "Enter the meter’s name.",
        ["Só a luz tem mais do que um número."] = "Only electricity has more than one number.",
        ["Escolhe uma data de leitura daqui para a frente."] = "Choose a reading date from now on.",
        ["juntou o contador «{0}»"] = "added the meter “{0}”",
        ["mudou o contador «{0}»"] = "changed the meter “{0}”",
        ["tirou o contador «{0}»"] = "removed the meter “{0}”",
        ["escreveu a leitura de «{0}»"] = "entered the reading for “{0}”",
        ["apagou a leitura de «{0}» de {1}"] = "deleted the reading for “{0}” from {1}",
        ["Está na hora de ler o contador «{0}»"] = "Time to read the “{0}” meter",
        ["Falta a leitura do contador «{0}», de {1}"] = "The “{0}” meter reading from {1} is missing",
        ["Escreve o nome do animal."] = "Enter the pet’s name.",
        ["Já há 30 animais nesta casa."] = "This home already has 30 pets.",
        ["Já há 50 cuidados marcados para este animal."] = "This pet already has 50 care items.",
        ["Alguém já marcou isto como feito."] = "Someone has already marked this as done.",
        ["Diz o que se fez."] = "Say what was done.",
        ["A data não pode ser no futuro."] = "The date cannot be in the future.",
        ["juntou o animal «{0}»"] = "added the pet “{0}”",
        ["mudou os dados de «{0}»"] = "changed the details of “{0}”",
        ["tirou o animal «{0}»"] = "removed the pet “{0}”",
        ["marcou «{0}» como feito ({1})"] = "marked “{0}” as done ({1})",
        ["{0}: «{1}» daqui a {2} dias"] = "{0}: “{1}” in {2} days",
        ["{0}: «{1}» é amanhã"] = "{0}: “{1}” is tomorrow",
        ["{0}: «{1}» é hoje"] = "{0}: “{1}” is today",
        ["{0}: «{1}» está por fazer desde ontem"] = "{0}: “{1}” has been due since yesterday",
        ["{0}: «{1}» está por fazer há {2} dias"] = "{0}: “{1}” has been due for {2} days",
        ["Escreve o nome do contacto."] = "Enter the contact’s name.",
        ["registou «{0}» ({1})"] = "recorded “{0}” ({1})",
        ["mudou a despesa «{0}»"] = "changed the expense “{0}”",
        ["apagou a despesa «{0}»"] = "deleted the expense “{0}”",
        ["registou um acerto de {0}"] = "recorded a settlement of {0}",
        ["apagou um acerto de {0}"] = "deleted a settlement of {0}",
        ["Confirma quem pagou e entre quem se divide: têm de ser pessoas da casa e as partes têm de somar o total."] =
            "Check who paid and who shares it: they must be household members and the shares must add up to the total.",
        ["Bacalhau à Brás"] = "Bacalhau à Brás (salt cod with eggs and potatoes)",
        ["Arroz de pato"] = "Duck rice",
        ["Caldo verde"] = "Caldo verde (kale soup)",
        ["Frango assado com batatas"] = "Roast chicken with potatoes",
        ["Esparguete à bolonhesa"] = "Spaghetti bolognese",
        ["Sopa de legumes"] = "Vegetable soup",
        ["Douradas grelhadas com salada"] = "Grilled sea bream with salad",
        ["Feijoada"] = "Feijoada (bean stew)",
        ["Omelete com salada"] = "Omelette with salad",
        ["Tostas mistas"] = "Ham and cheese toasties",
        ["Peixe"] = "Fish",
        ["Carne"] = "Meat",
        ["Sopa"] = "Soup",
        ["Massa"] = "Pasta",
        ["Rápido"] = "Quick",
        ["Vegetariano"] = "Vegetarian",
        ["Bacalhau desfiado"] = "Shredded salt cod",
        ["Batata palha"] = "Matchstick potato crisps",
        ["Ovos"] = "Eggs",
        ["Cebola"] = "Onion",
        ["Azeitonas"] = "Olives",
        ["Salsa"] = "Parsley",
        ["Pato"] = "Duck",
        ["Chouriço"] = "Chouriço sausage",
        ["Arroz"] = "Rice",
        ["Laranja"] = "Orange",
        ["Couve galega"] = "Collard greens",
        ["Batata"] = "Potatoes",
        ["Alho"] = "Garlic",
        ["Frango"] = "Chicken",
        ["Limão"] = "Lemon",
        ["Esparguete"] = "Spaghetti",
        ["Carne picada"] = "Minced meat",
        ["Polpa de tomate"] = "Tomato passata",
        ["Queijo ralado"] = "Grated cheese",
        ["Cenoura"] = "Carrots",
        ["Abóbora"] = "Pumpkin",
        ["Courgette"] = "Courgette",
        ["Douradas"] = "Sea bream",
        ["Alface"] = "Lettuce",
        ["Tomate"] = "Tomatoes",
        ["Feijão encarnado"] = "Red kidney beans",
        ["Entrecosto"] = "Pork ribs",
        ["Queijo"] = "Cheese",
        ["Pão de forma"] = "Sliced bread",
        ["Fiambre"] = "Ham",
        ["Manteiga"] = "Butter",
        ["1 pacote"] = "1 pack",
        ["1 frasco"] = "1 jar",
        ["1 molho"] = "1 bunch",
        ["2 dentes"] = "2 cloves",
        ["4 dentes"] = "4 cloves",
        ["1 lata"] = "1 can",
        ["2 latas"] = "2 cans",
        ["É a tua vez: {0}"] = "It's your turn: {0}",
        ["{0} fez: {1}"] = "{0} did: {1}",
        ["Com foto. Vê no histórico das tarefas."] = "With a photo. See it in the chore history.",
        ["Prazo: {0}"] = "Due: {0}",
        ["Faz outra vez: {0}"] = "Do it again: {0}",
        ["Não foi aceite, os {0} pontos não contam."] = "It wasn't accepted; the {0} points don't count.",
        ["Não foi aceite."] = "It wasn't accepted.",
        ["Esta tarefa precisa de uma foto do trabalho feito."] = "This chore needs a photo of the finished work.",
        ["Esta foto não serve: envia outra."] = "This photo can't be used: send another one.",
        ["Esta tarefa já está concluída."] = "This chore is already done.",
        ["Esta tarefa está atribuída a outra pessoa."] = "This chore is assigned to someone else.",
        ["O responsável e a rotação têm de ser membros desta casa."] =
            "The person responsible and the rotation must be members of this household.",
        ["Cada membro só pode aparecer uma vez na rotação."] = "Each member can only appear once in the rotation.",
        ["A rotação só faz sentido em tarefas que se repetem."] = "Rotation only makes sense for repeating chores.",
        ["Uma rotina tem no máximo {0} passos."] = "A routine has at most {0} steps.",
        ["Cada passo tem no máximo 100 letras."] = "Each step can have at most 100 characters.",
        ["A foto tem de ter no máximo 5 MB."] = "The photo can be at most 5 MB.",
        ["Isto não parece uma foto (JPEG, PNG ou WebP)."] = "This doesn't look like a photo (JPEG, PNG or WebP).",
        ["Esta tarefa já não foi aceite."] = "This chore has already been rejected.",

        // Permissões
        ["Não tens permissão para esta ação neste agregado."] = "You don't have permission to do this in this household.",
        ["Não tens permissão para isto em Compras."] = "You don't have permission for this in Shopping.",
        ["Não tens permissão para isto em Tarefas."] = "You don't have permission for this in Chores.",
        ["Não tens permissão para isto em Calendário."] = "You don't have permission for this in Calendar.",
        ["Não tens permissão para isto em Recompensas."] = "You don't have permission for this in Rewards.",
        ["O administrador tem sempre acesso a tudo."] = "The admin always has access to everything.",
        ["Esse acesso não existe."] = "That access level doesn't exist.",
        ["Essa área não existe."] = "That area doesn't exist.",
        ["Não pertences a este agregado."] = "You're not a member of this household.",

        // Casas, membros e ausências
        ["Só podes marcar as tuas ausências."] = "You can only set your own absences.",
        ["Só quem gere as tarefas marca ou cancela as ausências dos outros."] =
            "Only people who manage chores can set or cancel other people's absences.",
        ["As ausências das crianças são marcadas por um adulto da casa."] = "Children's absences are set by an adult in the household.",
        ["Já está marcada uma ausência nesses dias."] = "An absence is already set for those days.",
        ["vai estar fora de {0} a {1}"] = "will be away from {0} to {1}",
        ["marcou a ausência de {0} de {1} a {2}"] = "set {0}'s absence from {1} to {2}",
        ["cancelou a sua ausência"] = "cancelled their absence",
        ["cancelou a ausência de {0}"] = "cancelled {0}'s absence",
        ["mudou as permissões dos Adultos"] = "changed the Adults' permissions",
        ["mudou as permissões das Crianças"] = "changed the Children's permissions",
        ["mudou as permissões dos Convidados"] = "changed the Guests' permissions",
        ["mudou o PIN de {0}"] = "changed {0}'s PIN",
        ["terminou as sessões de {0}"] = "signed {0} out on every device",
        ["renovou o código da família"] = "renewed the family code",
        ["anulou o convite {0}"] = "cancelled the invite {0}",
        ["Esse papel não existe."] = "That role doesn't exist.",
        ["Não se convida para administrador: depois de a pessoa entrar, usa «Passar a administração»."] =
            "You can't invite someone as admin: once they've joined, use “Hand over administration”.",
        ["O convite pode servir para 1 a 50 pessoas."] = "The invite can be used by 1 to 50 people.",
        ["A data de nascimento não pode ser no futuro, e um perfil de criança é para quem tem menos de 18 anos."] =
            "The date of birth can't be in the future, and a child profile is for people under 18.",
        ["Escolhe um membro desta casa."] = "Choose a member of this household.",
        ["Indica até quando (no máximo um ano, e não antes do primeiro dia)."] =
            "Choose until when (at most a year, and not before the first day).",
        ["Essa ausência já acabou."] = "That absence has already ended.",
        ["Só podes cancelar as tuas ausências."] = "You can only cancel your own absences.",
        ["criou o perfil de criança de {0}"] = "created a child profile for {0}",
        ["O PIN tem de ter 4 a 6 algarismos."] = "The PIN must have 4 to 6 digits.",
        ["Fuso horário desconhecido (usa um nome IANA, ex.: Europe/Lisbon)."] =
            "Unknown time zone (use an IANA name, e.g. Europe/London).",
        ["Esse modelo de casa não existe."] = "That household template doesn't exist.",
        ["O convite tem de ser válido entre 1 e 30 dias."] = "The invite must be valid for 1 to 30 days.",
        ["Convite inválido ou expirado."] = "Invalid or expired invite.",
        ["entrou na casa"] = "joined the household",
        ["saiu da casa"] = "left the household",
        ["tirou {0} da casa"] = "removed {0} from the household",
        ["passou a administração a {0}"] = "handed administration to {0}",
        ["mudou o papel de {0} para Administrador"] = "changed {0}'s role to Admin",
        ["mudou o papel de {0} para Adulto"] = "changed {0}'s role to Adult",
        ["mudou o papel de {0} para Criança"] = "changed {0}'s role to Child",
        ["mudou o papel de {0} para Convidado"] = "changed {0}'s role to Guest",
        ["Os perfis de criança não podem criar nem juntar-se a outras casas."] =
            "Child profiles can't create or join other households.",
        ["Um perfil de criança é sempre Criança. Para outro papel, a pessoa precisa de conta própria."] =
            "A child profile is always a Child. For another role, the person needs their own account.",
        ["Para saíres da casa, usa a opção Sair desta casa."] = "To leave the household, use the Leave this household option.",
        ["Pede a um adulto da casa para tirar o teu perfil."] = "Ask an adult in the household to remove your profile.",
        ["Antes de saíres, passa a administração da casa a outra pessoa."] =
            "Before you leave, hand over the household administration to someone else.",
        ["A administração só pode passar para alguém com conta própria."] =
            "Administration can only be handed to someone with their own account.",
        ["A casa precisa de pelo menos um administrador. Passa a administração a outra pessoa primeiro."] =
            "The household needs at least one admin. Hand over administration to someone else first.",

        // Modelos de casa
        ["Família com crianças"] = "Family with children",
        ["Rotinas da manhã e da noite para os mais novos, tarefas da casa com pontos e recompensas para trocar."] =
            "Morning and evening routines for the little ones, household chores with points, and rewards to trade them for.",
        ["Casal"] = "Couple",
        ["As tarefas da casa a dividir por dois e a lista do supermercado."] =
            "Household chores split between two, and the supermarket list.",
        ["Casa partilhada"] = "Shared house",
        ["Para quem divide casa com amigos ou colegas: as limpezas das zonas comuns e a lista das compras comuns."] =
            "For people sharing a home with friends or flatmates: cleaning the common areas and a shared shopping list.",
        ["Cuidar dos pais ou avós"] = "Caring for parents or grandparents",
        ["A medicação, as compras e as visitas organizadas entre a família."] =
            "Medication, shopping and visits organised across the family.",
        ["Começar do zero"] = "Start from scratch",
        ["Uma casa vazia: crias tu as listas e as tarefas."] = "An empty household: you create the lists and chores.",
        ["Supermercado"] = "Supermarket",
        ["Farmácia"] = "Pharmacy",
        ["Compras da casa"] = "House shopping",
        ["Compras para os pais"] = "Shopping for the parents",
        ["Rotina da manhã"] = "Morning routine",
        ["Rotina da noite"] = "Evening routine",
        ["Lavar os dentes"] = "Brush teeth",
        ["Vestir"] = "Get dressed",
        ["Fazer a cama"] = "Make the bed",
        ["Arrumar os brinquedos"] = "Tidy up the toys",
        ["Vestir o pijama"] = "Put on pyjamas",
        ["Pôr a mesa"] = "Set the table",
        ["Tirar o lixo"] = "Take out the rubbish",
        ["Aspirar a casa"] = "Vacuum the house",
        ["Lavar a roupa"] = "Do the laundry",
        ["Limpar a casa de banho"] = "Clean the bathroom",
        ["Regar as plantas"] = "Water the plants",
        ["Tirar o lixo e a reciclagem"] = "Take out the rubbish and recycling",
        ["Limpar a cozinha"] = "Clean the kitchen",
        ["Aspirar as zonas comuns"] = "Vacuum the common areas",
        ["Preparar a caixa dos medicamentos"] = "Fill the pill organiser",
        ["Fazer as compras dos pais"] = "Do the parents' shopping",
        ["Visita"] = "Visit",
        ["Telefonar a saber como estão"] = "Call to see how they are",
        ["Escolher o filme de sexta"] = "Pick Friday's film",
        ["Meia hora extra de ecrã"] = "Half an hour of extra screen time",
        ["Um passeio especial"] = "A special outing",

        // Avisos
        ["Kubico: {0} novidades"] = "Kubico: {0} updates",
        ["{0} e mais {1}"] = "{0} and {1} more",
        ["Indica quando começam e quando acabam as horas de silêncio (horas diferentes)."] =
            "Choose when quiet hours start and end (different times).",
        ["Fuso horário desconhecido."] = "Unknown time zone.",

        // Recompensas e mesada
        ["criou a recompensa «{0}»"] = "created the reward “{0}”",
        ["mudou a recompensa «{0}»"] = "changed the reward “{0}”",
        ["apagou a recompensa «{0}»"] = "deleted the reward “{0}”",
        ["Faltam {0} pontos para esta recompensa."] = "You need {0} more points for this reward.",
        ["Os pontos de {0} já não chegam para este pedido."] = "{0} no longer has enough points for this request.",
        ["pediu «{0}»"] = "asked for “{0}”",
        ["aprovou «{0}» a {1}"] = "approved “{0}” for {1}",
        ["recusou «{0}» a {1}"] = "declined “{0}” for {1}",
        ["cancelou o pedido «{0}»"] = "cancelled the request “{0}”",
        ["cancelou o pedido «{0}» de {1}"] = "cancelled {1}'s request “{0}”",
        ["definiu a mesada de {0}"] = "set {0}'s allowance",
        ["acabou com a mesada de {0}"] = "stopped {0}'s allowance",
        ["pagou a mesada de {0}: {1},{2} €"] = "paid {0}'s allowance: €{1}.{2}",
        ["pagou o resto da mesada de {0}: {1},{2} €"] = "paid the rest of {0}'s allowance: €{1}.{2}",
        ["anulou um pagamento da mesada de {0}"] = "cancelled a payment of {0}'s allowance",
        ["Recebeste o resto da mesada: {0},{1} €"] = "You got the rest of your allowance: €{0}.{1}",
        ["{0} pediu: {1}"] = "{0} asked for: {1}",
        ["{0} pontos. Aprova ou recusa na app."] = "{0} points. Approve or decline in the app.",
        ["Aprovado: {0}"] = "Approved: {0}",
        ["Recusado: {0}"] = "Declined: {0}",
        ["Aproveita!"] = "Enjoy!",
        ["Os pontos voltaram para ti."] = "Your points have been returned.",
        ["Só quem fez o pedido, ou um adulto, o pode cancelar."] =
            "Only the person who made the request, or an adult, can cancel it.",
        ["Este pedido já foi decidido."] = "This request has already been decided.",
        ["Escolhe semanal ou mensal."] = "Choose weekly or monthly.",
        ["Esse período não é desta mesada."] = "That period isn't part of this allowance.",
        ["Esse período já está pago."] = "That period has already been paid.",
        ["Recebeste a mesada: {0},{1} €"] = "You got your allowance: €{0}.{1}",
        ["Com 1 tarefa feita."] = "With 1 chore done.",
        ["Com {0} tarefas feitas."] = "With {0} chores done.",

        // Compras
        ["Este código de barras não é válido."] = "This barcode isn't valid.",
        ["Não foi possível procurar o produto agora. Escreve o nome à mão."] =
            "Couldn't look up the product right now. Type the name in.",
        ["Não conhecemos este produto. Escreve o nome: fica guardado para a próxima vez."] =
            "We don't know this product. Type its name: it'll be saved for next time.",
        ["criou a lista «{0}»"] = "created the list “{0}”",
        ["apagou a lista «{0}»"] = "deleted the list “{0}”",
        ["Este artigo já existe noutra lista."] = "This item already exists in another list.",
        ["O nome é obrigatório."] = "The name is required.",
        ["pôs «{0}» na lista «{1}»"] = "added “{0}” to the list “{1}”",
        ["marcou «{0}» como comprado"] = "marked “{0}” as bought",
        ["tirou «{0}» da lista «{1}»"] = "removed “{0}” from the list “{1}”",
        ["limpou 1 artigo comprado da lista «{0}»"] = "cleared 1 bought item from the list “{0}”",
        ["limpou {0} artigos comprados da lista «{1}»"] = "cleared {0} bought items from the list “{1}”",

        // Casa inteligente
        [Home.HomeAssistantException.Unreachable] = "Couldn't connect to Home Assistant. Check the address and the token.",
        ["Este servidor não liga a endereços da rede local. Usa o endereço público do Home Assistant (por exemplo o do Nabu Casa)."] =
            "This server doesn't connect to local network addresses. Use Home Assistant's public address (for example the Nabu Casa one).",
        ["Escreve o endereço completo do Home Assistant (por exemplo http://192.168.1.50:8123)."] =
            "Write the full Home Assistant address (for example http://192.168.1.50:8123).",
        ["Não encontrei esse endereço."] = "Couldn't find that address.",
        ["Esse endereço não pode ser usado."] = "That address can't be used.",
        ["A casa já tem o máximo de regras (50)."] = "The household already has the maximum number of rules (50).",
        ["Escolhe uma entidade do Home Assistant (por exemplo sensor.maquina_de_lavar)."] =
            "Choose a Home Assistant entity (for example sensor.washing_machine).",
        ["A pessoa escolhida não é desta casa."] = "The person you chose isn't in this household.",
        ["A casa ainda não está ligada ao Home Assistant."] = "The household isn't connected to Home Assistant yet.",
        ["O token do Home Assistant tem de voltar a ser escrito."] = "The Home Assistant token has to be entered again.",
        ["ligou a casa ao Home Assistant"] = "connected the household to Home Assistant",
        ["desligou a casa do Home Assistant"] = "disconnected the household from Home Assistant",
        ["criou a regra «{0}» da casa inteligente"] = "created the smart home rule “{0}”",
        ["a casa inteligente criou a tarefa «{0}»"] = "the smart home created the chore “{0}”",

        // Fotografia de perfil
        ["Os perfis das crianças usam um emoji em vez de fotografia."] = "Children's profiles use an emoji instead of a photo.",

        // Assistente
        ["O assistente não está disponível para as crianças."] = "The assistant isn't available for children.",
        ["O assistente não está disponível neste servidor."] = "The assistant isn't available on this server.",
        ["O assistente está desligado nesta casa."] = "The assistant is turned off in this household.",
        ["Escreve o que queres ou junta uma fotografia ou um PDF."] = "Write what you want or attach a photo or a PDF.",
        ["A casa já usou todos os pedidos ao assistente de hoje. Volta a tentar amanhã."] =
            "The household has used all of today's assistant requests. Try again tomorrow.",
        ["Já fizeste todos os pedidos ao assistente de hoje. Volta a tentar amanhã."] =
            "You have used all your assistant requests for today. Try again tomorrow.",
        ["O assistente já atingiu o limite de hoje. Volta a tentar amanhã."] =
            "The assistant has reached today's limit. Try again tomorrow.",
        ["O assistente demorou demasiado. Tenta com menos páginas ou um pedido mais curto."] =
            "The assistant took too long. Try fewer pages or a shorter request.",
        ["A resposta ficou demasiado comprida. Pede menos coisas de cada vez ou envia menos páginas."] =
            "The answer was too long. Ask for fewer things at a time or send fewer pages.",
        ["O assistente respondeu algo que não se percebe. Tenta escrever o pedido de outra forma."] =
            "The assistant's answer couldn't be understood. Try wording the request differently.",
        ["O PDF tem demasiadas páginas (máximo 40)."] = "The PDF has too many pages (maximum 40).",
        ["Este pedido já foi usado noutra casa."] = "This request was already used in another household.",
        ["O assistente não respondeu. Tenta outra vez daqui a pouco."] = "The assistant didn't respond. Try again in a moment.",
        ["O ficheiro é demasiado grande."] = "The file is too large.",
        ["O ficheiro não é válido."] = "The file isn't valid.",
        ["Só se aceitam fotografias (JPEG, PNG ou WebP) e PDF."] = "Only photos (JPEG, PNG or WebP) and PDFs are accepted.",
        ["ligou o assistente"] = "turned on the assistant",
        ["desligou o assistente"] = "turned off the assistant",

        // Ajuda e sugestões
        ["Já enviaste muitas mensagens hoje. Obrigado! Tenta outra vez amanhã."] =
            "You've sent a lot of messages today. Thank you! Try again tomorrow.",
        ["Só quem mantém o Kubico vê as mensagens recebidas."] = "Only the people who maintain Kubico can see received messages.",
    };

    private static readonly Dictionary<string, string> Exact =
        Catalog.Where(e => !Placeholder().IsMatch(e.Key)).ToDictionary(e => e.Key, e => e.Value);

    /// <summary>Os textos com partes variáveis, dos mais específicos (mais texto fixo) para os mais gerais.</summary>
    private static readonly Pattern[] Patterns =
    [
        .. Catalog.Where(e => Placeholder().IsMatch(e.Key))
            .Select(e => new Pattern(e.Key, e.Value))
            .OrderByDescending(p => p.FixedLength),
    ];

    [GeneratedRegex(@"\{(\*?)(\d+)\}")]
    private static partial Regex Placeholder();

    private sealed class Pattern
    {
        private readonly string _english;
        private readonly HashSet<int> _translated = [];

        public Pattern(string portuguese, string english)
        {
            _english = english;
            var regex = new StringBuilder("^");
            var last = 0;
            foreach (Match m in Placeholder().Matches(portuguese))
            {
                regex.Append(Regex.Escape(portuguese[last..m.Index]));
                var index = int.Parse(m.Groups[2].Value, System.Globalization.CultureInfo.InvariantCulture);
                regex.Append($"(?<p{index}>.+?)");
                if (m.Groups[1].Value == "*")
                {
                    _translated.Add(index);
                }

                FixedLength += m.Index - last;
                last = m.Index + m.Length;
            }

            regex.Append(Regex.Escape(portuguese[last..])).Append('$');
            FixedLength += portuguese.Length - last;
            Regex = new Regex(regex.ToString(), RegexOptions.Singleline | RegexOptions.CultureInvariant | RegexOptions.Compiled);
        }

        public Regex Regex { get; }

        public int FixedLength { get; }

        public string Format(Match match, string language) => Placeholder().Replace(_english, m =>
        {
            var index = int.Parse(m.Groups[2].Value, System.Globalization.CultureInfo.InvariantCulture);
            var value = match.Groups[$"p{index}"].Value;
            return _translated.Contains(index) ? Translate(value, language) : value;
        });
    }
}
