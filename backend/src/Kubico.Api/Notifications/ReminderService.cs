using Kubico.Api.Calendar;
using Kubico.Api.Common;
using Kubico.Domain.Calendar;
using Kubico.Domain.Chores;
using Kubico.Domain.Health;
using Kubico.Domain.Home;
using Kubico.Domain.Households;
using Kubico.Domain.Notifications;
using Kubico.Domain.Planning;
using Kubico.Domain.School;
using Kubico.Domain.Payments;
using Kubico.Domain.Rewards;
using Kubico.Domain.Shopping;
using Kubico.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Notifications;

/// <summary>
/// O que a app diz sem ninguém pedir (F4-11, F4-21, F4-26): lembretes dos eventos (minutos antes) e das tarefas (à
/// hora escolhida), o resumo da manhã, o resumo da semana para quem gere as tarefas e o aviso de mesada por pagar.
/// Corre de minuto a minuto (<see cref="ReminderWorker"/>) e trata o que venceu nos últimos <see cref="Window"/>.
/// Ao arrancar e de 15 em 15 minutos recupera também o que ficou por enviar (o servidor esteve parado, ou um envio
/// falhou), enquanto ainda serve: um evento até começar, uma tarefa até ao fim do dia, os avisos da Casa e a mesada
/// durante <see cref="CatchUpDays"/> dias. Cada envio reserva-se numa linha com índice único (<see cref="SentReminder"/>),
/// na mesma transação do aviso: nunca sai duas vezes, e uma falha não o dá como enviado. Um evento, uma tarefa ou uma
/// casa com um problema não calam os outros. Os avisos seguem as preferências de cada um no envio.
/// </summary>
public class ReminderService(
    KubicoDbContext db,
    NotificationService notifications,
    Realtime.HouseholdNotifier notifier,
    HouseholdAccess access,
    Households.MembershipService memberships,
    TimeProvider clock,
    ILogger<ReminderService> logger)
{
    public static readonly TimeSpan Window = TimeSpan.FromMinutes(10);

    /// <summary>Durante quantos dias se recupera um aviso da Casa ou da mesada que não chegou a sair.</summary>
    public const int CatchUpDays = 3;

    /// <summary>O resumo da manhã ainda serve até tantas horas depois da hora escolhida.</summary>
    public static readonly TimeSpan MorningLateness = TimeSpan.FromHours(4);

    private bool _catchUp;

    /// <summary>Quantos lembretes falharam nesta volta (os outros seguem; para o <see cref="Common.WorkerHealth"/>).</summary>
    public int Failures { get; private set; }

    /// <summary>Nos eventos de dia inteiro, os lembretes contam a partir desta hora do primeiro dia.</summary>
    public static readonly TimeOnly AllDayBase = new(9, 0);

    public static readonly TimeOnly WeeklySummaryAt = new(19, 0);
    /// <summary>Uma toma de uma criança que continua por fazer passa a avisar também os outros adultos.</summary>
    public static readonly TimeSpan MedicationBackup = TimeSpan.FromMinutes(30);

    public static readonly TimeOnly AllowanceReminderAt = new(18, 0);

    /// <summary>O que é para a escola amanhã (e os testes, também 3 dias antes) lembra-se às 18h.</summary>
    public static readonly TimeOnly SchoolReminderAt = new(18, 0);
    public const int TestReminderDays = 3;

    /// <summary>A despensa avisa com esta antecedência: dá tempo de mudar um jantar.</summary>
    public const int PantryReminderDays = 2;

    /// <summary>Os avisos da casa (garantias, manutenções, carro, IRS, documentos, aniversários) saem às 9h.</summary>
    public static readonly TimeOnly HomeRemindersAt = new(9, 0);

    /// <summary>
    /// Envia o que está na hora; com <paramref name="catchUp"/>, também o que ficou por enviar e ainda serve.
    /// </summary>
    public Task<int> RunAsync(CancellationToken ct, bool catchUp = true)
    {
        _catchUp = catchUp;
        var now = clock.GetUtcNow();
        Func<DateTimeOffset, CancellationToken, Task<int>>[] kinds =
        [
            EventRemindersAsync, ChoreRemindersAsync, MorningSummariesAsync, WeeklySummariesAsync, AllowanceRemindersAsync,
            HomeRemindersAsync, PaymentRemindersAsync, MeterRemindersAsync, PantryRemindersAsync, MedicationRemindersAsync,
            SchoolRemindersAsync, ClosePollsAsync, MeetingRemindersAsync, EndGuestAccessAsync,
        ];
        return EachAsync(kinds, kind => kind(now, ct), ct);
    }

    /// <summary>Soma os envios de cada um; se um falhar, regista-se e segue-se para o próximo.</summary>
    private async Task<int> EachAsync<T>(IEnumerable<T> items, Func<T, Task<int>> send, CancellationToken ct)
    {
        var sent = 0;
        foreach (var item in items)
        {
            try
            {
                sent += await send(item);
            }
            catch (Exception e) when (!ct.IsCancellationRequested)
            {
                logger.LogError(e, "Um lembrete falhou; os outros seguem e este volta a tentar-se.");
                Failures++;
                // O que ficou por gravar não pode fazer falhar os seguintes.
                db.ChangeTracker.Clear();
            }
        }

        return sent;
    }

    private static bool IsOnTime(DateTimeOffset dueAt, DateTimeOffset now) => dueAt <= now && dueAt > now - Window;

    /// <summary>
    /// Se é para enviar agora: está na hora, ou (a recuperar) já passou mas ainda serve até <paramref name="until"/>.
    /// Uma coisa criada ou mudada depois da hora (<paramref name="changedAt"/>) não é um atraso: não se recupera.
    /// </summary>
    private bool IsDue(DateTimeOffset dueAt, DateTimeOffset now, DateTimeOffset until, DateTimeOffset? changedAt = null) =>
        IsOnTime(dueAt, now) || (_catchUp && dueAt <= now && now < until && !(changedAt > dueAt));

    /// <summary>As votações com o prazo passado fecham-se, e a casa toda recebe o resultado (também depois de uma paragem).</summary>
    private async Task<int> ClosePollsAsync(DateTimeOffset now, CancellationToken ct)
    {
        var due = await db.Polls.AsNoTracking().Where(p => p.ClosedAt == null && p.ClosesAt <= now).Select(p => p.Id).ToListAsync(ct);
        return await EachAsync(due, async id =>
        {
            var poll = await db.Polls.Include(p => p.Votes).SingleOrDefaultAsync(p => p.Id == id && p.ClosedAt == null, ct);
            return poll is null ? 0 : await Polls.PollEndpoints.CloseAsync(db, notifications, notifier, poll, Guid.Empty, now, ct);
        }, ct);
    }

    /// <summary>Os convidados com o acesso acabado saem da casa (até lá, o <see cref="HouseholdAccess"/> já não lhes mostra nada). Não é um aviso.</summary>
    private async Task<int> EndGuestAccessAsync(DateTimeOffset now, CancellationToken ct)
    {
        var over = await db.Memberships.AsNoTracking().Where(m => m.AccessUntil <= now)
            .Select(m => new { m.HouseholdId, m.UserId }).ToListAsync(ct);
        return await EachAsync(over, async m =>
        {
            await memberships.RemoveExpiredAsync(m.HouseholdId, m.UserId, ct);
            return 0;
        }, ct);
    }

    /// <summary>A reunião da semana, à hora que a casa escolheu, para os adultos, se ainda não se fez. Recupera-se até 3 horas depois.</summary>
    private async Task<int> MeetingRemindersAsync(DateTimeOffset now, CancellationToken ct)
    {
        var households = await db.Households.AsNoTracking().Where(h => h.MeetingDay != null && h.MeetingAt != null).ToListAsync(ct);
        return await EachAsync(households, async household =>
        {
            var today = household.Today(now);
            var dueAt = ZonedTime.ToInstant(today.ToDateTime(household.MeetingAt!.Value), household.TimeZone);
            if (household.MeetingDay != today.DayOfWeek
                || !IsDue(dueAt, now, dueAt + TimeSpan.FromHours(3), household.MeetingSetAt)
                || !await Planning.MeetingEndpoints.IsDueTodayAsync(db, household, today, ct))
            {
                return 0;
            }

            var adults = await db.Memberships.AsNoTracking()
                .Where(m => m.HouseholdId == household.Id && (m.Role == HouseholdRole.Admin || m.Role == HouseholdRole.Adult))
                .Select(m => m.UserId).ToListAsync(ct);
            return await SendAsync(household.Id, adults, NotificationKind.MeetingReminder, household.Id, dueAt,
                "Está na hora da reunião da semana", "Cinco minutos para combinar a semana que vem.", now, ct);
        }, ct);
    }

    /// <summary>Para quem vão os avisos de um assunto: quem trata dele, se os podia receber e não está fora; senão, todos.</summary>
    private Task<List<Guid>> OwnerOrAllAsync(
        Household household, ResponsibilityTopic topic, List<Guid> usual, DateTimeOffset now, CancellationToken ct,
        List<Guid>? couldAlso = null) =>
        Planning.ResponsibilityRouting.RouteAsync(db, household.Id, topic, household.Today(now), usual, ct, couldAlso);

    private async Task<int> EventRemindersAsync(DateTimeOffset now, CancellationToken ct)
    {
        var horizon = now + Window + TimeSpan.FromMinutes(Calendar.CalendarEndpoints.MaxReminderMinutes) + TimeSpan.FromDays(1);
        var events = await db.CalendarEvents.AsNoTracking()
            .Where(e => e.ReminderMinutes.Count > 0
                || db.EventReminders.Any(r => (r.EventId == e.Id || r.EventId == e.SeriesId) && r.Minutes.Count > 0))
            .Where(e => (e.Recurrence != null && (e.RecurrenceEndDate == null || e.RecurrenceEndDate >= DateOnly.FromDateTime(now.UtcDateTime).AddDays(-2)))
                || e.EndsAt > now - Window
                || e.EndDate >= DateOnly.FromDateTime(now.UtcDateTime).AddDays(-2))
            .ToListAsync(ct);
        if (events.Count == 0)
        {
            return 0;
        }

        // O que cada pessoa escolheu para si (num dia alterado, o da série se não escolheu outro para esse dia).
        var ids = events.Select(e => e.Id).Concat(events.Select(e => e.SeriesId).OfType<Guid>()).ToHashSet();
        var choices = (await db.EventReminders.AsNoTracking().Where(r => ids.Contains(r.EventId)).ToListAsync(ct))
            .GroupBy(r => r.UserId)
            .Select(g => g.ToDictionary(r => r.EventId))
            .ToList();
        var households = await HouseholdsAsync(events.Select(e => e.HouseholdId), ct);
        return await EachAsync(events, async calendarEvent =>
        {
            var own = choices.Select(c => EventReminder.For(calendarEvent, c)).OfType<EventReminder>().ToList();
            // O lembrete do evento vale para quem não escolheu outro (User a null).
            List<(List<int> Minutes, Guid? User, DateTimeOffset ChangedAt)> reminders =
            [
                (calendarEvent.ReminderMinutes, null, calendarEvent.UpdatedAt),
                .. own.Select(r => (r.Minutes, (Guid?)r.UserId, r.UpdatedAt > calendarEvent.UpdatedAt ? r.UpdatedAt : calendarEvent.UpdatedAt)),
            ];
            var zone = households[calendarEvent.HouseholdId].TimeZone;
            var sent = 0;
            foreach (var occurrence in calendarEvent.Occurrences(now - Window, horizon, zone))
            foreach (var (minutes, user, changedAt) in reminders)
            {
                var start = occurrence.IsAllDay
                    ? ZonedTime.ToInstant(occurrence.StartDate!.Value.ToDateTime(AllDayBase), zone)
                    : occurrence.Start;
                // Só o lembrete mais recente que já venceu: depois de uma paragem não saem dois iguais de seguida.
                var dueAt = minutes.Select(m => start.AddMinutes(-m)).Where(d => d <= now)
                    .DefaultIfEmpty(DateTimeOffset.MaxValue).Max();
                var until = occurrence.IsAllDay ? ZonedTime.StartOfDay(occurrence.StartDate!.Value.AddDays(1), zone) : start;
                if (!IsDue(dueAt, now, until, changedAt))
                {
                    continue;
                }

                var recipients = await EventRecipientsAsync(calendarEvent, user, [.. own.Select(r => r.UserId)], ct);
                var local = TimeZoneInfo.ConvertTime(occurrence.Start, zone);
                var title = occurrence.IsAllDay
                    ? $"Lembrete: {calendarEvent.Title} ({local:dd/MM})"
                    : $"Lembrete: {calendarEvent.Title} às {local:HH:mm}";
                sent += await SendAsync(
                    calendarEvent.HouseholdId, recipients, NotificationKind.EventReminder, calendarEvent.Id, dueAt,
                    title, calendarEvent.Location, now, ct,
                    // Um evento que é só da pessoa não mostra o título no ecrã bloqueado nem passa pelo Firebase.
                    pushTitle: !calendarEvent.IsHidden ? null
                        : occurrence.IsAllDay ? $"Tens um compromisso ({local:dd/MM})" : $"Tens um compromisso às {local:HH:mm}");
            }

            return sent;
        }, ct);
    }

    /// <summary>
    /// Quem participa, leva ou vai buscar (ou toda a gente, se o evento não tiver ninguém), e ainda vê o calendário. Um
    /// evento que não é da casa só lembra o dono. Quem escolheu um lembrete para si (<paramref name="withOwn"/>) tem só
    /// esse (<paramref name="user"/>), mesmo que não participe.
    /// </summary>
    private async Task<List<Guid>> EventRecipientsAsync(
        CalendarEvent calendarEvent, Guid? user, HashSet<Guid> withOwn, CancellationToken ct)
    {
        var canSee = await access.MembersWithAsync(calendarEvent.HouseholdId, HouseholdModule.Calendar, ModuleAccess.View, ct);
        if (calendarEvent.IsHidden)
        {
            canSee = [.. canSee.Where(id => id == calendarEvent.OwnerUserId)];
        }

        if (user is { } one)
        {
            return canSee.Contains(one) ? [one] : [];
        }

        canSee.RemoveAll(withOwn.Contains);
        if (calendarEvent.IsHidden)
        {
            return canSee;
        }

        var people = calendarEvent.ParticipantUserIds
            .Append(calendarEvent.DropOffUserId ?? Guid.Empty)
            .Append(calendarEvent.PickUpUserId ?? Guid.Empty)
            .Where(id => id != Guid.Empty)
            .ToHashSet();
        return people.Count == 0 ? canSee : [.. canSee.Where(people.Contains)];
    }

    private async Task<int> ChoreRemindersAsync(DateTimeOffset now, CancellationToken ct)
    {
        var chores = await db.Chores.AsNoTracking()
            .Where(c => c.RemindAt != null && c.ArchivedAt == null && c.CompletedAt == null)
            .ToListAsync(ct);
        if (chores.Count == 0)
        {
            return 0;
        }

        var households = await HouseholdsAsync(chores.Select(c => c.HouseholdId), ct);
        return await EachAsync(chores, async chore =>
        {
            var household = households[chore.HouseholdId];
            var today = household.Today(now);
            // Só no dia em que é para fazer (ou depois, se ficou em atraso), e se já se pode fazer.
            if (chore.DueDate is { } due && due > today || !chore.IsAvailableOn(today))
            {
                return 0;
            }

            var dueAt = ZonedTime.ToInstant(today.ToDateTime(chore.RemindAt!.Value), household.TimeZone);
            if (!IsDue(dueAt, now, EndOf(today, household), chore.UpdatedAt))
            {
                return 0;
            }

            var doers = await access.MembersWithAsync(chore.HouseholdId, HouseholdModule.Chores, ModuleAccess.Participate, ct);
            List<Guid> recipients = chore.AssigneeUserId is { } assignee
                ? doers.Contains(assignee) ? [assignee] : []
                : doers;
            return await SendAsync(
                chore.HouseholdId, recipients, NotificationKind.ChoreReminder, chore.Id, dueAt,
                $"Lembrete: {chore.Title}", null, now, ct);
        }, ct);
    }

    /// <summary>
    /// Os medicamentos, a cada hora marcada (no fuso da casa), se a toma ainda não está feita: para quem o toma e, se é
    /// uma criança, também para os adultos da casa. No telemóvel não aparece o nome do medicamento. Uma toma atrasada
    /// recupera-se até 2 horas depois. Quando um adulto trata da saúde, só ele recebe à hora; se a toma continuar por fazer
    /// <see cref="MedicationBackup"/> depois, os outros adultos também são avisados.
    /// </summary>
    private async Task<int> MedicationRemindersAsync(DateTimeOffset now, CancellationToken ct)
    {
        var medications = await db.Medications.AsNoTracking().ToListAsync(ct);
        if (medications.Count == 0)
        {
            return 0;
        }

        var households = await HouseholdsAsync(medications.Select(m => m.HouseholdId), ct);
        return await EachAsync(medications, async medication =>
        {
            var household = households[medication.HouseholdId];
            var today = household.Today(now);
            if (!medication.IsActiveOn(today))
            {
                return 0;
            }

            var sent = 0;
            foreach (var time in medication.TimesOfDay)
            {
                var dueAt = ZonedTime.ToInstant(today.ToDateTime(time), household.TimeZone);
                var until = dueAt + TimeSpan.FromHours(2);
                var onTime = IsDue(dueAt, now, until, medication.UpdatedAt);
                var backup = IsDue(dueAt + MedicationBackup, now, until, medication.UpdatedAt);
                if (!(onTime || backup)
                    || await db.MedicationDoses.AnyAsync(d => d.MedicationId == medication.Id && d.Date == today && d.Time == time, ct))
                {
                    continue;
                }

                var members = await db.Memberships.AsNoTracking()
                    .Where(m => m.HouseholdId == medication.HouseholdId)
                    .Select(m => new { m.UserId, m.Role, m.User.DisplayName })
                    .ToListAsync(ct);
                var person = members.SingleOrDefault(m => m.UserId == medication.UserId);
                if (person is null)
                {
                    continue;
                }

                var what = medication.Dose is null ? medication.Name : $"{medication.Name} ({medication.Dose})";
                var responsible = await db.Responsibilities.AnyAsync(
                    r => r.HouseholdId == medication.HouseholdId && r.Topic == ResponsibilityTopic.Health && r.UserId != null, ct);
                // Quem está a ficar com a criança é quem lhe dá o medicamento: recebe primeiro, e os pais só se ficar por dar.
                var caregivers = person.Role is HouseholdRole.Child
                    ? await Care.CareEndpoints.CaregiversAtAsync(db, medication.HouseholdId, person.UserId, dueAt, ct)
                    : [];
                if (!onTime && !((responsible || caregivers.Count > 0) && person.Role is HouseholdRole.Child))
                {
                    continue;
                }

                sent += await SendAsync(
                    medication.HouseholdId, [person.UserId], NotificationKind.MedicationReminder, medication.Id, dueAt,
                    $"Hora do medicamento: {what}", "Toca para marcar que já tomou.", now, ct,
                    pushTitle: "Está na hora de um medicamento");
                if (person.Role is HouseholdRole.Child)
                {
                    var adults = members.Where(m => m.Role.CanManageContent()).Select(m => m.UserId).ToList();
                    if (now < dueAt + MedicationBackup)
                    {
                        adults = caregivers.Count > 0 ? caregivers : await OwnerOrAllAsync(household, ResponsibilityTopic.Health, adults, now, ct);
                    }
                    else
                    {
                        adults = [.. adults.Union(caregivers)];
                    }

                    sent += await SendAsync(
                        medication.HouseholdId, adults, NotificationKind.MedicationReminder, medication.Id, dueAt,
                        $"Hora do medicamento de {person.DisplayName}: {what}", "Toca para marcar que já tomou.", now, ct,
                        pushTitle: "Está na hora de um medicamento");
                }
            }

            return sent;
        }, ct);
    }

    /// <summary>
    /// A escola, às 18h: cada teste 3 dias antes e na véspera, e na véspera o que falta fazer ou levar (tudo num só
    /// aviso por pessoa). Vai para quem estuda e, se é uma criança, para os adultos. Recupera-se até às 22h.
    /// </summary>
    private async Task<int> SchoolRemindersAsync(DateTimeOffset now, CancellationToken ct)
    {
        var from = DateOnly.FromDateTime(now.UtcDateTime);
        var to = from.AddDays(TestReminderDays + 1);
        var pending = await db.SchoolWorks.AsNoTracking()
            .Where(w => w.DoneAt == null && w.DueDate >= from && w.DueDate <= to)
            .ToListAsync(ct);
        if (pending.Count == 0)
        {
            return 0;
        }

        var households = await HouseholdsAsync(pending.Select(w => w.HouseholdId), ct);
        return await EachAsync(pending.GroupBy(w => (w.HouseholdId, w.UserId)).ToList(), async group =>
        {
            var household = households[group.Key.HouseholdId];
            var today = household.Today(now);
            var dueAt = ZonedTime.ToInstant(today.ToDateTime(SchoolReminderAt), household.TimeZone);
            if (!IsDue(dueAt, now, dueAt + TimeSpan.FromHours(4)))
            {
                return 0;
            }

            // O que se juntou depois da hora já não é um atraso.
            var known = group.Where(w => w.CreatedAt <= dueAt).OrderBy(w => w.CreatedAt).ThenBy(w => w.Id).ToList();
            var tomorrow = today.AddDays(1);
            var tests = known.Where(w => w.Kind is SchoolWorkKind.Test && (w.DueDate == tomorrow || w.DueDate == today.AddDays(TestReminderDays))).ToList();
            var others = known.Where(w => w.Kind is not SchoolWorkKind.Test && w.DueDate == tomorrow).ToList();
            if (tests.Count == 0 && others.Count == 0)
            {
                return 0;
            }

            var members = await db.Memberships.AsNoTracking()
                .Where(m => m.HouseholdId == household.Id)
                .Select(m => new { m.UserId, m.Role, m.User.DisplayName })
                .ToListAsync(ct);
            if (members.SingleOrDefault(m => m.UserId == group.Key.UserId) is not { } student)
            {
                return 0;
            }

            var adults = student.Role is HouseholdRole.Child
                ? await OwnerOrAllAsync(household, ResponsibilityTopic.School,
                    [.. members.Where(m => m.Role.CanManageContent()).Select(m => m.UserId)], now, ct)
                : [];
            var sent = 0;
            foreach (var test in tests)
            {
                var (own, other) = test.DueDate == tomorrow
                    ? ($"Teste amanhã: {test.Label}", $"{student.DisplayName} tem teste amanhã: {test.Label}")
                    : ($"Teste daqui a 3 dias: {test.Label}", $"{student.DisplayName} tem teste daqui a 3 dias: {test.Label}");
                sent += await SendAsync(household.Id, [student.UserId], NotificationKind.SchoolReminder, test.Id, dueAt, own, null, now, ct);
                sent += await SendAsync(household.Id, adults, NotificationKind.SchoolReminder, test.Id, dueAt, other, null, now, ct);
            }

            if (others.Count > 0)
            {
                var what = string.Join(" · ", others.Select(w => w.Label));
                what = what.Length > 150 ? what[..149] + "…" : what;
                sent += await SendAsync(household.Id, [student.UserId], NotificationKind.SchoolReminder, others[0].Id, dueAt,
                    $"Para a escola amanhã: {what}", null, now, ct, reservationKey: student.UserId);
                sent += await SendAsync(household.Id, adults, NotificationKind.SchoolReminder, others[0].Id, dueAt,
                    $"Para a escola de {student.DisplayName} amanhã: {what}", null, now, ct, reservationKey: student.UserId);
            }

            return sent;
        }, ct);
    }

    private static DateTimeOffset EndOf(DateOnly day, Household household) =>
        ZonedTime.StartOfDay(day.AddDays(1), household.TimeZone);

    private async Task<int> MorningSummariesAsync(DateTimeOffset now, CancellationToken ct)
    {
        // Quem nunca mudou as preferências fica com os valores por omissão (resumo às 7h30).
        var memberships = await db.Memberships.AsNoTracking()
            .Select(m => new
            {
                m.UserId,
                m.HouseholdId,
                m.JoinedAt,
                m.Household.TimeZoneId,
                m.User.Language,
                Preferences = db.NotificationPreferences.Where(p => p.UserId == m.UserId)
                    .Select(p => new { p.MorningSummary, p.MorningAt })
                    .FirstOrDefault(),
            })
            .ToListAsync(ct);
        var defaults = new NotificationPreferences();
        return await EachAsync(memberships, async m =>
        {
            if (m.Preferences is { MorningSummary: false })
            {
                return 0;
            }

            var household = new Household { Name = "", TimeZoneId = m.TimeZoneId };
            var today = household.Today(now);
            var dueAt = ZonedTime.ToInstant(today.ToDateTime(m.Preferences?.MorningAt ?? defaults.MorningAt), household.TimeZone);
            if (!IsDue(dueAt, now, dueAt + MorningLateness, m.JoinedAt))
            {
                return 0;
            }

            var summary = await MorningSummaryAsync(m.HouseholdId, m.UserId, household, today, m.Language, ct);
            if (summary is not var (text, push))
            {
                return 0;
            }

            // Reserva-se o dia, e não a hora: mudar a hora do resumo depois de ele sair não dá outro.
            return await SendAsync(m.HouseholdId, [m.UserId], NotificationKind.MorningSummary, m.HouseholdId,
                ZonedTime.StartOfDay(today, household.TimeZone), "O teu dia", text, now, ct,
                pushTitle: push == text ? null : "O teu dia", pushBody: push == text ? null : push);
        }, ct);
    }

    /// <summary>"Natação às 17:30 · 3 tarefas · 5 coisas por comprar", só com o que a pessoa vê; null se não houver nada. O que vai para o telemóvel não leva os títulos dos privados.</summary>
    private async Task<(string Text, string Push)?> MorningSummaryAsync(
        Guid householdId, Guid userId, Household household, DateOnly today, string language, CancellationToken ct)
    {
        var parts = new List<string>();
        var push = new List<string>();
        void Add(string part, string? onPhone = null)
        {
            parts.Add(part);
            push.Add(onPhone ?? part);
        }

        var zone = household.TimeZone;

        if (await CanAsync(userId, householdId, HouseholdModule.Calendar, ModuleAccess.View, ct))
        {
            var start = ZonedTime.StartOfDay(today, zone);
            var end = ZonedTime.StartOfDay(today.AddDays(1), zone);
            var events = await db.CalendarEvents.AsNoTracking()
                .OpenTo(userId)
                .Where(e => e.HouseholdId == householdId)
                .Where(e => (e.Recurrence != null && (e.RecurrenceEndDate == null || e.RecurrenceEndDate >= today))
                    || (e.StartsAt < end && e.EndsAt > start)
                    || (e.StartDate <= today && e.EndDate >= today))
                .ToListAsync(ct);
            var mine = events
                .SelectMany(e => e.Occurrences(start, end, zone))
                .Where(o => o.Event.ParticipantUserIds.Count == 0 || o.Event.ParticipantUserIds.Contains(userId)
                    || o.Event.DropOffUserId == userId || o.Event.PickUpUserId == userId)
                .OrderBy(o => o.Start)
                .ToList();
            foreach (var o in mine.Take(3))
            {
                var at = o.IsAllDay ? "" : $" às {TimeZoneInfo.ConvertTime(o.Start, zone):HH:mm}";
                Add(o.Event.Title + at, o.Event.IsHidden ? "compromisso" + at : null);
            }

            if (mine.Count > 3)
            {
                Add($"+{mine.Count - 3} eventos");
            }
        }

        if (await CanAsync(userId, householdId, HouseholdModule.Chores, ModuleAccess.Participate, ct))
        {
            var chores = await db.Chores.AsNoTracking()
                .Where(c => c.HouseholdId == householdId && c.ArchivedAt == null && c.CompletedAt == null)
                .Where(c => c.AssigneeUserId == userId || c.AssigneeUserId == null)
                .Where(c => c.DueDate != null && c.DueDate <= today)
                .ToListAsync(ct);
            var count = chores.Count(c => c.IsAvailableOn(today));
            if (count > 0)
            {
                Add(count == 1 ? "1 tarefa" : $"{count} tarefas");
            }
        }

        if (await CanAsync(userId, householdId, HouseholdModule.Shopping, ModuleAccess.View, ct))
        {
            var missing = await db.Set<ShoppingItem>().AsNoTracking()
                .CountAsync(i => i.List.HouseholdId == householdId && !i.IsChecked, ct);
            if (missing > 0)
            {
                Add(missing == 1 ? "1 coisa por comprar" : $"{missing} coisas por comprar");
            }
        }

        var (viewer, paymentsError) = await Payments.PaymentEndpoints.RequireAsync(userId, householdId, ModuleAccess.View, access, ct);
        if (paymentsError is null)
        {
            // Os que esta pessoa trata (ou que não são de ninguém em especial): em atraso e os de hoje.
            var count = (await Payments.PaymentQueries.UpToAsync(db, householdId, viewer, today, today, ct))
                .Count(p => p.CanPay && !p.IsAutomatic && (p.IsPersonal || p.ResponsibleUserId is null || p.ResponsibleUserId == userId));
            if (count > 0)
            {
                Add(count == 1 ? "1 pagamento" : $"{count} pagamentos");
            }
        }

        // Cada parte traduz-se à parte (a frase toda não tem modelo no catálogo).
        return parts.Count == 0 ? null : (Join(parts), Join(push));

        string Join(List<string> list) => string.Join(" · ", list.Select(p => Texts.Translate(p, language)));
    }

    private async Task<int> WeeklySummariesAsync(DateTimeOffset now, CancellationToken ct)
    {
        var households = await db.Households.AsNoTracking().ToListAsync(ct);
        return await EachAsync(households, async household =>
        {
            var today = household.Today(now);
            if (today.DayOfWeek != DayOfWeek.Sunday)
            {
                return 0;
            }

            var dueAt = ZonedTime.ToInstant(today.ToDateTime(WeeklySummaryAt), household.TimeZone);
            if (!IsDue(dueAt, now, EndOf(today, household), household.CreatedAt))
            {
                return 0;
            }

            var managers = await access.MembersWithAsync(household.Id, HouseholdModule.Chores, ModuleAccess.Manage, ct);
            var wanting = await WantsAsync(managers, p => p.WeeklySummary, ct);
            if (wanting.Count == 0)
            {
                return 0;
            }

            var from = ZonedTime.StartOfDay(today.AddDays(-6), household.TimeZone);
            var done = await db.Set<ChoreCompletion>().AsNoTracking()
                .Where(c => c.Chore.HouseholdId == household.Id && c.CompletedAt >= from && c.RejectedAt == null)
                .CountAsync(ct);
            var overdue = await db.Chores.AsNoTracking()
                .CountAsync(c => c.HouseholdId == household.Id && c.ArchivedAt == null && c.CompletedAt == null
                    && c.DueDate != null && c.DueDate < today, ct);
            var pending = await db.RewardRedemptions.AsNoTracking()
                .CountAsync(r => r.HouseholdId == household.Id && r.Status == RedemptionStatus.Pending, ct);
            var body = $"{done} tarefas feitas · {overdue} em atraso · {pending} pedidos à espera";
            return await SendAsync(household.Id, wanting, NotificationKind.WeeklySummary, household.Id, dueAt,
                "A semana da casa", body, now, ct);
        }, ct);
    }

    /// <summary>No último dia de cada período, às 18h, avisa quem gere as recompensas se a mesada ainda não foi paga.</summary>
    private async Task<int> AllowanceRemindersAsync(DateTimeOffset now, CancellationToken ct)
    {
        var allowances = await db.Allowances.AsNoTracking().ToListAsync(ct);
        if (allowances.Count == 0)
        {
            return 0;
        }

        var households = await HouseholdsAsync(allowances.Select(a => a.HouseholdId), ct);
        return await EachAsync(allowances, async allowance =>
        {
            var household = households[allowance.HouseholdId];
            var today = household.Today(now);
            var sent = 0;
            for (var back = _catchUp ? CatchUpDays : 0; back >= 0; back--)
            {
                var day = today.AddDays(-back);
                var start = Allowance.PeriodStart(day, allowance.Period);
                if (Allowance.PeriodEnd(start, allowance.Period) != day || start < allowance.StartDate)
                {
                    continue;
                }

                var dueAt = ZonedTime.ToInstant(day.ToDateTime(AllowanceReminderAt), household.TimeZone);
                if (!IsDue(dueAt, now, dueAt.AddDays(CatchUpDays))
                    || await db.AllowancePayments.AnyAsync(p => p.HouseholdId == allowance.HouseholdId
                        && p.UserId == allowance.UserId && p.PeriodStart == start, ct))
                {
                    continue;
                }

                var name = await db.Users.Where(u => u.Id == allowance.UserId).Select(u => u.DisplayName).SingleOrDefaultAsync(ct);
                if (name is null)
                {
                    continue;
                }

                var managers = await OwnerOrAllAsync(household, ResponsibilityTopic.Bills,
                    await access.MembersWithAsync(allowance.HouseholdId, HouseholdModule.Rewards, ModuleAccess.Manage, ct), now, ct);
                sent += await SendAsync(allowance.HouseholdId, managers, NotificationKind.AllowanceDue, allowance.UserId, dueAt,
                    $"Mesada de {name} por pagar", null, now, ct);
            }

            return sent;
        }, ct);
    }

    /// <summary>
    /// A área Casa (F4-07, F4-08, F4-12, F4-13), às 9h no fuso da casa: garantia a acabar daqui a 30 dias, manutenção
    /// que vence hoje, IUC no primeiro dia dos meses de pagamento, inspeção daqui a 30 dias, as datas do IRS (se a casa
    /// os quiser), documentos que caducam daqui a 60 e 30 dias (ao dono e a quem gere) e aniversários amanhã. O que
    /// não saiu no seu dia sai até <see cref="CatchUpDays"/> dias depois, com os dias que faltam a contar de hoje.
    /// </summary>
    private async Task<int> HomeRemindersAsync(DateTimeOffset now, CancellationToken ct)
    {
        var households = await db.Households.AsNoTracking().ToListAsync(ct);
        return await EachAsync(households, async household =>
        {
            var today = household.Today(now);
            var days = Enumerable.Range(0, _catchUp ? CatchUpDays + 1 : 1)
                .Select(late => (On: today.AddDays(-late), Late: late))
                .Select(d => (d.On, d.Late, DueAt: ZonedTime.ToInstant(d.On.ToDateTime(HomeRemindersAt), household.TimeZone)))
                .Where(d => IsDue(d.DueAt, now, now.AddTicks(1)))
                .OrderBy(d => d.On)
                .ToList();
            if (days.Count == 0)
            {
                return 0;
            }

            var appliances = await db.Appliances.AsNoTracking().Where(a => a.HouseholdId == household.Id).ToListAsync(ct);
            var documents = await db.HomeDocuments.AsNoTracking()
                .Where(d => d.HouseholdId == household.Id && d.ExpiresOn != null).ToListAsync(ct);
            var contacts = await db.HouseContacts.AsNoTracking()
                .Where(c => c.HouseholdId == household.Id && c.Birthday != null).ToListAsync(ct);
            var pets = await db.Pets.AsNoTracking().Where(p => p.HouseholdId == household.Id).ToDictionaryAsync(p => p.Id, p => p.Name, ct);
            var care = pets.Count == 0
                ? []
                : await db.PetCares.AsNoTracking().Where(c => c.HouseholdId == household.Id && !c.IsFinished).ToListAsync(ct);
            var reminders = days.SelectMany(d => HomeRemindersOf(household, d.On, d.Late, appliances, documents, contacts)
                    .Concat(PetRemindersOf(d.On, d.Late, pets, care))
                    .Where(r => IsOnTime(d.DueAt, now) || !(r.ChangedAt > d.DueAt))
                    .Select(r => (Reminder: r, d.DueAt)))
                .ToList();
            if (reminders.Count == 0)
            {
                return 0;
            }

            var managers = await access.MembersWithAsync(household.Id, HouseholdModule.Home, ModuleAccess.Manage, ct);
            var viewers = await access.MembersWithAsync(household.Id, HouseholdModule.Home, ModuleAccess.View, ct);
            var byTopic = new Dictionary<ResponsibilityTopic, List<Guid>>();
            foreach (var topic in reminders.Select(r => r.Reminder.Topic).Distinct())
            {
                byTopic[topic] = await OwnerOrAllAsync(
                    household, topic, managers, now, ct, topic == ResponsibilityTopic.Pets ? viewers : null);
            }

            return await EachAsync(reminders, r =>
            {
                // Os documentos vão ao dono (se ainda vir a área) e a quem trata disso; os aniversários a quem vê a área; o
                // resto a quem trata do assunto (sem ninguém, a quem gere).
                var handlers = byTopic[r.Reminder.Topic];
                List<Guid> recipients = r.Reminder.Owner is { } who
                    ? [.. handlers.Append(who).Where(viewers.Contains).Distinct()]
                    : r.Reminder.Everyone ? viewers : handlers;
                return SendAsync(household.Id, recipients, r.Reminder.Kind, r.Reminder.Entity, r.DueAt,
                    r.Reminder.Title, null, now, ct, ReasonKey(r.Reminder.Entity, r.Reminder.Reason));
            }, ct);
        }, ct);
    }

    /// <summary>
    /// Os pagamentos, às 9h: uns dias antes e no próprio dia; por pagar, ao 1.º e ao 7.º dia de atraso (o que sai sozinho
    /// da conta só se avisa antes); e 30 e 7 dias antes de acabar o prazo para decidir se o contrato continua (3 dias
    /// antes, numa experiência grátis). Um só aviso por pagamento e por dia, sem valores nem referências. Se o servidor
    /// esteve parado, sai só o mais recente, com as contas feitas a hoje.
    /// </summary>
    private async Task<int> PaymentRemindersAsync(DateTimeOffset now, CancellationToken ct)
    {
        var payments = await db.RecurringPayments.AsNoTracking().Where(p => p.ArchivedAt == null).ToListAsync(ct);
        if (payments.Count == 0)
        {
            return 0;
        }

        var households = await HouseholdsAsync(payments.Select(p => p.HouseholdId), ct);
        // Fora das horas em que há algo a enviar não se lê mais nada.
        var daysOf = households.Values.ToDictionary(h => h.Id, h => Enumerable.Range(0, _catchUp ? CatchUpDays + 1 : 1)
            .Select(late => h.Today(now).AddDays(-late))
            .Select(on => (On: on, DueAt: ZonedTime.ToInstant(on.ToDateTime(HomeRemindersAt), h.TimeZone)))
            .Where(d => IsDue(d.DueAt, now, now.AddTicks(1)))
            .ToList());
        payments = [.. payments.Where(p => daysOf[p.HouseholdId].Count > 0)];
        var ids = payments.Select(p => p.Id).ToList();
        var stored = (await db.PaymentOccurrences.AsNoTracking().Where(o => ids.Contains(o.PaymentId)).ToListAsync(ct))
            .ToLookup(o => o.PaymentId);
        return await EachAsync(payments, async payment =>
        {
            var today = households[payment.HouseholdId].Today(now);
            var occurrences = stored[payment.Id].ToList();
            foreach (var (on, dueAt) in daysOf[payment.HouseholdId])
            {
                if (!IsOnTime(dueAt, now) && payment.UpdatedAt > dueAt || PaymentReminderOf(payment, occurrences, on, today) is not { } title)
                {
                    continue;
                }

                return await SendAsync(payment.HouseholdId, await PaymentRecipientsAsync(payment, households[payment.HouseholdId], now, ct), NotificationKind.PaymentReminder,
                    payment.Id, dueAt, title, null, now, ct);
            }

            return 0;
        }, ct);
    }

    /// <summary>
    /// A despensa, às 9h: o que acaba o prazo daqui a dois dias, num só aviso por casa, a quem trata das refeições. Se o
    /// servidor esteve parado, sai só o mais recente, e só do que ainda está dentro do prazo.
    /// </summary>
    private async Task<int> PantryRemindersAsync(DateTimeOffset now, CancellationToken ct)
    {
        var day = DateOnly.FromDateTime(now.UtcDateTime);
        var (from, until) = (day.AddDays(-1), day.AddDays(PantryReminderDays + 1));
        var items = (await db.PantryItems.AsNoTracking().Where(i => i.ExpiresOn >= from && i.ExpiresOn <= until).ToListAsync(ct))
            .ToLookup(i => i.HouseholdId);
        if (items.Count == 0)
        {
            return 0;
        }

        var households = await HouseholdsAsync(items.Select(i => i.Key), ct);
        return await EachAsync(items, async pantry =>
        {
            var household = households[pantry.Key];
            var today = household.Today(now);
            foreach (var late in Enumerable.Range(0, _catchUp ? PantryReminderDays + 1 : 1))
            {
                var dueAt = ZonedTime.ToInstant(today.AddDays(-late).ToDateTime(HomeRemindersAt), household.TimeZone);
                var expires = today.AddDays(PantryReminderDays - late);
                var names = pantry.Where(i => i.ExpiresOn == expires && (IsOnTime(dueAt, now) || i.UpdatedAt <= dueAt))
                    .Select(i => i.Name).Order(StringComparer.CurrentCultureIgnoreCase).ToList();
                if (!IsDue(dueAt, now, now.AddTicks(1)) || names.Count == 0)
                {
                    continue;
                }

                var managers = await access.MembersWithAsync(household.Id, HouseholdModule.Meals, ModuleAccess.Manage, ct);
                var what = string.Join(", ", names.Take(3)) + (names.Count > 3 ? $" (+{names.Count - 3})" : "");
                return await SendAsync(household.Id, await OwnerOrAllAsync(household, ResponsibilityTopic.Food, managers, now, ct),
                    NotificationKind.PantryExpiring, household.Id, dueAt, $"Para gastar até {expires:dd/MM}: {what}", null, now, ct);
            }

            return 0;
        }, ct);
    }

    /// <summary>As leituras dos contadores, às 9h: no próprio dia e, se continuar por fazer, 3 dias depois. Só a quem trata das contas.</summary>
    private async Task<int> MeterRemindersAsync(DateTimeOffset now, CancellationToken ct)
    {
        var meters = await db.Meters.AsNoTracking().Where(m => m.FirstDue != null).ToListAsync(ct);
        if (meters.Count == 0)
        {
            return 0;
        }

        var households = await HouseholdsAsync(meters.Select(m => m.HouseholdId), ct);
        return await EachAsync(meters, async meter =>
        {
            var household = households[meter.HouseholdId];
            var today = household.Today(now);
            var due = Enumerable.Range(0, _catchUp ? CatchUpDays + 1 : 1)
                .Select(late => today.AddDays(-late))
                .Select(on => (On: on, DueAt: ZonedTime.ToInstant(on.ToDateTime(HomeRemindersAt), household.TimeZone)))
                .Where(d => IsDue(d.DueAt, now, now.AddTicks(1), meter.ScheduleSetAt))
                .ToList();
            if (due.Count == 0)
            {
                return 0;
            }

            var readings = await db.MeterReadings.AsNoTracking().Where(r => r.MeterId == meter.Id).ToListAsync(ct);
            foreach (var (on, dueAt) in due)
            {
                if (meter.NextDue(readings, on) is not { } day || on.DayNumber - day.DayNumber is not (0 or 3))
                {
                    continue;
                }

                var managers = await access.MembersWithAsync(meter.HouseholdId, HouseholdModule.Expenses, ModuleAccess.Manage, ct);
                return await SendAsync(meter.HouseholdId, await OwnerOrAllAsync(household, ResponsibilityTopic.Bills, managers, now, ct),
                    NotificationKind.MeterReading, meter.Id, dueAt,
                    day == today ? $"Está na hora de ler o contador «{meter.Name}»" : $"Falta a leitura do contador «{meter.Name}», de {day:dd/MM}",
                    null, now, ct);
            }

            return 0;
        }, ct);
    }

    /// <summary>O que há a dizer de um pagamento no dia <paramref name="on"/>, escrito com as contas feitas a <paramref name="today"/>.</summary>
    private static string? PaymentReminderOf(
        RecurringPayment p, IReadOnlyCollection<PaymentOccurrence> occurrences, DateOnly on, DateOnly today)
    {
        if (p.RemindDaysBefore is { } before)
        {
            var days = p.Unresolved(occurrences, on.AddDays(before)).Reverse().ToList();
            // O mais urgente primeiro: o que está por pagar, o de hoje, o que aí vem.
            if (!p.IsAutomatic && days.Where(d => on.DayNumber - d.DayNumber is 1 or 7).Select(d => (DateOnly?)d).LastOrDefault() is { } late)
            {
                return $"«{p.Name}» está por pagar desde {late:dd/MM}";
            }

            if (days.Where(d => d == on && !p.IsAutomatic || d == on.AddDays(before)).Select(d => (DateOnly?)d).LastOrDefault() is { } due)
            {
                return (due.DayNumber - today.DayNumber, p.IsAutomatic) switch
                {
                    (< 0, true) => null,
                    (0, true) => $"«{p.Name}» sai da conta hoje",
                    (1, true) => $"«{p.Name}» sai da conta amanhã",
                    (var n, true) => $"«{p.Name}» sai da conta daqui a {n} dias",
                    (< 0, _) => $"«{p.Name}» está por pagar desde {due:dd/MM}",
                    (0, _) => $"«{p.Name}» vence hoje",
                    (1, _) => $"«{p.Name}» vence amanhã",
                    (var n, _) => $"«{p.Name}» vence daqui a {n} dias",
                };
            }
        }

        // Decidir se continua: mesmo sem avisos do pagamento, porque uma renovação falhada custa meses.
        if (p.DecideBy is { } decide && decide >= today)
        {
            var left = decide.DayNumber - on.DayNumber;
            if (p.IsTrial ? left == 3 : left is 30 or 7)
            {
                return p.IsTrial
                    ? $"A experiência de «{p.Name}» acaba: decide até {decide:dd/MM}"
                    : $"«{p.Name}»: decide até {decide:dd/MM} se queres continuar";
            }
        }

        return null;
    }

    /// <summary>O dono, ou quem trata dele; sem ninguém, quem trata das contas ou, na falta dele, quem gere as Despesas. Nunca uma criança, nem quem já não o vê.</summary>
    private async Task<List<Guid>> PaymentRecipientsAsync(RecurringPayment payment, Household household, DateTimeOffset now, CancellationToken ct)
    {
        var children = await db.Memberships.AsNoTracking()
            .Where(m => m.HouseholdId == payment.HouseholdId && m.Role == HouseholdRole.Child).Select(m => m.UserId).ToListAsync(ct);
        if ((payment.OwnerUserId ?? payment.ResponsibleUserId) is { } one)
        {
            var viewers = await access.MembersWithAsync(payment.HouseholdId, HouseholdModule.Expenses, ModuleAccess.View, ct);
            if (viewers.Contains(one) && !children.Contains(one))
            {
                return [one];
            }

            if (payment.OwnerUserId is not null)
            {
                return [];
            }
        }

        List<Guid> managers = [.. (await access.MembersWithAsync(payment.HouseholdId, HouseholdModule.Expenses, ModuleAccess.Manage, ct)).Except(children)];
        return await OwnerOrAllAsync(household, ResponsibilityTopic.Bills, managers, now, ct);
    }

    /// <summary>
    /// Um aviso da Casa. <c>Reason</c> é o texto do próprio dia: identifica o aviso, mesmo que saia depois com outro
    /// número de dias em <c>Title</c>.
    /// </summary>
    private sealed record HomeReminder(
        Guid Entity, string Reason, string Title, Guid? Owner = null, bool Everyone = false, DateTimeOffset? ChangedAt = null,
        NotificationKind Kind = NotificationKind.HomeReminder, ResponsibilityTopic Topic = ResponsibilityTopic.Home);

    /// <summary>
    /// Os cuidados dos animais: as vacinas, as consultas e as desparasitações uma semana antes, tudo no próprio dia, e
    /// uma vez mais se passada uma semana continua por fazer.
    /// </summary>
    private static IEnumerable<HomeReminder> PetRemindersOf(
        DateOnly on, int late, Dictionary<Guid, string> pets, List<Kubico.Domain.Pets.PetCare> care)
    {
        foreach (var c in care)
        {
            var left = c.NextDate.DayNumber - on.DayNumber;
            var early = c.Kind is Kubico.Domain.Pets.PetCareKind.Vaccine or Kubico.Domain.Pets.PetCareKind.Vet or Kubico.Domain.Pets.PetCareKind.Deworming;
            if (left is not (0 or -7) && !(left == 7 && early))
            {
                continue;
            }

            string Title(int days) => $"{pets[c.PetId]}: «{c.Title}»" + days switch
            {
                > 1 => $" daqui a {days} dias",
                1 => " é amanhã",
                0 => " é hoje",
                -1 => " está por fazer desde ontem",
                _ => $" está por fazer há {-days} dias",
            };
            yield return new(c.Id, Title(left), Title(left - late), ChangedAt: c.UpdatedAt, Kind: NotificationKind.PetReminder,
                Topic: ResponsibilityTopic.Pets);
        }
    }

    /// <summary>Os avisos do dia <paramref name="on"/>, escritos <paramref name="late"/> dias depois.</summary>
    private static IEnumerable<HomeReminder> HomeRemindersOf(
        Household household, DateOnly on, int late, List<Appliance> appliances, List<HomeDocument> documents, List<HouseContact> contacts)
    {
        foreach (var a in appliances)
        {
            var topic = a.FirstRegistration is null ? ResponsibilityTopic.Home : ResponsibilityTopic.Car;
            if (a.WarrantyUntil == on.AddDays(30))
            {
                string Title(int days) => $"A garantia de «{a.Name}» acaba daqui a {days} dias";
                yield return new(a.Id, Title(30), Title(30 - late), ChangedAt: a.UpdatedAt, Topic: topic);
            }

            foreach (var task in a.Maintenance.Where(m => m.NextDue == on))
            {
                var title = $"Manutenção: {task.Title} ({a.Name})";
                yield return new(task.Id, title, title, ChangedAt: a.UpdatedAt, Topic: topic);
            }

            if (a.FirstRegistration is { } first && PortugalCalendar.NextInspection(first, on) == on.AddDays(30))
            {
                string Title(int days) => $"Inspeção de «{a.Name}» daqui a {days} dias";
                yield return new(a.Id, Title(30), Title(30 - late), ChangedAt: a.UpdatedAt, Topic: topic);
            }
        }

        // Um só aviso por casa, e não um por carro: o IUC é um pagamento único por pessoa. No ano da matrícula o imposto
        // paga-se no registo: o carro só conta a partir do ano seguinte.
        if (appliances.Any(a => a.FirstRegistration is { } first && first.Year < on.Year))
        {
            foreach (var (_, title) in PortugalCalendar.IucDates(on.Year).Where(d => d.Date == on))
            {
                yield return new(household.Id, title, title, Topic: ResponsibilityTopic.Car);
            }
        }

        if (household.IrsReminders)
        {
            foreach (var ((date, reason), (_, title)) in PortugalCalendar.IrsDates(on.Year).Zip(PortugalCalendar.IrsDates(on.Year, late)))
            {
                if (date == on)
                {
                    yield return new(household.Id, reason, title, Topic: ResponsibilityTopic.Bills);
                }
            }
        }

        foreach (var d in documents)
        {
            var days = d.ExpiresOn!.Value.DayNumber - on.DayNumber;
            if (d.Kind == DocumentKind.Insurance)
            {
                // Para não o renovar é preciso avisar a seguradora com 30 dias: o último aviso tem de chegar antes disso.
                if (days is 60 or 40)
                {
                    var tellBy = d.ExpiresOn.Value.AddDays(-30);
                    string Renewal(int left) => $"«{d.Name}» renova daqui a {left} dias: para mudar, avisa a seguradora até {tellBy:dd/MM}";
                    yield return new(d.Id, Renewal(days), Renewal(days - late), d.OwnerUserId, ChangedAt: d.UpdatedAt);
                }
            }
            else if (days is 60 or 30)
            {
                string Title(int left) => $"«{d.Name}» caduca daqui a {left} dias";
                yield return new(d.Id, Title(days), Title(days - late), d.OwnerUserId, ChangedAt: d.UpdatedAt);
            }
        }

        // Depois do dia de anos já não serve.
        foreach (var c in contacts.Where(c => late <= 1 && Home.HomeEndpoints.NextBirthday(c.Birthday!.Value, on) == on.AddDays(1)))
        {
            var reason = $"Amanhã faz anos: {c.Name}";
            yield return new(c.Id, reason, late == 0 ? reason : $"Hoje faz anos: {c.Name}", Everyone: true);
        }
    }

    private async Task<bool> CanAsync(Guid userId, Guid householdId, HouseholdModule module, ModuleAccess needed, CancellationToken ct) =>
        (await access.MembersWithAsync(householdId, module, needed, ct)).Contains(userId);

    private async Task<List<Guid>> WantsAsync(List<Guid> users, Func<NotificationPreferences, bool> wants, CancellationToken ct)
    {
        var preferences = await db.NotificationPreferences.AsNoTracking()
            .Where(p => users.Contains(p.UserId))
            .ToDictionaryAsync(p => p.UserId, ct);
        var defaults = new NotificationPreferences();
        return [.. users.Where(u => wants(preferences.GetValueOrDefault(u) ?? defaults))];
    }

    private async Task<Dictionary<Guid, Household>> HouseholdsAsync(IEnumerable<Guid> householdIds, CancellationToken ct)
    {
        var ids = householdIds.Distinct().ToList();
        return await db.Households.AsNoTracking().Where(h => ids.Contains(h.Id)).ToDictionaryAsync(h => h.Id, ct);
    }

    /// <summary>
    /// A chave da reserva de um aviso da Casa: a coisa de que fala e o que diz. Só com a coisa, dois avisos do mesmo dia
    /// (a garantia e a inspeção do carro, o IUC e o IRS a 1 de abril) engoliam-se um ao outro.
    /// </summary>
    private static Guid ReasonKey(Guid entity, string title) =>
        new(System.Security.Cryptography.SHA256.HashData([.. entity.ToByteArray(), .. System.Text.Encoding.UTF8.GetBytes(title)]).AsSpan(0, 16));

    /// <summary>
    /// Reserva o envio a cada pessoa (uma linha com índice único) e só a quem conseguiu reservar manda o aviso. Uma
    /// reserva que já existe (outra volta, outro processo) salta-se sem erro. A reserva e o aviso gravam-se juntos: se
    /// algo falhar a meio, nada fica reservado e a volta seguinte tenta outra vez.
    /// </summary>
    private async Task<int> SendAsync(
        Guid householdId,
        IReadOnlyCollection<Guid> recipients,
        NotificationKind kind,
        Guid entityId,
        DateTimeOffset dueAt,
        string title,
        string? body,
        DateTimeOffset now,
        CancellationToken ct,
        Guid? reservationKey = null,
        string? pushTitle = null,
        string? pushBody = null)
    {
        var key = reservationKey ?? entityId;
        var done = await db.SentReminders.AsNoTracking()
            .Where(r => r.Kind == kind && r.EntityId == key && r.DueAt == dueAt && recipients.Contains(r.UserId))
            .Select(r => r.UserId)
            .ToListAsync(ct);
        // Sempre pela mesma ordem: dois processos ao mesmo tempo esperam um pelo outro em vez de se trancarem.
        var missing = recipients.Distinct().Except(done).Order().ToList();
        if (missing.Count == 0)
        {
            return 0;
        }

        var reserved = new List<Guid>();
        List<Notification> created;
        await using (var transaction = await db.Database.BeginTransactionAsync(ct))
        {
            foreach (var userId in missing)
            {
                var reservation = new SentReminder { UserId = userId, Kind = kind, EntityId = key, DueAt = dueAt, SentAt = now };
                db.SentReminders.Add(reservation);
                try
                {
                    await db.SaveChangesAsync(ct);
                    reserved.Add(userId);
                }
                catch (DbUpdateException e) when (ApiExceptionHandler.IsUniqueViolation(e))
                {
                    db.Entry(reservation).State = EntityState.Detached;
                }
            }

            if (reserved.Count == 0)
            {
                return 0;
            }

            created = await notifications.CreateAsync(householdId, reserved, Guid.Empty, kind, title, body, entityId, pushTitle, pushBody);
            await transaction.CommitAsync(ct);
        }

        await notifications.PublishAsync(created);
        logger.LogDebug("{Kind}: {Count} avisos para {Entity}", kind, reserved.Count, entityId);
        return reserved.Count;
    }
}

