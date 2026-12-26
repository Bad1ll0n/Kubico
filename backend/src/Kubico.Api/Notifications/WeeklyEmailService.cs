using Kubico.Api.Calendar;
using Kubico.Api.Common;
using Kubico.Domain.Calendar;
using Kubico.Domain.Chores;
using Kubico.Domain.Households;
using Kubico.Domain.Notifications;
using Kubico.Domain.School;
using Kubico.Domain.Users;
using Kubico.Infrastructure.Persistence;
using Microsoft.AspNetCore.DataProtection;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Options;

namespace Kubico.Api.Notifications;

/// <summary>
/// O resumo semanal por email: ao domingo às 19h (no fuso da casa), o que a pessoa tem nos 7 dias seguintes, dia a dia
/// (eventos, escola, tarefas, pagamentos, anos e animais), e o que está em atraso. Só para quem o ligou
/// (<see cref="NotificationPreferences.WeeklyEmail"/>); uma semana sem nada não dá email.
/// O email passa por serviços de fora: leva só o que a pessoa vê na app, um evento escondido vai como "Compromisso", os
/// pagamentos vão sem valores, e a saúde nunca vai.
/// </summary>
public sealed class WeeklyEmailService(
    KubicoDbContext db,
    HouseholdAccess access,
    IEmailSender sender,
    IOptions<EmailOptions> email,
    IConfiguration configuration,
    IDataProtectionProvider protection,
    TimeProvider clock,
    ILogger<WeeklyEmailService> logger)
{
    public static readonly TimeOnly SentAt = new(19, 0);

    /// <summary>Depois de uma paragem, ainda serve até ao meio-dia de segunda-feira.</summary>
    public static readonly TimeSpan Lateness = TimeSpan.FromHours(17);

    /// <summary>Quantos exemplos cada pessoa pode pedir por dia.</summary>
    public const int ExamplesPerDay = 5;

    private const int MaxPerBlock = 15;

    /// <summary>Com tantas falhas seguidas, o problema é do servidor de email: o resto fica para a volta seguinte.</summary>
    private const int GiveUpAfter = 3;

    private readonly IDataProtector _unsubscribe = protection.CreateProtector("Kubico.WeeklyEmail.Unsubscribe.v1");

    /// <summary>Quantos emails falharam nesta volta e se tentam outra vez.</summary>
    public int Failures { get; private set; }

    private sealed record Recipient(Guid UserId, string Email, string Name, string? Language, Household Household);

    /// <summary>Envia os que estão na hora; devolve quantos saíram.</summary>
    public async Task<int> RunAsync(CancellationToken ct)
    {
        if (!email.Value.Enabled)
        {
            return 0;
        }

        var now = clock.GetUtcNow();
        // Só ao domingo e à segunda, em qualquer fuso, há alguma coisa para ver.
        if (now.DayOfWeek is not (DayOfWeek.Saturday or DayOfWeek.Sunday or DayOfWeek.Monday or DayOfWeek.Tuesday))
        {
            return 0;
        }

        var people = await RecipientsAsync(db.NotificationPreferences.Where(p => p.WeeklyEmail).Select(p => p.UserId), ct);
        var (sent, inARow) = (0, 0);
        foreach (var person in people)
        {
            var today = person.Household.Today(now);
            var sunday = today.AddDays(-(int)today.DayOfWeek);
            var dueAt = ZonedTime.ToInstant(sunday.ToDateTime(SentAt), person.Household.TimeZone);
            if (now < dueAt || now >= dueAt + Lateness)
            {
                continue;
            }

            try
            {
                sent += await SendWeekAsync(person, sunday, dueAt, now, ct) ? 1 : 0;
                inARow = 0;
            }
            catch (Exception e) when (!ct.IsCancellationRequested)
            {
                // Nunca o endereço nem o conteúdo.
                logger.LogError("Um resumo semanal por email não saiu e volta a tentar-se: {Error}", e.GetType().Name);
                Failures++;
                db.ChangeTracker.Clear();
                if (++inARow == GiveUpAfter)
                {
                    break;
                }
            }
        }

        return sent;
    }

    private async Task<bool> SendWeekAsync(Recipient person, DateOnly sunday, DateTimeOffset dueAt, DateTimeOffset now, CancellationToken ct)
    {
        if (await db.SentReminders.AnyAsync(r => r.UserId == person.UserId && r.Kind == NotificationKind.WeeklyEmail
                && r.EntityId == person.Household.Id && r.DueAt == dueAt, ct))
        {
            return false;
        }

        var week = await WeekAsync(person, sunday, ct);
        if (week.IsEmpty)
        {
            return false;
        }

        // Reserva-se antes de enviar (dois processos nunca mandam o mesmo) e larga-se a reserva se o email não sair.
        if (await ReserveAsync(person.UserId, person.Household.Id, dueAt, now, ct) is not { } reservation)
        {
            return false;
        }

        try
        {
            await sender.SendAsync(Compose(person, week, configuration["PublicBaseUrl"]), ct);
            return true;
        }
        catch (EmailRejectedException)
        {
            // O endereço não aceita: fica reservado, para não insistir de 5 em 5 minutos.
            logger.LogWarning("Um resumo semanal foi recusado pelo endereço de destino.");
            return false;
        }
        catch
        {
            // Também quando o servidor está a parar: com a reserva feita, o email perdia-se.
            await db.SentReminders.Where(r => r.Id == reservation).ExecuteDeleteAsync(CancellationToken.None);
            throw;
        }
    }

    /// <summary>
    /// Manda já à pessoa o resumo dos próximos 7 dias de cada casa sua, como exemplo (mesmo sem nada marcado). Devolve
    /// false se já pediu <see cref="ExamplesPerDay"/> hoje.
    /// </summary>
    public async Task<bool> SendExampleAsync(Guid userId, string baseUrl, CancellationToken ct)
    {
        var now = clock.GetUtcNow();
        var day = new DateTimeOffset(now.UtcDateTime.Date, TimeSpan.Zero);
        // Cada exemplo ocupa um dos lugares do dia: o índice único não deixa dois pedidos ficarem com o mesmo.
        Guid? place = null;
        for (var i = 0; i < ExamplesPerDay && place is null; i++)
        {
            place = await ReserveAsync(userId, userId, day.AddSeconds(i), now, ct);
        }

        if (place is null)
        {
            return false;
        }

        foreach (var person in await RecipientsAsync(db.Users.Where(u => u.Id == userId).Select(u => u.Id), ct))
        {
            var week = await WeekAsync(person, person.Household.Today(now), ct);
            await sender.SendAsync(Compose(person, week, baseUrl), ct);
        }

        return true;
    }

    /// <summary>De quem é a ligação "Deixar de receber"; null se não for válida.</summary>
    public Guid? ReadUnsubscribeToken(string? token)
    {
        try
        {
            return token is null ? null : Guid.Parse(_unsubscribe.Unprotect(token));
        }
        catch (Exception e) when (e is System.Security.Cryptography.CryptographicException or FormatException)
        {
            return null;
        }
    }

    private EmailMessage Compose(Recipient person, WeekAhead week, string? baseUrl)
    {
        var url = string.IsNullOrWhiteSpace(baseUrl)
            ? null
            : $"{baseUrl.TrimEnd('/')}/api/email/unsubscribe?token={_unsubscribe.Protect(person.UserId.ToString())}";
        return WeeklyEmailContent.Compose(person.Email, week, Texts.Normalize(person.Language), url);
    }

    private async Task<Guid?> ReserveAsync(Guid userId, Guid entityId, DateTimeOffset dueAt, DateTimeOffset now, CancellationToken ct)
    {
        var reservation = new SentReminder
        {
            UserId = userId, Kind = NotificationKind.WeeklyEmail, EntityId = entityId, DueAt = dueAt, SentAt = now,
        };
        db.SentReminders.Add(reservation);
        try
        {
            await db.SaveChangesAsync(ct);
            return reservation.Id;
        }
        catch (DbUpdateException e) when (ApiExceptionHandler.IsUniqueViolation(e))
        {
            return null;
        }
        finally
        {
            db.Entry(reservation).State = EntityState.Detached;
        }
    }

    private async Task<List<Recipient>> RecipientsAsync(IQueryable<Guid> users, CancellationToken ct) =>
        await db.Memberships.AsNoTracking()
            .Where(m => users.Contains(m.UserId) && m.User.Email != null)
            .OrderBy(m => m.UserId).ThenBy(m => m.JoinedAt)
            .Select(m => new Recipient(m.UserId, m.User.Email!, m.User.DisplayName, m.User.Language, m.Household))
            .ToListAsync(ct);

    /// <summary>O que a pessoa tem na casa nos 7 dias a seguir a <paramref name="today"/>.</summary>
    private async Task<WeekAhead> WeekAsync(Recipient person, DateOnly today, CancellationToken ct)
    {
        var (userId, household) = (person.UserId, person.Household);
        var language = Texts.Normalize(person.Language);
        string T(string text) => Texts.Translate(text, language);
        var (from, to) = (today.AddDays(1), today.AddDays(7));
        var zone = household.TimeZone;
        var (start, end) = (ZonedTime.StartOfDay(from, zone), ZonedTime.StartOfDay(to.AddDays(1), zone));
        var days = new SortedDictionary<DateOnly, List<WeekLine>>();
        var overdue = new List<WeekLine>();

        void Add(DateOnly day, string tag, string text)
        {
            if (!days.TryGetValue(day, out var lines))
            {
                days[day] = lines = [];
            }

            lines.Add(new WeekLine(tag, text));
        }

        void Due(DateOnly day, string tag, string text)
        {
            if (day < from)
            {
                overdue.Add(new WeekLine(tag, day < today ? $"{text} ({day:dd/MM})" : text));
            }
            else
            {
                Add(day, tag, text);
            }
        }

        async Task<bool> CanAsync(HouseholdModule module, ModuleAccess needed) =>
            (await access.RequireAsync(userId, household.Id, module, needed, ct)).Error is null;

        if (await CanAsync(HouseholdModule.Calendar, ModuleAccess.View))
        {
            var events = await db.CalendarEvents.AsNoTracking()
                .OpenTo(userId)
                .Where(e => e.HouseholdId == household.Id)
                .Where(e => (e.Recurrence != null && (e.RecurrenceEndDate == null || e.RecurrenceEndDate >= from))
                    || (e.StartsAt < end && e.EndsAt > start)
                    || (e.StartDate <= to && e.EndDate >= from))
                .ToListAsync(ct);
            foreach (var o in events
                .Where(e => e.ParticipantUserIds.Count == 0 || e.ParticipantUserIds.Contains(userId)
                    || e.DropOffUserId == userId || e.PickUpUserId == userId)
                .SelectMany(e => e.Occurrences(start, end, zone))
                .OrderBy(o => !o.IsAllDay).ThenBy(o => o.Start).ThenBy(o => o.Event.Id))
            {
                var local = TimeZoneInfo.ConvertTime(o.Start, zone);
                var first = o.StartDate ?? DateOnly.FromDateTime(local.DateTime);
                var text = o.Event.IsHidden ? T("Compromisso")
                    : string.IsNullOrWhiteSpace(o.Event.Location) ? o.Event.Title
                    : $"{o.Event.Title} · {o.Event.Location}";
                if (o.EndDate is { } last && last > first)
                {
                    text += " (" + Texts.Format(language, "até {0}", last.ToString("dd/MM", System.Globalization.CultureInfo.InvariantCulture)) + ")";
                }

                // Um que já vem de trás mostra-se no primeiro dia.
                Add(first < from ? from : first, o.IsAllDay || first < from ? T("Todo o dia") : $"{local:HH:mm}", text);
            }
        }

        await AddSchoolAsync();

        if (await CanAsync(HouseholdModule.Chores, ModuleAccess.Participate))
        {
            var chores = await db.Chores.AsNoTracking()
                .Where(c => c.HouseholdId == household.Id && c.ArchivedAt == null && c.CompletedAt == null)
                .Where(c => c.AssigneeUserId == userId || c.AssigneeUserId == null)
                .Where(c => c.DueDate != null && c.DueDate <= to)
                .OrderBy(c => c.DueDate).ThenBy(c => c.Title)
                .ToListAsync(ct);
            foreach (var c in chores)
            {
                Due(c.DueDate!.Value, T("Tarefa"), c.Title);
            }
        }

        var (viewer, paymentsError) = await Payments.PaymentEndpoints.RequireAsync(userId, household.Id, ModuleAccess.View, access, ct);
        if (paymentsError is null)
        {
            // Como no resumo da manhã: os que a pessoa trata, ou que não são de ninguém em especial. Sem valores.
            foreach (var p in (await Payments.PaymentQueries.UpToAsync(db, household.Id, viewer, today, to, ct))
                .Where(p => p.CanPay && !p.IsAutomatic && (p.IsPersonal || p.ResponsibleUserId is null || p.ResponsibleUserId == userId)))
            {
                Due(p.DueDate, T("Pagar"), p.IsPersonal ? T("Um pagamento pessoal") : p.Name);
            }
        }

        if (await CanAsync(HouseholdModule.Home, ModuleAccess.View))
        {
            var contacts = await db.HouseContacts.AsNoTracking()
                .Where(c => c.HouseholdId == household.Id && c.Birthday != null).ToListAsync(ct);
            foreach (var c in contacts)
            {
                var birthday = Home.HomeEndpoints.NextBirthday(c.Birthday!.Value, from);
                if (birthday <= to)
                {
                    Add(birthday, T("Faz anos"), c.Name);
                }
            }

            var care = await db.PetCares.AsNoTracking()
                .Where(c => c.HouseholdId == household.Id && !c.IsFinished && c.NextDate >= from && c.NextDate <= to)
                .Join(db.Pets, c => c.PetId, p => p.Id, (c, p) => new { c.NextDate, c.Title, p.Name })
                .ToListAsync(ct);
            foreach (var c in care)
            {
                Add(c.NextDate, T("Animais"), $"{c.Name}: {c.Title}");
            }
        }

        var done = 0;
        if (await CanAsync(HouseholdModule.Chores, ModuleAccess.View))
        {
            var since = ZonedTime.StartOfDay(today.AddDays(-6), zone);
            done = await db.Set<ChoreCompletion>().AsNoTracking()
                .CountAsync(c => c.Chore.HouseholdId == household.Id && c.CompletedAt >= since && c.RejectedAt == null, ct);
        }

        return new WeekAhead(
            person.Name, household.Name, from, Short(overdue), [.. days.Select(d => new WeekDay(d.Key, Short(d.Value)))], done);

        // A escola: a minha e, para os adultos, a das crianças (com o nome).
        async Task AddSchoolAsync()
        {
            var members = await db.Memberships.AsNoTracking()
                .Where(m => m.HouseholdId == household.Id)
                .Select(m => new { m.UserId, m.Role, m.User.DisplayName })
                .ToListAsync(ct);
            var adult = members.Any(m => m.UserId == userId && m.Role.CanManageContent());
            var students = members.Where(m => m.UserId == userId || (adult && m.Role == HouseholdRole.Child))
                .ToDictionary(m => m.UserId, m => m.DisplayName);
            var ids = students.Keys.ToList();
            var works = await db.SchoolWorks.AsNoTracking()
                .Where(w => w.HouseholdId == household.Id && ids.Contains(w.UserId) && w.DoneAt == null && w.DueDate >= from && w.DueDate <= to)
                .OrderBy(w => w.DueDate).ThenBy(w => w.CreatedAt)
                .ToListAsync(ct);
            foreach (var w in works)
            {
                var tag = w.Kind switch
                {
                    SchoolWorkKind.Test => "Teste",
                    SchoolWorkKind.Bring => "Levar",
                    _ => "Trabalho",
                };
                Add(w.DueDate, T(tag), w.UserId == userId ? w.Label : $"{students[w.UserId]}: {w.Label}");
            }
        }

        IReadOnlyList<WeekLine> Short(List<WeekLine> lines) => lines.Count <= MaxPerBlock
            ? lines
            : [.. lines.Take(MaxPerBlock), new WeekLine("+", Texts.Format(language, "mais {0} na app", lines.Count - MaxPerBlock))];
    }
}

