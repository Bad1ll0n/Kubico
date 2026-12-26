using System.Net;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using Kubico.Api.Calendar.Sync;
using Kubico.Api.Common;
using Kubico.Api.Realtime;
using Kubico.Domain.Calendar;
using Kubico.Domain.Households;
using Kubico.Infrastructure.Persistence;
using Microsoft.AspNetCore.DataProtection;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Calendar;

/// <summary>O texto lido; null se não mudou desde o <c>ETag</c> dado.</summary>
public sealed record OutsideCalendarText(string? Text, string? ETag);

/// <summary>Não se leu, seja porque razão for: a mensagem é sempre a mesma, para não servir para ver o que há na rede.</summary>
public sealed class OutsideCalendarException() : Exception(Unreadable)
{
    public const string Unreadable =
        "Não consegui ler esse calendário. Confirma que é o endereço de subscrição (costuma acabar em .ics) e que continua ativo.";
}

/// <summary>Vai buscar um calendário a um endereço que alguém deu.</summary>
public interface IOutsideCalendarReader
{
    Task<OutsideCalendarText> ReadAsync(Uri url, string? etag, CancellationToken ct);
}

/// <summary>
/// O endereço vem de quem usa a app e é o servidor que lhe faz o pedido. A ligação passa pelo mesmo filtro da casa
/// inteligente (<see cref="Home.HomeAssistantNetwork"/>), sempre sem rede privada, e cada redirecionamento segue-se à mão
/// e volta a ser verificado. O endereço é um segredo: nunca vai para os registos.
/// </summary>
public sealed class OutsideCalendarReader(HttpClient http) : IOutsideCalendarReader
{
    public const int MaxBytes = 5 * 1024 * 1024;
    private const int MaxRedirects = 4;

    public async Task<OutsideCalendarText> ReadAsync(Uri url, string? etag, CancellationToken ct)
    {
        try
        {
            for (var hop = 0; hop <= MaxRedirects; hop++)
            {
                using var request = new HttpRequestMessage(HttpMethod.Get, url);
                request.Headers.UserAgent.Add(new ProductInfoHeaderValue("Kubico", "1.0"));
                request.Headers.Accept.ParseAdd("text/calendar, */*;q=0.5");
                if (etag is not null && EntityTagHeaderValue.TryParse(etag, out var known))
                {
                    request.Headers.IfNoneMatch.Add(known);
                }

                using var response = await http.SendAsync(request, HttpCompletionOption.ResponseContentRead, ct);
                if (response.StatusCode is HttpStatusCode.NotModified && etag is not null)
                {
                    return new OutsideCalendarText(null, etag);
                }

                if ((int)response.StatusCode is 301 or 302 or 303 or 307 or 308 && response.Headers.Location is { } location)
                {
                    url = new Uri(url, location);
                    if (url.Scheme is not ("http" or "https") || !string.IsNullOrEmpty(url.UserInfo))
                    {
                        break;
                    }

                    continue;
                }

                if (!response.IsSuccessStatusCode)
                {
                    break;
                }

                // Sempre UTF-8 (RFC 5545), diga o que disser o servidor.
                var text = Encoding.UTF8.GetString(await response.Content.ReadAsByteArrayAsync(ct)).TrimStart('\uFEFF');
                return text.TrimStart().StartsWith("BEGIN:VCALENDAR", StringComparison.OrdinalIgnoreCase)
                    ? new OutsideCalendarText(text, response.Headers.ETag?.ToString())
                    : throw new OutsideCalendarException();
            }
        }
        catch (Exception e) when (e is HttpRequestException or TaskCanceledException or UriFormatException or IOException
            && !ct.IsCancellationRequested)
        {
            // Sem a exceção original: a mensagem dela pode levar o endereço.
        }

        throw new OutsideCalendarException();
    }
}

