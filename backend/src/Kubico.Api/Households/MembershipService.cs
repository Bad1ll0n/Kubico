using Kubico.Api.Activity;
using Kubico.Api.Calendar;
using Kubico.Api.Calendar.Sync;
using Kubico.Api.Chores;
using Kubico.Api.Common;
using Kubico.Api.Notifications;
using Kubico.Api.Realtime;
using Kubico.Domain.Calendar;
using Kubico.Domain.Households;
using Kubico.Domain.Notifications;
using Kubico.Domain.Rewards;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Households;

/// <summary>Tirar alguém de uma casa, ou apagar a casa quando sai o último membro.</summary>
public class MembershipService(
    KubicoDbContext db,
    HouseholdNotifier notifier,
    NotificationService notifications,
    HouseholdAccess access,
    CalendarSyncService calendarSync,
    CalendarSecrets secrets,
    ActivityLog activity,
    Microsoft.AspNetCore.DataProtection.IDataProtectionProvider protection,
    ILogger<MembershipService> logger,
    TimeProvider clock)
{
    /// <summary>
    /// Tira o membro da casa e arruma o que estava preso a ele: sai das rotações e as tarefas que eram suas passam a
    /// quem vem a seguir; deixa de participar nos eventos e de levar ou ir buscar, e os que eram só dele apagam-se daqui
    /// para a frente (<see cref="RemoveOwnEventsAsync"/>); os pedidos de recompensa à espera
    /// são cancelados; a ligação ao Google ou Outlook e os avisos desta casa desaparecem; os documentos do cofre que
    /// são dele apagam-se com os ficheiros (o cartão de cidadão de quem saiu não fica na casa). O histórico (tarefas feitas,
    /// pontos) fica. Um perfil de criança é apagado, porque só existe nesta casa. Nas contas Google, Outlook ou iCloud
    /// ligadas por ele a esta casa, o calendário do Kubico é apagado e o acesso retirado (como no "Desligar").
    /// <paramref name="actorId"/> é quem o tira (null = sai por si); com <paramref name="deletingAccount"/>, os eventos
    /// que eram só dele não ficam guardados para desfazer.
    /// </summary>
    public async Task RemoveAsync(Membership membership, CancellationToken ct, Guid? actorId = null, bool deletingAccount = false)
    {
        var (householdId, userId) = (membership.HouseholdId, membership.UserId);
        var now = clock.GetUtcNow();

        // Antes das outras mudanças: o histórico regista só estas.
        var allEvents = await db.CalendarEvents.Where(e => e.HouseholdId == householdId).ToListAsync(ct);
        // Os eventos que são só dele apagam-se todos, sem nada no histórico da casa (que nem sabia que existiam), e o
        // histórico que só ele via também.
        var hidden = allEvents.Where(e => e.OwnerUserId == userId).ToList();
        allEvents = [.. allEvents.Where(e => e.OwnerUserId != userId)];
        var goneEvents = await RemoveOwnEventsAsync(allEvents, membership, actorId, deletingAccount, now, ct);
        db.CalendarEvents.RemoveRange(hidden);
        db.ActivityEntries.RemoveRange(await db.ActivityEntries
            .Where(a => a.HouseholdId == householdId && a.IsOwnerOnly && a.PrivateToUserId == userId).ToListAsync(ct));

        var chores = (await db.Chores.Where(c => c.HouseholdId == householdId).ToListAsync(ct))
            .Where(c => c.RemoveMember(userId, now))
            .ToList();
        var events = allEvents.Where(e => !goneEvents.Contains(e.Id) && e.RemoveMember(userId, now)).ToList();
        var redemptions = await db.RewardRedemptions
            .Where(r => r.HouseholdId == householdId && r.UserId == userId && r.Status == RedemptionStatus.Pending)
            .ToListAsync(ct);

        db.RewardRedemptions.RemoveRange(redemptions);
        var connections = await db.CalendarConnections.Where(c => c.HouseholdId == householdId && c.UserId == userId).ToListAsync(ct);
        await ForgetRemoteCalendarsAsync(connections, ct);
        db.CalendarConnections.RemoveRange(connections);
        db.Notifications.RemoveRange(
            await db.Notifications.Where(n => n.HouseholdId == householdId && n.UserId == userId).ToListAsync(ct));
        db.EventReminders.RemoveRange(
            await db.EventReminders.Where(r => r.HouseholdId == householdId && r.UserId == userId).ToListAsync(ct));
        // O mealheiro de quem sai vai com ele (os movimentos em cascata).
        db.SavingsGoals.RemoveRange(await db.SavingsGoals.Where(g => g.HouseholdId == householdId && g.OwnerUserId == userId).ToListAsync(ct));
        // A saúde de quem sai não fica na casa (as tomas vão em cascata com os medicamentos).
        db.HealthProfiles.RemoveRange(await db.HealthProfiles.Where(h => h.HouseholdId == householdId && h.UserId == userId).ToListAsync(ct));
        db.Medications.RemoveRange(await db.Medications.Where(m => m.HouseholdId == householdId && m.UserId == userId).ToListAsync(ct));
        db.SchoolCards.RemoveRange(await db.SchoolCards.Where(c => c.HouseholdId == householdId && c.UserId == userId).ToListAsync(ct));
        db.SchoolLessons.RemoveRange(await db.SchoolLessons.Where(l => l.HouseholdId == householdId && l.UserId == userId).ToListAsync(ct));
        db.SchoolWorks.RemoveRange(await db.SchoolWorks.Where(w => w.HouseholdId == householdId && w.UserId == userId).ToListAsync(ct));
        db.CheckIns.RemoveRange(await db.CheckIns.Where(c => c.HouseholdId == householdId && c.UserId == userId).ToListAsync(ct));
        // O que pôs no mural desta casa sai com ela (as fotografias e as reações dos outros vão em cascata).
        db.WallPosts.RemoveRange(
            await db.WallPosts.Where(p => p.HouseholdId == householdId && p.AuthorUserId == userId).ToListAsync(ct));
        db.WallReactions.RemoveRange(await db.WallReactions
            .Where(r => r.UserId == userId && db.WallPosts.Any(p => p.Id == r.PostId && p.HouseholdId == householdId))
            .ToListAsync(ct));
        // As votações que abriu e os votos que deu também: o resultado é o de quem está na casa.
        db.Polls.RemoveRange(await db.Polls.Where(p => p.HouseholdId == householdId && p.CreatedByUserId == userId).ToListAsync(ct));
        db.PollVotes.RemoveRange(await db.PollVotes
            .Where(v => v.UserId == userId && db.Polls.Any(p => p.Id == v.PollId && p.HouseholdId == householdId))
            .ToListAsync(ct));
        // Os assuntos de que tratava ficam sem ninguém (e os avisos voltam a ir para todos).
        foreach (var topic in await db.Responsibilities.Where(r => r.HouseholdId == householdId && r.UserId == userId).ToListAsync(ct))
        {
            topic.UserId = null;
            topic.UpdatedAt = now;
        }

        await Care.CareEndpoints.ForgetMemberAsync(db, protection, householdId, userId, now, ct);
        // Os calendários de fora que eram dele, ou de que só ele via o conteúdo (as ocorrências vão em cascata).
        db.OutsideCalendars.RemoveRange(await db.OutsideCalendars
            .Where(c => c.HouseholdId == householdId && (c.OwnerUserId == userId || c.MemberUserId == userId)).ToListAsync(ct));

        db.MemberAbsences.RemoveRange(
            await db.MemberAbsences.Where(a => a.HouseholdId == householdId && a.UserId == userId).ToListAsync(ct));
        db.Allowances.RemoveRange(
            await db.Allowances.Where(a => a.HouseholdId == householdId && a.UserId == userId).ToListAsync(ct));
        var documents = await db.HomeDocuments.Where(d => d.HouseholdId == householdId && d.OwnerUserId == userId).ToListAsync(ct);
        var documentIds = documents.Select(d => d.Id).ToList();
        db.HomeDocuments.RemoveRange(documents);
        // Só os ids dos ficheiros: o conteúdo (até 10 MB cada) não precisa de vir à memória para se apagar.
        var fileIds = await db.HomeFiles.Where(f => f.HouseholdId == householdId && documentIds.Contains(f.OwnerId))
            .Select(f => f.Id).ToListAsync(ct);
        db.Notifications.RemoveRange(await db.Notifications
            .Where(n => n.HouseholdId == householdId && n.UserId != userId && n.EntityId != null && documentIds.Contains(n.EntityId.Value))
            .ToListAsync(ct));
        // Os pagamentos pessoais saem com ele; nos da casa deixa de os tratar e de os dividir.
        var payments = await db.RecurringPayments.Where(p => p.HouseholdId == householdId
            && (p.OwnerUserId == userId || p.OwnerUserId == null)).ToListAsync(ct);
        db.RecurringPayments.RemoveRange(payments.Where(p => p.OwnerUserId == userId));
        var left = payments.Where(p => p.OwnerUserId is null && p.ArchivedAt is null && p.ResponsibleUserId == userId).ToList();
        var shared = payments.Where(p => p.OwnerUserId is null && (p.ResponsibleUserId == userId || p.SplitWith.Contains(userId))).ToList();
        foreach (var payment in shared)
        {
            payment.ResponsibleUserId = payment.ResponsibleUserId == userId ? null : payment.ResponsibleUserId;
            payment.SplitWith = [.. payment.SplitWith.Where(id => id != userId)];
            payment.UpdatedAt = now;
        }

        db.Memberships.Remove(membership);

        var user = await db.Users.SingleAsync(u => u.Id == userId, ct);
        if (user.ManagedByHouseholdId == householdId)
        {
            db.Users.Remove(user);

            // As fotos de prova de uma criança tirada da casa saem já (não ficam 90 dias à espera da limpeza).
            var photos = await db.ChorePhotos.Where(p => p.UploadedByUserId == userId).ToListAsync(ct);
            var photoIds = photos.Select(p => p.Id).ToList();
            foreach (var completion in await db.ChoreCompletions
                .Where(c => c.PhotoId != null && photoIds.Contains(c.PhotoId.Value)).ToListAsync(ct))
            {
                completion.PhotoId = null;
            }

            db.ChorePhotos.RemoveRange(photos);
        }

        // Na mesma transação que o resto (a de quem chama, se já houver uma): ou sai tudo, ou não sai nada.
        await using (var transaction = db.Database.CurrentTransaction is null ? await db.Database.BeginTransactionAsync(ct) : null)
        {
            await db.HomeFiles.Where(f => fileIds.Contains(f.Id)).ExecuteDeleteAsync(ct);
            await db.SaveChangesAsync(ct);
            if (transaction is not null)
            {
                await transaction.CommitAsync(ct);
            }
        }

        if (shared.Count > 0)
        {
            await notifier.PaymentsChanged(householdId, null, ct);
        }

        if (left.Count > 0)
        {
            var children = await db.Memberships.Where(m => m.HouseholdId == householdId && m.Role == HouseholdRole.Child)
                .Select(m => m.UserId).ToListAsync(ct);
            var managers = await access.MembersWithAsync(householdId, HouseholdModule.Expenses, ModuleAccess.Manage, ct);
            await notifications.NotifyAsync(householdId, managers.Except(children), actorId ?? userId, NotificationKind.PaymentReminder,
                left.Count == 1 ? $"«{left[0].Name}» ficou sem ninguém que o trate" : $"{left.Count} pagamentos ficaram sem ninguém que os trate",
                null, left[0].Id, ct);
        }

        if (documents.Count > 0)
        {
            await notifier.HomeChanged(householdId, ct);
        }

        foreach (var chore in chores)
        {
            await notifier.ChoreUpserted(householdId, ChoreEndpoints.ToDto(chore), ct);
        }

        foreach (var calendarEvent in events)
        {
            await notifier.CalendarEventUpserted(householdId, CalendarEndpoints.ToDto(calendarEvent), ct);
        }

        await notifier.CalendarEventsDeleted(householdId, [.. allEvents.Where(e => goneEvents.Contains(e.Id)), .. hidden], ct);

        foreach (var redemption in redemptions)
        {
            await notifier.RedemptionDeleted(householdId, redemption.Id, ct);
        }

        await notifier.MemberDeleted(householdId, userId, ct);
    }

    /// <summary>Tira os convidados cujo acesso já acabou. Um de cada vez: se um falhar, os outros saem na mesma.</summary>
    public async Task<bool> RemoveExpiredAsync(Guid householdId, Guid userId, CancellationToken ct)
    {
        var now = clock.GetUtcNow();
        await MemberEndpoints.LockHouseholdAsync(db, householdId, ct);
        var membership = await db.Memberships.Include(m => m.User)
            .SingleOrDefaultAsync(m => m.HouseholdId == householdId && m.UserId == userId && m.AccessUntil <= now, ct);
        if (membership is null)
        {
            db.ChangeTracker.Clear();
            return false;
        }

        activity.Capture(householdId, userId, null, "saiu da casa: o acesso acabou", undoable: false);
        await RemoveAsync(membership, ct);
        return true;
    }

    /// <summary>
    /// Os eventos em que só ele participava ("dentista da Ana") não passam a ser da casa toda, com lembretes para todos:
    /// os que ainda não acabaram apagam-se, e as séries acabam ontem. O que já passou fica. Vai para o histórico, e quem
    /// gere o calendário pode desfazer. Devolve os ids dos apagados.
    /// </summary>
    private async Task<HashSet<Guid>> RemoveOwnEventsAsync(
        List<CalendarEvent> events, Membership membership, Guid? actorId, bool deletingAccount, DateTimeOffset now, CancellationToken ct)
    {
        var userId = membership.UserId;
        var household = await db.Households.SingleAsync(h => h.Id == membership.HouseholdId, ct);
        var today = household.Today(now);
        var gone = new HashSet<Guid>();
        var changed = new HashSet<object>();
        foreach (var e in events.Where(e => e.ParticipantUserIds.Count > 0 && e.ParticipantUserIds.All(id => id == userId)))
        {
            var over = e.IsRecurring
                ? e.RecurrenceEndDate < today
                : e.EndsAt is { } end ? end <= now : e.EndDate < today;
            if (over)
            {
                continue;
            }

            changed.Add(e);
            if (!e.IsRecurring || !e.EndBefore(today, household.TimeZone))
            {
                gone.Add(e.Id);
            }
        }

        // Com uma série saem também os dias alterados dela.
        gone.UnionWith(events.Where(e => e.SeriesId is { } series && gone.Contains(series)).Select(e => e.Id).ToList());
        var removed = events.Where(e => gone.Contains(e.Id)).ToList();
        changed.UnionWith(removed);
        if (changed.Count == 0)
        {
            return gone;
        }

        db.CalendarEvents.RemoveRange(removed);
        var summary = actorId is null
            ? "saiu, e os seus eventos foram apagados"
            : $"apagou os eventos que eram só de {membership.User.DisplayName}";
        activity.Capture(membership.HouseholdId, actorId ?? userId, HouseholdModule.Calendar, summary,
            undoable: !deletingAccount, only: changed.Contains);
        return gone;
    }

    /// <summary>
    /// Saiu o último membro: a casa e tudo o que tinha (perfis de criança incluídos) são apagados. Os calendários
    /// ligados são desligados lá fora, e os aparelhos de quem lá estava (os perfis de criança, por exemplo) sabem logo.
    /// </summary>
    public async Task DeleteHouseholdAsync(Guid householdId, CancellationToken ct)
    {
        var household = await db.Households.SingleAsync(h => h.Id == householdId, ct);
        var members = await db.Memberships.Where(m => m.HouseholdId == householdId).Select(m => m.UserId).ToListAsync(ct);
        await ForgetRemoteCalendarsAsync(
            await db.CalendarConnections.Where(c => c.HouseholdId == householdId).ToListAsync(ct), ct);
        db.Households.Remove(household);
        await db.SaveChangesAsync(ct);
        await notifier.HouseholdDeleted(householdId, household.Name, members, ct);
    }

    /// <summary>
    /// Apaga o calendário do Kubico nas contas ligadas e retira o acesso (como o "Desligar"). Se o serviço não
    /// responder (em 10 segundos), segue na mesma: a cópia fica lá e pode ser apagada à mão.
    /// </summary>
    private async Task ForgetRemoteCalendarsAsync(IEnumerable<CalendarConnection> connections, CancellationToken ct)
    {
        foreach (var connection in connections)
        {
            if (calendarSync.Provider(connection.Provider) is not { IsConfigured: true } service)
            {
                continue;
            }

            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
            timeout.CancelAfter(TimeSpan.FromSeconds(10));
            await CalendarSyncEndpoints.ForgetRemoteAsync(service, secrets, connection, logger, timeout.Token);
        }
    }
}