/// <summary>
/// Corre o <see cref="WeeklyEmailService"/> de 5 em 5 minutos, à parte dos lembretes: um servidor de email lento não os
/// atrasa. Sem email configurado, ou com <c>Reminders:Enabled=false</c> (como nos testes), não corre.
/// </summary>
public sealed class WeeklyEmailWorker(
    IServiceScopeFactory scopes, WorkerHealth health, IOptions<EmailOptions> email, ILogger<WeeklyEmailWorker> logger) : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        if (!email.Value.Enabled)
        {
            return;
        }

        var every = TimeSpan.FromMinutes(5);
        health.Expect(WorkerHealth.WeeklyEmail, every);
        using var timer = new PeriodicTimer(every);
        while (await timer.WaitForNextTickAsync(stoppingToken))
        {
            var ok = false;
            try
            {
                await using var scope = scopes.CreateAsyncScope();
                var service = scope.ServiceProvider.GetRequiredService<WeeklyEmailService>();
                await service.RunAsync(stoppingToken);
                ok = service.Failures == 0;
            }
            catch (Exception e) when (!stoppingToken.IsCancellationRequested)
            {
                logger.LogError(e, "Os resumos semanais por email falharam; voltam a tentar-se daqui a 5 minutos.");
            }

            if (ok)
            {
                health.Succeeded(WorkerHealth.WeeklyEmail);
            }
            else
            {
                health.Failed(WorkerHealth.WeeklyEmail);
            }
        }
    }
}