/// <summary>Ler, calcular e guardar as ocorrências dos calendários de fora.</summary>
public class OutsideCalendarService(
    KubicoDbContext db, IOutsideCalendarReader reader, IDataProtectionProvider protection, HouseholdNotifier notifier,
    TimeProvider clock, ILogger<OutsideCalendarService> logger)
{
    /// <summary>O que se guarda no máximo de cada calendário (o mais perto de hoje).</summary>
    public const int MaxOccurrences = 3000;

    /// <summary>De quanto em quanto tempo se refaz a janela, mesmo sem nada mudar.</summary>
    private static readonly TimeSpan ReexpandAfter = TimeSpan.FromDays(20);

    private const string Purpose = "Kubico.OutsideCalendar.Url";

    private readonly IDataProtector _protector = protection.CreateProtector(Purpose);

    public string Protect(Uri url) => _protector.Protect(url.AbsoluteUri);

    /// <summary>O endereço decifrado (para o ler e para a exportação de quem o juntou); null se já não se consegue.</summary>
    public static string? UrlOf(OutsideCalendar calendar, IDataProtectionProvider protection)
    {
        try
        {
            return protection.CreateProtector(Purpose).Unprotect(calendar.ProtectedUrl);
        }
        catch (CryptographicException)
        {
            return null;
        }
    }

    /// <summary>webcal:// é o mesmo que https://; o resto tem de ser http(s), sem utilizador nem palavra-passe.</summary>
    public static Uri? ParseUrl(string? text)
    {
        var trimmed = text?.Trim() ?? "";
        foreach (var scheme in (string[])["webcal://", "webcals://"])
        {
            if (trimmed.StartsWith(scheme, StringComparison.OrdinalIgnoreCase))
            {
                trimmed = "https://" + trimmed[scheme.Length..];
            }
        }

        return trimmed.Length <= OutsideCalendar.MaxUrl && Uri.TryCreate(trimmed, UriKind.Absolute, out var url)
            && url.Scheme is "http" or "https" && string.IsNullOrEmpty(url.UserInfo) ? url : null;
    }

    /// <summary>Lê os que estão na hora. Um que falhe volta a tentar-se e não impede os outros; devolve quantos leu.</summary>
    public async Task<int> RunAsync(CancellationToken ct)
    {
        var now = clock.GetUtcNow();
        var due = await db.OutsideCalendars.AsNoTracking().Where(c => c.NextCheckAt <= now)
            .OrderBy(c => c.NextCheckAt).Take(200).Select(c => c.Id).ToListAsync(ct);
        var read = 0;
        foreach (var id in due)
        {
            // Reserva-se antes de ler: outra volta (ou um "ler agora") não o lê ao mesmo tempo.
            if (await db.OutsideCalendars.Where(c => c.Id == id && c.NextCheckAt <= now)
                    .ExecuteUpdateAsync(s => s.SetProperty(c => c.NextCheckAt, now + OutsideCalendar.Every), ct) == 0
                || await db.OutsideCalendars.SingleOrDefaultAsync(c => c.Id == id, ct) is not { } calendar)
            {
                continue;
            }

            try
            {
                if (await RefreshAsync(calendar, ct))
                {
                    read++;
                }
            }
            catch (Exception e) when (!ct.IsCancellationRequested)
            {
                // Só o tipo do erro: o texto pode levar o endereço ou o conteúdo.
                logger.LogWarning("Um calendário de fora não se conseguiu guardar ({Error}); volta a tentar-se.", e.GetType().Name);
            }

            db.ChangeTracker.Clear();
        }

        return read;
    }

    /// <summary>Lê um calendário já gravado; false se não se conseguiu (fica anotado desde quando).</summary>
    public async Task<bool> RefreshAsync(OutsideCalendar calendar, CancellationToken ct)
    {
        var now = clock.GetUtcNow();
        try
        {
            var url = UrlOf(calendar, protection) is { } text ? new Uri(text) : throw new OutsideCalendarException();
            var stale = calendar.ExpandedAt is not { } expanded || now - expanded > ReexpandAfter;
            await ApplyAsync(calendar, await reader.ReadAsync(url, stale ? null : calendar.ETag, ct), ct);
            return true;
        }
        catch (OutsideCalendarException)
        {
            // O que já se tinha lido continua à vista, com o aviso de desde quando não se atualiza.
            calendar.FailingSince ??= now;
            await db.SaveChangesAsync(ct);
            return false;
        }
    }

    /// <summary>
    /// Guarda o que se leu (e o próprio calendário, se for novo) numa só transação. A versão do calendário deixa passar só
    /// uma leitura de cada vez, para as ocorrências nunca ficarem repetidas.
    /// </summary>
    public async Task ApplyAsync(OutsideCalendar calendar, OutsideCalendarText read, CancellationToken ct)
    {
        var now = clock.GetUtcNow();
        calendar.ReadAt = now;
        calendar.FailingSince = null;
        calendar.NextCheckAt = now + OutsideCalendar.Every;
        var hash = read.Text is null ? calendar.ContentHash : Hash(read.Text);
        if (read.Text is null || (hash == calendar.ContentHash && calendar.ExpandedAt is { } at && now - at <= ReexpandAfter))
        {
            calendar.ETag = read.ETag;
            await db.SaveChangesAsync(ct);
            return;
        }

        var zone = (await db.Households.AsNoTracking().SingleAsync(h => h.Id == calendar.HouseholdId, ct)).TimeZone;
        var (events, unsupported) = OutsideCalendarParser.Read(read.Text, zone, now);
        (calendar.ETag, calendar.ContentHash, calendar.ExpandedAt, calendar.Unsupported) = (read.ETag, hash, now, unsupported);
        events.ForEach(e => e.CalendarId = calendar.Id);
        db.OutsideEvents.AddRange(events);
        await using (var transaction = await db.Database.BeginTransactionAsync(ct))
        {
            await db.OutsideEvents.Where(e => e.CalendarId == calendar.Id).ExecuteDeleteAsync(ct);
            await db.SaveChangesAsync(ct);
            await transaction.CommitAsync(ct);
        }

        await notifier.OutsideCalendarsChanged(calendar.HouseholdId, calendar.Visibility == EventVisibility.Private ? calendar.OwnerUserId : null);
    }

    private static string Hash(string text) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(text)));
}