/// <summary>
/// Corre o <see cref="ReminderService"/> de minuto a minuto (<c>Reminders:Enabled=false</c> desliga-o, como nos testes),
/// e ao arrancar e de 15 em 15 minutos recupera o que ficou para trás. Os artigos recorrentes das compras correm à parte:
/// uma falha nos lembretes não os para.
/// </summary>
public class ReminderWorker(IServiceScopeFactory scopes, Common.WorkerHealth health, ILogger<ReminderWorker> logger)
    : BackgroundService
{
    private const int CatchUpEvery = 15;

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        var every = TimeSpan.FromMinutes(1);
        health.Expect(Common.WorkerHealth.Reminders, every);
        using var timer = new PeriodicTimer(every);
        for (var turn = 0; await timer.WaitForNextTickAsync(stoppingToken); turn++)
        {
            var catchUp = turn % CatchUpEvery == 0;
            var reminders = await RunAsync<ReminderService>(async s =>
            {
                await s.RunAsync(stoppingToken, catchUp);
                return s.Failures == 0;
            }, stoppingToken);
            var recurring = await RunAsync<Shopping.RecurringItemsService>(async s =>
            {
                await s.RunAsync(stoppingToken);
                return true;
            }, stoppingToken);
            if (reminders && recurring)
            {
                health.Succeeded(Common.WorkerHealth.Reminders);
            }
            else
            {
                health.Failed(Common.WorkerHealth.Reminders);
            }
        }
    }

    private async Task<bool> RunAsync<T>(Func<T, Task<bool>> run, CancellationToken stoppingToken)
        where T : notnull
    {
        try
        {
            await using var scope = scopes.CreateAsyncScope();
            return await run(scope.ServiceProvider.GetRequiredService<T>());
        }
        catch (Exception e) when (!stoppingToken.IsCancellationRequested)
        {
            logger.LogError(e, "Falha em {Service}; volta a tentar daqui a um minuto.", typeof(T).Name);
            return false;
        }
    }
}
