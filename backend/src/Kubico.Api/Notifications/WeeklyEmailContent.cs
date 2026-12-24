using System.Globalization;
using System.Text;
using Kubico.Api.Common;

namespace Kubico.Api.Notifications;

/// <summary>Uma linha do resumo: a etiqueta (a hora ou o que é) e o texto, já na língua de quem o recebe.</summary>
public sealed record WeekLine(string Tag, string Text);

public sealed record WeekDay(DateOnly Date, IReadOnlyList<WeekLine> Lines);

/// <summary>O que uma pessoa tem numa casa nos 7 dias a partir de <paramref name="From"/>.</summary>
public sealed record WeekAhead(
    string PersonName, string HouseholdName, DateOnly From, IReadOnlyList<WeekLine> Overdue, IReadOnlyList<WeekDay> Days, int DoneLastWeek)
{
    public bool IsEmpty => Overdue.Count == 0 && Days.Count == 0;
}

/// <summary>
/// O resumo semanal como email: em HTML (estilos em cada elemento, que é o que os programas de email aceitam) e em texto
/// simples. Tudo o que vem das pessoas é escapado.
/// </summary>
public static class WeeklyEmailContent
{
    private static readonly CultureInfo Portuguese = CultureInfo.GetCultureInfo("pt-PT");
    private static readonly CultureInfo English = CultureInfo.GetCultureInfo("en-GB");

    public static EmailMessage Compose(string to, WeekAhead week, string language, string? unsubscribeUrl)
    {
        string T(string text) => Texts.Translate(text, language);
        // Uma quebra de linha no nome não pode mexer nos cabeçalhos do email.
        var household = string.Concat(week.HouseholdName.Select(c => char.IsControl(c) ? ' ' : c));
        var title = Texts.Format(language, "A tua semana em {0}", household);
        var intro = Texts.Format(language, "Olá, {0}! É isto que tens de {1} a {2}.",
            week.PersonName, ShortDate(week.From, language), ShortDate(week.From.AddDays(6), language));
        var done = week.DoneLastWeek switch
        {
            0 => null,
            1 => T("Na semana que passou, a casa fez 1 tarefa."),
            var n => Texts.Format(language, "Na semana que passou, a casa fez {0} tarefas.", n),
        };
        var free = week.IsEmpty ? T("Nada marcado: uma semana livre.") : null;
        var why = T("Recebes este email porque o ligaste nas preferências dos avisos do Kubico.");

        List<(string Heading, IReadOnlyList<WeekLine> Lines, bool Late)> blocks =
            [.. week.Days.Select(d => (LongDate(d.Date, language), d.Lines, false))];
        if (week.Overdue.Count > 0)
        {
            blocks.Insert(0, (T("Por fazer"), week.Overdue, true));
        }

        return new EmailMessage(
            to, title,
            PlainText(intro, blocks, [free, done], why, T("Deixar de receber"), unsubscribeUrl),
            HtmlBody(language, title, intro, blocks, [free, done], why, T("Deixar de receber"), unsubscribeUrl),
            unsubscribeUrl);
    }

    private static string PlainText(
        string intro, IEnumerable<(string Heading, IReadOnlyList<WeekLine> Lines, bool Late)> blocks, string?[] notes, string why,
        string stop, string? unsubscribeUrl)
    {
        var text = new StringBuilder(intro).Append("\n\n");
        foreach (var (heading, lines, _) in blocks)
        {
            text.Append(heading).Append('\n');
            foreach (var line in lines)
            {
                text.Append("- ").Append(line.Tag).Append(": ").Append(line.Text).Append('\n');
            }

            text.Append('\n');
        }

        foreach (var note in notes.OfType<string>())
        {
            text.Append(note).Append("\n\n");
        }

        text.Append("--\n").Append(why);
        if (unsubscribeUrl is not null)
        {
            text.Append('\n').Append(stop).Append(": ").Append(unsubscribeUrl);
        }

        return text.Append('\n').ToString();
    }

    private static string HtmlBody(
        string language, string title, string intro, IEnumerable<(string Heading, IReadOnlyList<WeekLine> Lines, bool Late)> blocks,
        string?[] notes, string why, string stop, string? unsubscribeUrl)
    {
        static string H(string text) => WebPage.Html(text);
        var body = new StringBuilder();
        foreach (var (heading, lines, late) in blocks)
        {
            // O atraso é um aviso (âmbar), nunca vermelho.
            var color = late ? "#8a5a00" : "#3d5a80";
            body.Append($"""<h2 style="margin:24px 0 8px;font-size:17px;color:{color}">{H(heading)}</h2>""")
                .Append("""<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse">""");
            foreach (var line in lines)
            {
                body.Append("<tr>")
                    .Append($"""<td valign="top" style="width:92px;padding:6px 12px 6px 0;color:#5a6472;font-size:15px">{H(line.Tag)}</td>""")
                    .Append($"""<td valign="top" style="padding:6px 0;font-size:15px">{H(line.Text)}</td>""")
                    .Append("</tr>\n");
            }

            body.Append("</table>\n");
        }

        foreach (var note in notes.OfType<string>())
        {
            body.Append($"""<p style="margin:24px 0 0;font-size:15px">{H(note)}</p>""").Append('\n');
        }

        var link = unsubscribeUrl is null
            ? ""
            : $"""<br><a href="{H(unsubscribeUrl)}" style="color:#3d5a80">{H(stop)}</a>""";
        return $"""
            <!doctype html>
            <html lang="{(language == Texts.English ? "en" : "pt-PT")}">
            <head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>{H(title)}</title></head>
            <body style="margin:0;padding:24px 12px;background:#f6f4ef;color:#1b2430;font-family:system-ui,-apple-system,'Segoe UI',Arial,sans-serif;line-height:1.45">
            <table role="presentation" align="center" width="100%" cellpadding="0" cellspacing="0" style="max-width:560px;margin:0 auto">
            <tr><td style="padding:24px;background:#fffdf8;border-top:6px solid #e07a5f;border-radius:12px">
            <h1 style="margin:0 0 8px;font-size:22px;color:#1b2430">{H(title)}</h1>
            <p style="margin:0;font-size:15px">{H(intro)}</p>
            {body}</td></tr>
            <tr><td style="padding:16px 24px;font-size:13px;color:#5a6472">{H(why)}{link}</td></tr>
            </table>
            </body>
            </html>
            """;
    }

    /// <summary>"Segunda-feira, 28 de dezembro" / "Monday, 28 December".</summary>
    private static string LongDate(DateOnly date, string language)
    {
        var text = language == Texts.English
            ? date.ToString("dddd, d MMMM", English)
            : date.ToString("dddd, d 'de' MMMM", Portuguese);
        return char.ToUpperInvariant(text[0]) + text[1..];
    }

    private static string ShortDate(DateOnly date, string language) =>
        language == Texts.English ? date.ToString("d MMMM", English) : date.ToString("d 'de' MMMM", Portuguese);
}
