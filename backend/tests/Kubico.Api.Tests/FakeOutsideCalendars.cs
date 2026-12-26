using System.Collections.Concurrent;
using Kubico.Api.Calendar;

namespace Kubico.Api.Tests;

/// <summary>Os calendários de fora dos testes: cada endereço devolve o texto que lhe põem; os outros não se leem.</summary>
public sealed class FakeOutsideCalendars : IOutsideCalendarReader
{
    private readonly ConcurrentDictionary<string, string> _texts = new();

    public ConcurrentQueue<string> Asked { get; } = new();

    public void Set(string url, string? text)
    {
        if (text is null)
        {
            _texts.TryRemove(url, out _);
        }
        else
        {
            _texts[url] = text;
        }
    }

    public Task<OutsideCalendarText> ReadAsync(Uri url, string? etag, CancellationToken ct)
    {
        Asked.Enqueue(url.AbsoluteUri);
        if (!_texts.TryGetValue(url.AbsoluteUri, out var text))
        {
            throw new OutsideCalendarException();
        }

        var tag = $"\"{text.GetHashCode()}\"";
        return Task.FromResult(new OutsideCalendarText(etag == tag ? null : text, tag));
    }

    /// <summary>Um calendário com estes eventos (as linhas de cada VEVENT, sem o UID).</summary>
    public static string Ics(params string[] events) =>
        "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//Escola//PT\r\n"
        + string.Concat(events.Select((e, i) =>
            $"BEGIN:VEVENT\r\n{(e.Contains("UID:", StringComparison.Ordinal) ? "" : $"UID:{i}@escola\r\n")}{e.ReplaceLineEndings("\r\n")}\r\nEND:VEVENT\r\n"))
        + "END:VCALENDAR\r\n";
}