/// <summary>Um texto iCalendar de um desconhecido, passado a ocorrências (com limites para tudo).</summary>
internal static class OutsideCalendarParser
{
    private const int MaxEvents = 5000;
    private const int MaxPerEvent = 500;

    /// <summary>Quando já há tantas ocorrências, para-se (guardam-se as <see cref="OutsideCalendarService.MaxOccurrences"/> mais próximas).</summary>
    private const int MaxFound = 20_000;

    public static (List<OutsideEvent> Events, int Unsupported) Read(string text, TimeZoneInfo zone, DateTimeOffset now)
    {
        IcsComponent root;
        try
        {
            root = IcsComponent.Parse(text);
        }
        catch (FormatException)
        {
            throw new OutsideCalendarException();
        }

        var from = now.AddDays(-OutsideCalendar.DaysBehind);
        var to = now.AddDays(OutsideCalendar.DaysAhead);
        var found = new List<OutsideEvent>();
        var unsupported = 0;
        foreach (var group in root.Events.Take(MaxEvents).Select((e, i) => (Event: e, Uid: e.Property("UID")?.Value ?? $"#{i}")).GroupBy(x => x.Uid))
        {
            if (found.Count >= MaxFound)
            {
                break;
            }

            var resource = new IcsComponent("VCALENDAR");
            resource.Children.AddRange(group.Select(x => x.Event));
            if (!resource.Events.Any(e => e.Property("RECURRENCE-ID") is null))
            {
                // Só vieram os dias alterados de uma série: cada um vale por si.
                foreach (var orphan in resource.Children)
                {
                    var alone = new IcsComponent("VCALENDAR");
                    var copy = new IcsComponent("VEVENT");
                    copy.Lines.AddRange(orphan.Lines.Where(l => !l.StartsWith("RECURRENCE-ID", StringComparison.OrdinalIgnoreCase)));
                    alone.Children.Add(copy);
                    unsupported += Add(alone);
                }

                continue;
            }

            unsupported += Add(resource);
        }

        // Um calendário enorme fica com o que está mais perto de hoje.
        return ([.. found.OrderBy(e => Distance(e)).Take(OutsideCalendarService.MaxOccurrences)], unsupported);

        double Distance(OutsideEvent e) =>
            Math.Abs(((e.StartsAt ?? new DateTimeOffset(e.StartDate!.Value.ToDateTime(TimeOnly.MinValue), TimeSpan.Zero)) - now).TotalMinutes);

        // Um evento com datas impossíveis fica de fora; os outros aparecem na mesma.
        int Add(IcsComponent resource)
        {
            try
            {
                return Expand(resource);
            }
            catch (Exception e) when (e is ArgumentException or FormatException or OverflowException or InvalidOperationException)
            {
                return 0;
            }
        }

        int Expand(IcsComponent resource)
        {
            if (string.Equals(resource.Events.First(e => e.Property("RECURRENCE-ID") is null).Property("STATUS")?.Value.Trim(),
                    "CANCELLED", StringComparison.OrdinalIgnoreCase))
            {
                return 0;
            }

            var parts = AppleCalendarProvider.ToExternal("x", resource, zone).ToList();
            var changed = parts.Where(p => p.OriginalDate is not null).Select(p => p.OriginalDate!.Value).ToHashSet();
            var skipped = 0;
            foreach (var part in parts)
            {
                if (part.Data is not { } data || !IsSupported(data))
                {
                    continue;
                }

                skipped += data.UnsupportedRecurrence ? 1 : 0;
                var item = new CalendarEvent { Title = "" };
                if (data.StartDate is { } first)
                {
                    item.SetAllDay(first, data.EndDate ?? first);
                }
                else
                {
                    item.SetTimed(data.StartsAt!.Value.ToUniversalTime(), (data.EndsAt ?? data.StartsAt.Value).ToUniversalTime());
                }

                if (!part.IsOccurrence && !data.UnsupportedRecurrence)
                {
                    item.Recurrence = data.Recurrence;
                    item.ExcludedDates = [.. data.Cancelled, .. changed];
                }

                var title = data.IsPrivate ? null : Short(data.Title) ?? "Sem título";
                found.AddRange(item.Occurrences(from, to, zone).Take(MaxPerEvent).Select(o => new OutsideEvent
                {
                    Title = title,
                    Location = data.IsPrivate ? null : Short(data.Location),
                    StartsAt = o.IsAllDay ? null : o.Start,
                    EndsAt = o.IsAllDay ? null : o.End,
                    StartDate = o.StartDate,
                    EndDate = o.EndDate,
                }));
            }

            return skipped;
        }
    }

