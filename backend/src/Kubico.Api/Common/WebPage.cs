using System.Text;

namespace Kubico.Api.Common;

/// <summary>
/// Uma página simples para o navegador, em vez de JSON: a confirmação de um calendário ligado e deixar de receber o
/// resumo por email. O título e a mensagem vão na língua pedida; os botões (<c>buttons</c>) já vêm em HTML escapado.
/// </summary>
public static class WebPage
{
    public static IResult Show(string language, string title, string message, int statusCode, string buttons = "")
    {
        (title, message) = (Texts.Translate(title, language), Texts.Translate(message, language));
        var html = $$"""
            <!doctype html>
            <html lang="{{(language == Texts.English ? "en" : "pt-PT")}}">
            <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <title>{{Html(title)}} · Kubico</title>
            <style>
            body { font-family: system-ui, sans-serif; max-width: 32rem; margin: 15vh auto; padding: 0 1rem; line-height: 1.5;
                   background: #f6f4ef; color: #1b2430; }
            @media (prefers-color-scheme: dark) { body { background: #161d27; color: #e6eaf0; } }
            h1 { font-size: 1.4rem; }
            button { font: inherit; padding: .5rem 1.2rem; margin-right: .5rem; border-radius: 1.2rem; border: 1px solid #7a665c;
                     background: transparent; color: inherit; }
            button[value=connect] { background: #3d5a80; color: #fff; border-color: #3d5a80; }
            </style>
            </head>
            <body>
            <h1>{{Html(title)}}</h1>
            <p>{{Html(message)}}</p>
            {{buttons}}
            </body>
            </html>
            """;
        return new HtmlPage(html, statusCode);
    }

    /// <summary>Escapa só o que o HTML exige; os acentos vão tal e qual (a página é UTF-8).</summary>
    public static string Html(string text) => text
        .Replace("&", "&amp;")
        .Replace("<", "&lt;")
        .Replace(">", "&gt;")
        .Replace("\"", "&quot;");

    /// <summary>A página, com a sua própria CSP (estilos na página e o formulário só para a própria API).</summary>
    private sealed class HtmlPage(string html, int statusCode) : IResult
    {
        public Task ExecuteAsync(HttpContext http)
        {
            http.Response.Headers.ContentSecurityPolicy =
                "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'";
            return Results.Content(html, "text/html; charset=utf-8", Encoding.UTF8, statusCode).ExecuteAsync(http);
        }
    }
}
