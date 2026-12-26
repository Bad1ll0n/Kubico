using Kubico.Api.Activity;
using Kubico.Api.Chores;
using Kubico.Domain.Calendar;
using Kubico.Domain.Households;
using Kubico.Domain.Payments;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Common;

/// <summary>O que uma limpeza apagou ou acertou (para o registo e os testes).</summary>
public record MaintenanceReport(
    int Activity, int Notifications, int RefreshTokens, int Photos, int RecurrenceEnds, int Purchases = 0, int SentReminders = 0, int AssistantUsage = 0, int HomeDocuments = 0, int AssistantBudgets = 0, int PaymentReferences = 0, int PasswordResets = 0, int CheckIns = 0, int SchoolWork = 0, int PetMeals = 0, int Polls = 0, int Meetings = 0, int CareStays = 0);

/// <summary>
/// Limpezas que não dependem de ninguém abrir um ecrã (P13): o histórico com mais de 30 dias, os avisos com mais de
/// 90, os refresh tokens expirados (de quem nunca mais voltou a entrar) e as fotos de prova expiradas, de todas as
/// casas. Também acerta o fim das séries do calendário (<see cref="CalendarEvent.RecurrenceEndDate"/>) que vieram de
/// antes da coluna existir.
/// </summary>
public class MaintenanceService(KubicoDbContext db, TimeProvider clock)
{
    /// <summary>Os avisos guardam-se este tempo (a app mostra os 50 mais recentes).</summary>
    public static readonly TimeSpan KeepNotificationsFor = TimeSpan.FromDays(90);

    public async Task<MaintenanceReport> RunAsync(CancellationToken ct)
    {
        var now = clock.GetUtcNow();
        var oldNotifications = now - KeepNotificationsFor;
        var oldSchool = DateOnly.FromDateTime(now.UtcDateTime).AddDays(-Kubico.Domain.School.SchoolWork.KeepDays);
        var oldMeals = DateOnly.FromDateTime(now.UtcDateTime).AddDays(-Kubico.Domain.Pets.PetMeal.KeepDays);
        return new MaintenanceReport(
            await ActivityLog.PruneAsync(db, now, ct),
            await db.Notifications.Where(n => n.CreatedAt < oldNotifications).ExecuteDeleteAsync(ct),

            // Um token expirado já não serve para nada; os revogados e ainda válidos ficam (detetam reutilizações).
            await db.RefreshTokens.Where(t => t.ExpiresAt < now).ExecuteDeleteAsync(ct),
            await ChoreHistoryEndpoints.CleanUpAsync(db, null, now, ct),
            await BackfillRecurrenceEndsAsync(ct),
            // O que se comprou guarda-se um ano (sugestões e ordem do supermercado); os lembretes enviados, 60 dias.
            await db.PurchaseRecords.Where(p => p.PurchasedAt < now - Shopping.ShoppingInsightsEndpoints.History).ExecuteDeleteAsync(ct),
            await db.SentReminders.Where(r => r.SentAt < now - TimeSpan.FromDays(60)).ExecuteDeleteAsync(ct),
            // Os contadores diários do assistente só servem no próprio dia; ficam 7 dias.
            await db.AssistantUsages.Where(u => u.Day < DateOnly.FromDateTime(now.UtcDateTime).AddDays(-7)).ExecuteDeleteAsync(ct),
            await PruneDocumentsOfLeaversAsync(ct),
            await db.AssistantBudgets.Where(b => b.Day < DateOnly.FromDateTime(now.UtcDateTime).AddDays(-7)).ExecuteDeleteAsync(ct),
            // A referência Multibanco já não serve depois de pago (fica um dia, para o "Desfazer").
            await db.PaymentOccurrences
                .Where(o => o.ProtectedReference != null && o.Status != OccurrenceStatus.Open && o.UpdatedAt < now - TimeSpan.FromDays(1))
                .ExecuteUpdateAsync(s => s.SetProperty(o => o.ProtectedReference, (string?)null), ct),
            // Os códigos para mudar a palavra-passe ficam um dia depois de expirarem (o limite por hora conta-os).
            await db.PasswordResets.Where(r => r.ExpiresAt < now - TimeSpan.FromDays(1)).ExecuteDeleteAsync(ct),
            // Onde cada um chegou só interessa no dia; fica 30 dias e sai.
            await db.CheckIns.Where(c => c.CreatedAt < now - CheckIn.KeepFor).ExecuteDeleteAsync(ct),
            // Os trabalhos e os testes ficam pouco mais de um ano letivo.
            await db.SchoolWorks.Where(w => w.DueDate < oldSchool).ExecuteDeleteAsync(ct),
            // Se o animal já comeu só interessa no dia.
            await db.PetMeals.Where(m => m.Date < oldMeals).ExecuteDeleteAsync(ct),
            // As votações fechadas ficam meio ano.
            await db.Polls.Where(p => p.ClosedAt < now - Kubico.Domain.Polls.Poll.KeepFor).ExecuteDeleteAsync(ct),
            await db.WeeklyMeetings.Where(m => m.FinishedAt < now - Kubico.Domain.Planning.WeeklyMeeting.KeepFor).ExecuteDeleteAsync(ct),
            // Quem ficou com as crianças só interessa até pouco depois.
            await db.CareStays.Where(s => s.EndsAt < now - Kubico.Domain.Care.CareStay.KeepFor).ExecuteDeleteAsync(ct));
    }

