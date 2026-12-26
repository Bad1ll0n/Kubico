using System.Collections.Concurrent;
using Microsoft.Extensions.Diagnostics.HealthChecks;

namespace Kubico.Api.Common;

/// <summary>
/// Quando correu bem, pela última vez, cada trabalho de fundo (lembretes, avisos, limpezas, calendários ligados, casa
/// inteligente). Os trabalhos apanham os próprios erros e continuam, por isso só assim se sabe que um deixou de fazer o
/// que devia: o <see cref="WorkerHealthCheck"/> responde em <c>/health/workers</c> e alguém de fora vigia-o (QO-08).
/// </summary>
public sealed class WorkerHealth(TimeProvider clock, ILogger<WorkerHealth> logger)
{
    public const string Reminders = "Lembretes";
    public const string Notifications = "Avisos";
    public const string Maintenance = "Limpezas";
    public const string CalendarSync = "Calendários ligados";
    public const string SmartHome = "Casa inteligente";
    public const string OutsideCalendars = "Calendários de fora";
    public const string WeeklyEmail = "Resumo por email";

    /// <summary>Um trabalho conta como parado se falhar ou não correr durante três voltas seguidas, e mais este tempo.</summary>
    public static readonly TimeSpan Grace = TimeSpan.FromMinutes(2);

    private readonly ConcurrentDictionary<string, Worker> _workers = new();

    /// <summary>O trabalho arrancou e corre a cada <paramref name="every"/>.</summary>
    public void Expect(string name, TimeSpan every) => _workers[name] = new Worker(every, clock.GetUtcNow());

    /// <summary>Uma volta inteira sem falhas.</summary>
    public void Succeeded(string name)
    {
        if (_workers.TryGetValue(name, out var worker))
        {
            if (worker.Warned)
            {
                logger.LogWarning("{Worker} voltou a funcionar.", name);
            }

            _workers[name] = worker with { LastSuccess = clock.GetUtcNow(), Warned = false };
        }
    }

    /// <summary>Uma volta que falhou, por inteiro ou em parte: não conta como boa.</summary>
    public void Failed(string name)
    {
        if (_workers.TryGetValue(name, out var worker) && Late(worker, clock.GetUtcNow()) && !worker.Warned)
        {
            // Uma vez por paragem, para os registos não se encherem.
            logger.LogCritical("{Worker} não corre bem desde {Since}.", name, worker.LastSuccess ?? worker.StartedAt);
            _workers[name] = worker with { Warned = true };
        }
    }

    /// <summary>Os trabalhos parados e desde quando correram bem (ou arrancaram, se nunca correram).</summary>
    public IReadOnlyList<(string Name, DateTimeOffset Since)> Stalled()
    {
        var now = clock.GetUtcNow();
        return [.. _workers.Where(w => Late(w.Value, now)).Select(w => (w.Key, w.Value.LastSuccess ?? w.Value.StartedAt)).OrderBy(w => w.Key)];
    }

    private static bool Late(Worker worker, DateTimeOffset now) =>
        now - (worker.LastSuccess ?? worker.StartedAt) > worker.Every * 3 + Grace;

    private sealed record Worker(TimeSpan Every, DateTimeOffset StartedAt, DateTimeOffset? LastSuccess = null, bool Warned = false);
}

/// <summary>
/// 503 com os nomes do que parou e desde quando; nunca os erros (podem levar dados). Fica fora do "pronto": um lembrete
/// parado não pode tirar a API do ar.
/// </summary>
public sealed class WorkerHealthCheck(WorkerHealth workers) : IHealthCheck
{
    public Task<HealthCheckResult> CheckHealthAsync(HealthCheckContext context, CancellationToken cancellationToken = default)
    {
        var stalled = workers.Stalled();
        return Task.FromResult(stalled.Count == 0
            ? HealthCheckResult.Healthy()
            : HealthCheckResult.Unhealthy(string.Join("; ", stalled.Select(w => $"{w.Name} parado desde {w.Since:yyyy-MM-dd HH:mm}Z"))));
    }

    /// <summary>"Healthy", ou "Unhealthy" seguido do que parou.</summary>
    public static Task WriteAsync(HttpContext http, HealthReport report)
    {
        http.Response.ContentType = "text/plain; charset=utf-8";
        var details = report.Entries.Values.Select(e => e.Description).OfType<string>();
        return http.Response.WriteAsync(string.Join("\n", [report.Status.ToString(), .. details]));
    }
}