    private static bool IsSupported(ExternalEventData data) => data.StartDate is { } day
        ? SupportedDates.IsSupported(day) && (data.EndDate is not { } end || SupportedDates.IsSupported(end))
        : data.StartsAt is { } at && SupportedDates.IsSupported(DateOnly.FromDateTime(at.UtcDateTime))
            && (data.EndsAt is not { } to || SupportedDates.IsSupported(DateOnly.FromDateTime(to.UtcDateTime)));

    /// <summary>Numa linha, sem caracteres de controlo e com 200 letras no máximo.</summary>
    private static string? Short(string? text)
    {
        var clean = new string([.. (text ?? "").Take(400).Select(c => char.IsControl(c) ? ' ' : c)]).Trim();
        if (clean.Length > 200)
        {
            // Sem partir um emoji ao meio: metade de um não se consegue gravar no PostgreSQL.
            clean = clean[..(char.IsHighSurrogate(clean[198]) ? 198 : 199)].TrimEnd() + "…";
        }

        return clean.Length == 0 ? null : clean;
    }
}

/// <summary>Volta a ler os calendários de fora, cada um de 3 em 3 horas (desligável com OutsideCalendars:Enabled).</summary>
public class OutsideCalendarWorker(IServiceScopeFactory scopes, WorkerHealth health, ILogger<OutsideCalendarWorker> logger) : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        var every = TimeSpan.FromMinutes(5);
        health.Expect(WorkerHealth.OutsideCalendars, every);
        using var timer = new PeriodicTimer(every);
        while (await timer.WaitForNextTickAsync(stoppingToken))
        {
            try
            {
                await using var scope = scopes.CreateAsyncScope();
                await scope.ServiceProvider.GetRequiredService<OutsideCalendarService>().RunAsync(stoppingToken);
                health.Succeeded(WorkerHealth.OutsideCalendars);
            }
            catch (Exception e) when (e is not OperationCanceledException)
            {
                logger.LogError("Falha a ler os calendários de fora ({Error}); volta a tentar daqui a 5 minutos.", e.GetType().Name);
                health.Failed(WorkerHealth.OutsideCalendars);
            }
        }
    }
}