    /// <summary>
    /// Os documentos do cofre de quem já não está na casa (quem saiu antes de o <c>MembershipService</c> os apagar), com
    /// os seus ficheiros. Os da casa (sem dono) ficam.
    /// </summary>
    private async Task<int> PruneDocumentsOfLeaversAsync(CancellationToken ct)
    {
        var orphans = await db.HomeDocuments
            .Where(d => d.OwnerUserId != null && !db.Memberships.Any(m => m.HouseholdId == d.HouseholdId && m.UserId == d.OwnerUserId))
            .Select(d => d.Id)
            .ToListAsync(ct);
        if (orphans.Count == 0)
        {
            return 0;
        }

        await db.HomeFiles.Where(f => orphans.Contains(f.OwnerId)).ExecuteDeleteAsync(ct);
        return await db.HomeDocuments.Where(d => orphans.Contains(d.Id)).ExecuteDeleteAsync(ct);
    }

    /// <summary>
    /// As séries gravadas antes de haver <see cref="CalendarEvent.RecurrenceEndDate"/> ficam com ele calculado (até lá
    /// a consulta do calendário inclui-as sempre, por isso nada se perde). Por lotes de 500, sem mudar o UpdatedAt.
    /// </summary>
    private async Task<int> BackfillRecurrenceEndsAsync(CancellationToken ct)
    {
        // As que continuam sem fim (repetição inválida) ficam à frente das que faltam (ordem do Id): saltam-se.
        var done = 0;
        var invalid = 0;
        while (true)
        {
            var batch = await db.CalendarEvents
                .Where(e => e.Recurrence != null && e.RecurrenceEndDate == null)
                .OrderBy(e => e.Id)
                .Skip(invalid)
                .Take(500)
                .ToListAsync(ct);
            if (batch.Count == 0)
            {
                return done;
            }

            foreach (var calendarEvent in batch)
            {
                calendarEvent.UpdateRecurrenceEnd();
            }

            var computed = batch.Count(e => e.RecurrenceEndDate is not null);
            (done, invalid) = (done + computed, invalid + batch.Count - computed);
            await db.SaveChangesAsync(ct);
            db.ChangeTracker.Clear();
        }
    }
}

/// <summary>Corre o <see cref="MaintenanceService"/> ao arrancar e depois uma vez por dia (desligável com Maintenance:Enabled).</summary>
public class MaintenanceWorker(IServiceScopeFactory scopes, WorkerHealth health, ILogger<MaintenanceWorker> logger)
    : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        var every = TimeSpan.FromHours(24);
        health.Expect(WorkerHealth.Maintenance, every);
        using var timer = new PeriodicTimer(every);
        do
        {
            try
            {
                await using var scope = scopes.CreateAsyncScope();
                var report = await scope.ServiceProvider.GetRequiredService<MaintenanceService>().RunAsync(stoppingToken);
                logger.LogInformation("Limpeza diária: {Report}", report);
                health.Succeeded(WorkerHealth.Maintenance);
            }
            catch (Exception e) when (e is not OperationCanceledException)
            {
                logger.LogError(e, "Falha na limpeza diária; volta a tentar amanhã.");
                health.Failed(WorkerHealth.Maintenance);
            }
        }
        while (await timer.WaitForNextTickAsync(stoppingToken));
    }
}
