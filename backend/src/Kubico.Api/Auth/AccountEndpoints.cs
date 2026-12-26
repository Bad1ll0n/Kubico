using System.ComponentModel.DataAnnotations;
using System.Security.Claims;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using Kubico.Api.Calendar;
using Kubico.Api.Common;
using Kubico.Api.Households;
using Kubico.Api.Realtime;
using Kubico.Domain.Households;
using Kubico.Domain.Users;
using Kubico.Infrastructure.Persistence;
using Microsoft.AspNetCore.Identity;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.DataProtection;
using Microsoft.EntityFrameworkCore;

namespace Kubico.Api.Auth;

public record DeleteAccountRequest([property: Required] string Password);

/// <summary>O nome que os outros membros veem.</summary>
public record ChangeNameRequest([property: Required, StringLength(100, MinimumLength = 1)] string DisplayName);

/// <summary>O emoji do avatar (um só, como "🦊"); null tira-o e volta a inicial.</summary>
public record AvatarRequest([property: StringLength(16)] string? Emoji);

/// <summary>Mudar a palavra-passe sabendo a atual (a nova tem as mesmas regras do registo).</summary>
public record ChangePasswordRequest(
    [property: Required] string CurrentPassword,
    [property: Required, StringLength(128, MinimumLength = 8)] string NewPassword);

public record TwoFactorStatusDto(bool Enabled, int RecoveryCodesLeft);

/// <summary>Para ligar: o segredo (para escrever à mão) e o endereço que vai no código QR.</summary>
public record TwoFactorSetupDto(string Secret, string Uri);

public record TwoFactorCodeRequest([property: Required] string Code);

/// <summary>Ficou ligada. Os códigos de recuperação só se mostram desta vez.</summary>
public record TwoFactorEnabledDto(IReadOnlyList<string> RecoveryCodes);

public record DisableTwoFactorRequest([property: Required] string Password, [property: Required] string Code);

/// <summary>Começar a ligar a 2FA pede a palavra-passe: quem só tem uma sessão aberta não tranca a pessoa fora da conta.</summary>
public record TwoFactorSetupRequest([property: Required] string Password);

/// <summary>
/// O que acontece a cada casa se a conta for apagada: <c>Deleted</c> (mais ninguém tem conta: a casa é apagada),
/// <c>AdminPassesTo</c> (a administração passa para <c>SuccessorName</c>), <c>Blocked</c> (é o único administrador e não
/// há outro adulto: tem de passar a administração antes) ou <c>Leaves</c> (sai, e a casa continua como está).
/// <c>BalanceCents</c> é o que a pessoa tem por acertar nas despesas (positivo: a receber; negativo: deve).
/// </summary>
public record AccountDeletionHouseholdDto(
    Guid HouseholdId, string HouseholdName, string Outcome, string? SuccessorName, int BalanceCents = 0);

/// <summary>"pt" ou "en".</summary>
public record LanguageRequest([property: Required] string Language);

/// <summary>
/// A minha conta (RGPD): descarregar tudo o que o Kubico guarda sobre mim, e apagar a conta. Ao apagar, sai de todas
/// as casas como se saísse de cada uma (a administração passa a outra pessoa se for preciso, e as casas onde mais
/// ninguém tem conta são apagadas).
/// </summary>
public static class AccountEndpoints
{
    private static readonly JsonSerializerOptions ExportJson = new()
    {
        WriteIndented = true,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };

    public static RouteGroupBuilder MapAccountEndpoints(this RouteGroupBuilder api)
    {
        var account = api.MapGroup("/account").WithTags("Auth").RequireAuthorization();

        // Ações sensíveis: só com a sessão ativa (terminar a sessão noutro lado corta-as logo).
        account.MapGet("/export", Export).RequireActiveSession();
        account.MapGet("/deletion", DeletionPreview);
        account.MapDelete("/", DeleteAccount).RequireActiveSession();
        account.MapGet("/2fa", GetTwoFactor);
        account.MapPost("/2fa/setup", SetUpTwoFactor).RequireActiveSession();
        account.MapPost("/2fa/enable", EnableTwoFactor).RequireActiveSession();
        account.MapPost("/2fa/disable", DisableTwoFactor).RequireActiveSession();
        account.MapPut("/language", SetLanguage);
        account.MapPut("/password", ChangePassword).RequireActiveSession();
        account.MapPut("/name", ChangeName);
        account.MapPut("/avatar", SetAvatar);
        return api;
    }

    /// <summary>Um ficheiro JSON com os dados da conta e o que a pessoa fez em cada casa.</summary>
    private static async Task<IResult> Export(
        ClaimsPrincipal principal, KubicoDbContext db, TimeProvider clock, IDataProtectionProvider protection, CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var user = await db.Users.AsNoTracking().SingleOrDefaultAsync(u => u.Id == userId, ct);
        if (user is null)
        {
            return Results.Unauthorized();
        }

        var households = await db.Memberships.AsNoTracking()
            .Where(m => m.UserId == userId)
            .Select(m => new { m.HouseholdId, m.Household.Name, m.Role, m.Color, m.JoinedAt })
            .ToListAsync(ct);
        var names = households.ToDictionary(h => h.HouseholdId, h => h.Name);
        string? Casa(Guid? id) => id is { } value ? names.GetValueOrDefault(value) : null;

        var completions = await db.ChoreCompletions.AsNoTracking()
            .Where(c => c.UserId == userId)
            .Select(c => new { c.Chore.HouseholdId, c.Chore.Title, c.Points, c.CompletedAt, c.PhotoId, c.RejectedAt })
            .ToListAsync(ct);
        var shopping = await db.ShoppingItems.AsNoTracking()
            .Where(i => i.AddedByUserId == userId)
            .Select(i => new { i.List.HouseholdId, Lista = i.List.Name, i.Name, i.Quantity, i.CreatedAt })
            .ToListAsync(ct);
        var events = await db.CalendarEvents.AsNoTracking()
            .OpenTo(userId)
            .Where(e => e.CreatedByUserId == userId || e.ParticipantUserIds.Contains(userId)
                || e.DropOffUserId == userId || e.PickUpUserId == userId)
            .ToListAsync(ct);
        var expenses = await db.Expenses.AsNoTracking()
            .Where(e => e.PaidByUserId == userId || e.CreatedByUserId == userId || e.Shares.Any(s => s.UserId == userId))
            .ToListAsync(ct);
        var paid = await db.PaymentOccurrences.AsNoTracking().Where(o => o.PaidByUserId == userId).ToListAsync(ct);
        var paidIds = paid.Select(o => o.PaymentId).ToList();
        var payments = await db.RecurringPayments.AsNoTracking()
            .Where(p => p.OwnerUserId == userId || p.OwnerUserId == null
                && (p.ResponsibleUserId == userId || p.CreatedByUserId == userId || p.SplitWith.Contains(userId) || paidIds.Contains(p.Id)))
            .ToListAsync(ct);
        var documents = await db.HomeDocuments.AsNoTracking().Where(d => d.OwnerUserId == userId).ToListAsync(ct);
        var files = await DocumentFilesAsync(db, documents.Select(d => d.Id).ToList(), ct);
        // As fotografias que pôs no mural, como os ficheiros do cofre (tipo e conteúdo em base64).
        var wallPhotos = (await db.WallPhotos.AsNoTracking()
                .Where(f => db.WallPosts.Any(p => p.Id == f.PostId && p.AuthorUserId == userId))
                .Select(f => new { f.PostId, f.ContentType, f.Data })
                .ToListAsync(ct))
            .ToDictionary(f => f.PostId, f => (object)new { Tipo = f.ContentType, Conteudo = Convert.ToBase64String(f.Data) });

        var export = new
        {
            ExportadoEm = clock.GetUtcNow(),
            Conta = new
            {
                user.Id, Nome = user.DisplayName, user.Email, CriadaEm = user.CreatedAt, DataDeNascimento = user.BirthDate,
                VerificacaoEmDoisPassos = user.TwoFactorEnabled, Lingua = user.Language, Avatar = user.AvatarEmoji,
                Fotografia = await db.UserPhotos.AsNoTracking().Where(p => p.UserId == userId)
                    .Select(p => new { Tipo = p.ContentType, Base64 = Convert.ToBase64String(p.Data) }).SingleOrDefaultAsync(ct),
            },
            Casas = households.Select(h => new { Casa = h.Name, Papel = h.Role.ToString(), Cor = h.Color, EntrouEm = h.JoinedAt }),
            Sessoes = await db.RefreshTokens.AsNoTracking()
                .Where(t => t.UserId == userId)
                .Select(t => new { Dispositivo = t.Device, IniciadaEm = t.CreatedAt, ExpiraEm = t.ExpiresAt, TerminadaEm = t.RevokedAt })
                .ToListAsync(ct),
            PreferenciasDeAvisos = await db.NotificationPreferences.AsNoTracking()
                .Where(p => p.UserId == userId)
                .Select(p => new
                {
                    Envio = p.Delivery.ToString(), ResumoAs = p.DigestAt, SilencioDas = p.QuietFrom, SilencioAte = p.QuietUntil,
                    Fuso = p.TimeZoneId, ResumoDaManha = p.MorningSummary, ResumoDaManhaAs = p.MorningAt, ResumoDaSemana = p.WeeklySummary,
                    ResumoPorEmail = p.WeeklyEmail,
                })
                .SingleOrDefaultAsync(ct),
            Telemoveis = await db.PushDevices.AsNoTracking()
                .Where(d => d.UserId == userId)
                .Select(d => new { Plataforma = d.Platform, RegistadoEm = d.CreatedAt, VistoEm = d.LastSeenAt })
                .ToListAsync(ct),
            Avisos = (await db.Notifications.AsNoTracking()
                .Where(n => n.UserId == userId)
                .Select(n => new { n.HouseholdId, n.Title, n.Body, n.CreatedAt, n.ReadAt })
                .ToListAsync(ct))
                .Select(n => new { Casa = Casa(n.HouseholdId), Titulo = n.Title, Texto = n.Body, CriadoEm = n.CreatedAt, LidoEm = n.ReadAt }),
            TarefasFeitas = completions.Select(c => new
            {
                Casa = Casa(c.HouseholdId), Tarefa = c.Title, Pontos = c.Points, FeitaEm = c.CompletedAt,
                ComFoto = c.PhotoId != null, NaoAceite = c.RejectedAt != null,
            }),
            ArtigosDeCompras = shopping.Select(i => new { Casa = Casa(i.HouseholdId), i.Lista, Artigo = i.Name, Quantidade = i.Quantity, AdicionadoEm = i.CreatedAt }),
            Compras = (await db.PurchaseRecords.AsNoTracking()
                .Where(p => p.UserId == userId)
                .Select(p => new { p.HouseholdId, p.Name, p.PurchasedAt })
                .ToListAsync(ct))
                .Select(p => new { Casa = Casa(p.HouseholdId), Artigo = p.Name, CompradoEm = p.PurchasedAt }),
            Despesas = expenses.Select(e => new
            {
                Casa = Casa(e.HouseholdId), Despesa = e.Description, Categoria = e.Category, Cents = e.AmountCents, Dia = e.Date,
                PagaPorMim = e.PaidByUserId == userId, RegistadaPorMim = e.CreatedByUserId == userId,
                AMinhaParteCents = e.Shares.Where(s => s.UserId == userId).Sum(s => s.AmountCents),
            }),
            Acertos = (await db.Settlements.AsNoTracking()
                .Where(s => s.FromUserId == userId || s.ToUserId == userId || s.CreatedByUserId == userId)
                .ToListAsync(ct))
                .Select(s => new
                {
                    Casa = Casa(s.HouseholdId), Cents = s.AmountCents, Dia = s.Date,
                    PagoPorMim = s.FromUserId == userId, RecebidoPorMim = s.ToUserId == userId,
                }),
            Pagamentos = payments.Select(p => new
            {
                Casa = Casa(p.HouseholdId), Pagamento = p.Name, Tipo = p.Category.ToString(), Cents = p.AmountCents, Varia = p.IsVariable,
                Forma = p.Method.ToString(), Repete = p.Unit.ToString(), DeQuantosEmQuantos = p.Interval, Desde = p.FirstDue,
                AcabaEm = p.EndDate, FimDoContrato = p.ContractEnd, DiasDeAviso = p.NoticeDays, Notas = p.Notes,
                SoMeu = p.OwnerUserId == userId, TratoEu = p.OwnerUserId == userId || p.ResponsibleUserId == userId,
                Divido = p.SplitWith.Contains(userId), TerminadoEm = p.ArchivedAt,
                PagosPorMim = paid.Where(o => o.PaymentId == p.Id).OrderBy(o => o.DueDate)
                    .Select(o => new { Vencimento = o.DueDate, Cents = o.AmountCents, PagoEm = o.PaidOn }),
            }),
            Documentos = documents.Select(d => new
            {
                Casa = Casa(d.HouseholdId), Documento = d.Name, Tipo = d.Kind.ToString(), Validade = d.ExpiresOn,
                Numero = Home.HomeEndpoints.UnprotectNumber(protection, d.ProtectedNumber),
                Ficheiros = files[d.Id],
            }),
            CasaInteligente = (await db.SmartHomeConnections.AsNoTracking().Where(c => c.ConnectedByUserId == userId).ToListAsync(ct))
                .Select(c => new { Casa = Casa(c.HouseholdId), Endereco = c.BaseUrl, LigadaEm = c.ConnectedAt }),
            RegrasDaCasaInteligente = (await db.SmartHomeRules.AsNoTracking()
                .Where(r => r.CreatedByUserId == userId || r.AssigneeUserId == userId)
                .ToListAsync(ct))
                .Select(r => new
                {
                    Casa = Casa(r.HouseholdId), Entidade = r.EntityName ?? r.EntityId, Estado = r.ToState, Tarefa = r.ChoreTitle,
                    Pontos = r.Points, CriadaPorMim = r.CreatedByUserId == userId, CriadaEm = r.CreatedAt,
                }),
            Mealheiros = (await db.SavingsGoals.AsNoTracking().Where(g => g.OwnerUserId == userId).ToListAsync(ct))
                .Select(g => new { Casa = Casa(g.HouseholdId), g.Name, Objetivo = g.TargetCents, Prazo = g.Deadline }),
            MovimentosDePoupanca = (await db.SavingsMovements.AsNoTracking().Where(m => m.UserId == userId).ToListAsync(ct))
                .Select(m => new { Casa = Casa(m.HouseholdId), Valor = m.AmountCents, Nota = m.Note, Data = m.Date }),
            Saude = (await db.HealthProfiles.AsNoTracking().Where(h => h.UserId == userId).ToListAsync(ct))
                .Select(h => new { Casa = Casa(h.HouseholdId), Ficha = Health.HealthEndpoints.Read(protection, h.ProtectedData), PartilhadaComOsAdultos = h.SharedWithAdults }),
            Medicamentos = (await db.Medications.AsNoTracking().Where(m => m.UserId == userId).ToListAsync(ct))
                .Select(m => new { Casa = Casa(m.HouseholdId), m.Name, m.Dose, Horas = m.Times, Inicio = m.StartDate, Fim = m.EndDate, Notas = m.Notes }),
            Escola = (await db.SchoolCards.AsNoTracking().Where(c => c.UserId == userId).ToListAsync(ct))
                .Select(c => new { Casa = Casa(c.HouseholdId), Nome = c.School, Turma = c.ClassName, Professor = c.Teacher, Contacto = c.TeacherContact, Telefone = c.SchoolPhone, Notas = c.Notes, FeriasAte = c.PausedUntil }),
            Horario = (await db.SchoolLessons.AsNoTracking().Where(l => l.UserId == userId).ToListAsync(ct))
                .Select(l => new { Casa = Casa(l.HouseholdId), Dia = l.Day.ToString(), Inicio = l.StartTime, Fim = l.EndTime, Disciplina = l.Subject, Sala = l.Room }),
            TrabalhosDaEscola = (await db.SchoolWorks.AsNoTracking().Where(w => w.UserId == userId).ToListAsync(ct))
                .Select(w => new { Casa = Casa(w.HouseholdId), Tipo = w.Kind.ToString(), Disciplina = w.Subject, w.Title, Para = w.DueDate, Notas = w.Notes, Nota = w.Result, FeitoEm = w.DoneAt }),
            Chegadas = (await db.CheckIns.AsNoTracking().Where(c => c.UserId == userId).ToListAsync(ct))
                .Select(c => new { Casa = Casa(c.HouseholdId), Sitio = c.Label ?? c.Place.ToString(), Em = c.CreatedAt }),
            Mural = (await db.WallPosts.AsNoTracking().Where(p => p.AuthorUserId == userId).ToListAsync(ct))
                .Select(p => new
                {
                    Casa = Casa(p.HouseholdId), Mensagem = p.Text, Fixada = p.IsPinned, CriadaEm = p.CreatedAt, Dia = p.MemoryDate, Memoria = p.IsMemory,
                    Fotografia = p.HasPhoto ? wallPhotos.GetValueOrDefault(p.Id) : null,
                }),
            ReacoesNoMural = (await db.WallReactions.AsNoTracking().Where(r => r.UserId == userId)
                .Join(db.WallPosts, r => r.PostId, p => p.Id, (r, p) => new { p.HouseholdId, r.Emoji, r.CreatedAt })
                .ToListAsync(ct))
                .Select(r => new { Casa = Casa(r.HouseholdId), Reacao = r.Emoji, Em = r.CreatedAt }),
            Votacoes = (await db.Polls.AsNoTracking().Where(p => p.CreatedByUserId == userId).ToListAsync(ct))
                .Select(p => new { Casa = Casa(p.HouseholdId), Pergunta = p.Question, Respostas = p.Options, CriadaEm = p.CreatedAt }),
            Votos = (await db.PollVotes.AsNoTracking().Where(v => v.UserId == userId)
                .Join(db.Polls, v => v.PollId, p => p.Id, (v, p) => new { p.HouseholdId, p.Question, p.Options, v.Choices, v.VotedAt })
                .ToListAsync(ct))
                .Select(v => new { Casa = Casa(v.HouseholdId), Pergunta = v.Question, Votei = v.Choices.Select(c => v.Options[c]), Em = v.VotedAt }),
            AssuntosDeQueTrato = (await db.Responsibilities.AsNoTracking().Where(r => r.UserId == userId).ToListAsync(ct))
                .Select(r => new { Casa = Casa(r.HouseholdId), Assunto = r.Title ?? Planning.ResponsibilityEndpoints.Name(r.Topic) }),
            ReunioesDaSemana = (await db.WeeklyMeetings.AsNoTracking().Where(m => m.FinishedByUserId == userId).ToListAsync(ct))
                .Select(m => new { Casa = Casa(m.HouseholdId), Semana = m.WeekOf, Combinado = m.Notes }),
            FicarComAsCriancas = (await db.CareStays.AsNoTracking()
                    .Where(s => s.CaregiverUserId == userId || s.CreatedByUserId == userId).ToListAsync(ct))
                .Select(s => new { Casa = Casa(s.HouseholdId), QuemFica = s.CaregiverName, Inicio = s.StartsAt, Fim = s.EndsAt, Notas = s.CreatedByUserId == userId ? Care.CareEndpoints.NotesOf(s, protection) : null }),
            CalendariosDeFora = (await db.OutsideCalendars.AsNoTracking().Where(c => c.CreatedByUserId == userId).ToListAsync(ct))
                .Select(c => new { Casa = Casa(c.HouseholdId), Nome = c.Name, Endereco = Calendar.OutsideCalendarService.UrlOf(c, protection), CriadoEm = c.CreatedAt }),
            Recados = (await db.HouseNotes.AsNoTracking().Where(n => n.CreatedByUserId == userId).ToListAsync(ct))
                .Select(n => new { Casa = Casa(n.HouseholdId), Recado = n.Text, CriadoEm = n.CreatedAt }),
            ReceitasCriadas = (await db.Recipes.AsNoTracking()
                .Where(r => r.CreatedByUserId == userId)
                .Select(r => new { r.HouseholdId, r.Title, r.CreatedAt })
                .ToListAsync(ct))
                .Select(r => new { Casa = Casa(r.HouseholdId), Receita = r.Title, CriadaEm = r.CreatedAt }),
            ModelosDeListas = (await db.ListTemplates.AsNoTracking().Where(t => t.CreatedByUserId == userId).ToListAsync(ct))
                .Select(t => new { Casa = Casa(t.HouseholdId), Modelo = t.Name, Artigos = t.Items.Select(i => i.Name), CriadoEm = t.CreatedAt }),
            Animais = (await db.Pets.AsNoTracking().Where(p => p.CreatedByUserId == userId).ToListAsync(ct))
                .Select(p => new { Casa = Casa(p.HouseholdId), Nome = p.Name, Especie = p.Species.ToString(), Raca = p.Breed, Nascimento = p.BirthDate, Chip = p.Chip, Veterinario = p.VetName, Telefone = p.VetPhone, Racao = p.Food, Notas = p.Notes }),
            CuidadosDosAnimais = (await db.PetRecords.AsNoTracking().Where(r => r.CreatedByUserId == userId).ToListAsync(ct))
                .Select(r => new { Casa = Casa(r.HouseholdId), Cuidado = r.Title, Em = r.Date, PesoEmGramas = r.WeightGrams, Notas = r.Notes }),
            RefeicoesDosAnimais = (await db.PetMeals.AsNoTracking().Where(m => m.UserId == userId).ToListAsync(ct))
                .Select(m => new { Casa = Casa(m.HouseholdId), Em = m.At }),
            Despensa = (await db.PantryItems.AsNoTracking().Where(i => i.AddedByUserId == userId).ToListAsync(ct))
                .Select(i => new { Casa = Casa(i.HouseholdId), Artigo = i.Name, Quantidade = i.Quantity, Validade = i.ExpiresOn, CriadoEm = i.CreatedAt }),
            Contadores = (await db.Meters.AsNoTracking().Where(m => m.CreatedByUserId == userId).ToListAsync(ct))
                .Select(m => new { Casa = Casa(m.HouseholdId), Nome = m.Name, Tipo = m.Kind.ToString(), Referencia = m.Reference, Telefone = m.Phone, Notas = m.Notes }),
            LeiturasDosContadores = (await db.MeterReadings.AsNoTracking().Where(r => r.CreatedByUserId == userId)
                .Join(db.Meters, r => r.MeterId, m => m.Id, (r, m) => new { Reading = r, m.Name }).ToListAsync(ct))
                .Select(r => new { Casa = Casa(r.Reading.HouseholdId), Contador = r.Name, Dia = r.Reading.Date, Numeros = r.Reading.Values }),
            OsMeusLembretes = (await db.EventReminders.AsNoTracking()
                .Where(r => r.UserId == userId)
                .Join(db.CalendarEvents.OpenTo(userId), r => r.EventId, e => e.Id, (r, e) => new { e.HouseholdId, e.Title, r.Minutes })
                .ToListAsync(ct))
                .Select(r => new { Casa = Casa(r.HouseholdId), Evento = r.Title, MinutosAntes = r.Minutes }),
            Eventos = events.Select(e => new
            {
                Casa = Casa(e.HouseholdId), Evento = e.Title, Notas = e.Notes, Local = e.Location, Comeca = e.StartsAt, Acaba = e.EndsAt,
                Dia = e.StartDate, UltimoDia = e.EndDate, Repeticao = e.Recurrence, CriadoPorMim = e.CreatedByUserId == userId,
                Participo = e.ParticipantUserIds.Contains(userId), Levo = e.DropOffUserId == userId, VouBuscar = e.PickUpUserId == userId,
                CriadoEm = e.CreatedAt, QuemVe = e.Visibility.ToString(),
            }),
            PedidosDeRecompensa = (await db.RewardRedemptions.AsNoTracking()
                .Where(r => r.UserId == userId)
                .Select(r => new { r.HouseholdId, r.RewardTitle, r.Points, r.Status, r.RequestedAt, r.DecidedAt })
                .ToListAsync(ct))
                .Select(r => new { Casa = Casa(r.HouseholdId), Recompensa = r.RewardTitle, Pontos = r.Points, Estado = r.Status.ToString(), PedidoEm = r.RequestedAt, DecididoEm = r.DecidedAt }),
            Ausencias = (await db.MemberAbsences.AsNoTracking().Where(a => a.UserId == userId).ToListAsync(ct))
                .Select(a => new { Casa = Casa(a.HouseholdId), De = a.StartDate, Ate = a.EndDate, Motivo = a.Reason }),
            Mesadas = (await db.Allowances.AsNoTracking().Where(a => a.UserId == userId).ToListAsync(ct))
                .Select(a => new { Casa = Casa(a.HouseholdId), Cents = a.AmountCents, ExtraPorTarefaCents = a.BonusPerChoreCents, Periodo = a.Period.ToString() }),
            MesadasRecebidas = (await db.AllowancePayments.AsNoTracking().Where(p => p.UserId == userId).ToListAsync(ct))
                .Select(p => new { Casa = Casa(p.HouseholdId), De = p.PeriodStart, Ate = p.PeriodEnd, Cents = p.AmountCents, PagaEm = p.PaidAt }),
            SugestoesEnviadas = await db.Feedback.AsNoTracking()
                .Where(f => f.UserId == userId)
                .Select(f => new { Tipo = f.Kind.ToString(), Mensagem = f.Message, EnviadaEm = f.CreatedAt })
                .ToListAsync(ct),
            CalendariosLigados = (await db.CalendarConnections.AsNoTracking().Where(c => c.UserId == userId).ToListAsync(ct))
                .Select(c => new { Casa = Casa(c.HouseholdId), Servico = c.Provider.ToString(), Conta = c.AccountEmail, LigadoEm = c.CreatedAt }),
            Historico = (await db.ActivityEntries.AsNoTracking()
                .Where(a => a.UserId == userId && (!a.IsOwnerOnly || a.PrivateToUserId == userId))
                .Select(a => new { a.HouseholdId, a.Summary, a.CreatedAt, a.UndoneAt })
                .ToListAsync(ct))
                .Select(a => new { Casa = Casa(a.HouseholdId), OQueFez = a.Summary, Quando = a.CreatedAt, DesfeitoEm = a.UndoneAt }),
            FotosDeProva = await db.ChorePhotos.AsNoTracking()
                .Where(p => p.UploadedByUserId == userId)
                .Select(p => new { p.Id, EnviadaEm = p.CreatedAt, Tipo = p.ContentType })
                .ToListAsync(ct),
        };

        var bytes = Encoding.UTF8.GetBytes(JsonSerializer.Serialize(export, ExportJson));
        var day = clock.GetUtcNow().ToString("yyyy-MM-dd", System.Globalization.CultureInfo.InvariantCulture);
        return Results.File(bytes, "application/json", $"kubico-dados-{day}.json");
    }

    /// <summary>Até aqui os ficheiros do cofre vão dentro da exportação; acima disto, só o nome e o tamanho.</summary>
    public const long MaxExportedFileBytes = 50 * 1024 * 1024;

    private sealed record ExportedFile(string Nome, string Tipo, long Bytes, string? Base64, string? Nota);

    /// <summary>
    /// As digitalizações dos documentos da pessoa, em base64. Leem-se uma a uma e só até <see cref="MaxExportedFileBytes"/>
    /// no total, para uma exportação não esgotar a memória do servidor.
    /// </summary>
    private static async Task<ILookup<Guid, ExportedFile>> DocumentFilesAsync(
        KubicoDbContext db, List<Guid> documentIds, CancellationToken ct)
    {
        var listed = await db.HomeFiles.AsNoTracking()
            .Where(f => documentIds.Contains(f.OwnerId))
            .OrderBy(f => f.CreatedAt)
            .Select(f => new { f.Id, f.OwnerId, f.FileName, f.ContentType, Size = f.Content.Length })
            .ToListAsync(ct);
        var left = MaxExportedFileBytes;
        var result = new List<(Guid Document, ExportedFile File)>();
        foreach (var f in listed)
        {
            string? content = null;
            if (f.Size <= left)
            {
                left -= f.Size;
                content = Convert.ToBase64String(await db.HomeFiles.Where(x => x.Id == f.Id).Select(x => x.Content).SingleAsync(ct));
            }

            result.Add((f.OwnerId, new ExportedFile(f.FileName, f.ContentType, f.Size, content,
                content is null ? "Demasiado grande para a exportação: descarrega-o na Casa." : null)));
        }

        return result.ToLookup(r => r.Document, r => r.File);
    }

    /// <summary>
    /// Muda o nome (o de um perfil de criança muda-o um adulto, em /children). As casas onde a pessoa está ficam a saber
    /// logo (MemberUpserted).
    /// </summary>
    private static async Task<IResult> ChangeName(
        ChangeNameRequest request,
        ClaimsPrincipal principal,
        KubicoDbContext db,
        HouseholdNotifier notifier,
        CancellationToken ct)
    {
        var name = request.DisplayName.Trim();
        if (name.Length == 0)
        {
            return Results.ValidationProblem(new Dictionary<string, string[]>
            {
                ["DisplayName"] = ["Escreve um nome."],
            });
        }

        var userId = principal.GetUserId();
        var user = await db.Users.SingleOrDefaultAsync(u => u.Id == userId, ct);
        if (user is null)
        {
            return Results.Unauthorized();
        }

        if (user.IsChildProfile)
        {
            return Results.Problem(
                title: "O nome de um perfil de criança muda-o um adulto da casa.", statusCode: StatusCodes.Status403Forbidden);
        }

        user.DisplayName = name;
        await db.SaveChangesAsync(ct);
        foreach (var membership in await db.Memberships.Include(m => m.User).Where(m => m.UserId == userId).ToListAsync(ct))
        {
            await notifier.MemberUpserted(membership.HouseholdId, MemberEndpoints.ToDto(membership), ct);
        }

        return Results.Ok(user.ToDto());
    }

    /// <summary>
    /// O avatar com um emoji (F4-03). As crianças também o escolhem (é delas e não diz nada de pessoal). Só um emoji:
    /// um carácter visível, sem letras nem algarismos.
    /// </summary>
    private static async Task<IResult> SetAvatar(
        AvatarRequest request, ClaimsPrincipal principal, KubicoDbContext db, HouseholdNotifier notifier, CancellationToken ct)
    {
        var emoji = string.IsNullOrWhiteSpace(request.Emoji) ? null : request.Emoji.Trim();
        if (emoji is not null && !IsSingleEmoji(emoji))
        {
            return Results.ValidationProblem(new Dictionary<string, string[]> { ["Emoji"] = ["Escolhe um só emoji."] });
        }

        var userId = principal.GetUserId();
        var user = await db.Users.SingleOrDefaultAsync(u => u.Id == userId, ct);
        if (user is null)
        {
            return Results.Unauthorized();
        }

        user.AvatarEmoji = emoji;
        await db.SaveChangesAsync(ct);
        foreach (var membership in await db.Memberships.Include(m => m.User).Where(m => m.UserId == userId).ToListAsync(ct))
        {
            await notifier.MemberUpserted(membership.HouseholdId, MemberEndpoints.ToDto(membership), ct);
        }

        return Results.NoContent();
    }

    /// <summary>Um só "carácter" visível (um emoji pode ter vários códigos: 👩‍👧), sem letras, algarismos nem espaços.</summary>
    public static bool IsSingleEmoji(string text) =>
        new System.Globalization.StringInfo(text).LengthInTextElements == 1
        && !text.Any(c => char.IsLetterOrDigit(c) || char.IsWhiteSpace(c) || char.IsControl(c))
        && text.Any(c => char.IsSurrogate(c) || c > '\u2000');

    /// <summary>A língua da app: os avisos (na app e no telemóvel) passam a chegar nela.</summary>
    private static async Task<IResult> SetLanguage(
        LanguageRequest request, ClaimsPrincipal principal, KubicoDbContext db, CancellationToken ct)
    {
        if (!Texts.Languages.Contains(request.Language))
        {
            return Results.ValidationProblem(new Dictionary<string, string[]>
            {
                ["language"] = ["Escolhe português (pt) ou inglês (en)."],
            });
        }

        var userId = principal.GetUserId();
        var user = await db.Users.SingleOrDefaultAsync(u => u.Id == userId, ct);
        if (user is null)
        {
            return Results.Unauthorized();
        }

        user.Language = request.Language;
        await db.SaveChangesAsync(ct);
        return Results.Ok(user.ToDto());
    }

    private static async Task<IResult> GetTwoFactor(ClaimsPrincipal principal, KubicoDbContext db, CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var user = await db.Users.AsNoTracking().SingleOrDefaultAsync(u => u.Id == userId, ct);
        return user is null
            ? Results.Unauthorized()
            : Results.Ok(new TwoFactorStatusDto(user.TwoFactorEnabled, user.RecoveryCodeHashes.Count));
    }

    /// <summary>
    /// Começa a ligar a verificação em dois passos: um segredo novo para a app de autenticação. Pede a palavra-passe
    /// (com o limite de tentativas da entrada).
    /// </summary>
    /// <summary>
    /// Muda a palavra-passe (pede a atual, com o mesmo limite de tentativas da entrada). As outras sessões terminam e
    /// os endereços de calendário subscritos deixam de servir: quem soubesse a antiga deixa de entrar.
    /// </summary>
    private static async Task<IResult> ChangePassword(
        ChangePasswordRequest request,
        ClaimsPrincipal principal,
        KubicoDbContext db,
        IPasswordHasher<User> hasher,
        LoginThrottle throttle,
        SessionService sessions,
        HttpContext http,
        CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var user = await db.Users.SingleOrDefaultAsync(u => u.Id == userId, ct);
        if (user is null)
        {
            return Results.Unauthorized();
        }

        if (user.IsChildProfile)
        {
            return Results.Problem(
                title: "Os perfis de criança entram com o PIN: pede a um adulto para o mudar.",
                statusCode: StatusCodes.Status403Forbidden);
        }

        if (AuthEndpoints.CheckPassword(throttle, hasher, http, user, request.CurrentPassword) is { } wrong)
        {
            return wrong;
        }

        if (PasswordRules.Check(request.NewPassword, user.Email, user.DisplayName, nameof(request.NewPassword)) is { } easy)
        {
            return easy;
        }

        user.PasswordHash = hasher.HashPassword(user, request.NewPassword);
        await db.SaveChangesAsync(ct);
        await sessions.SignOutEverywhereAsync(userId, ct, keep: HouseholdHub.SessionOf(principal));
        return Results.NoContent();
    }

    private static async Task<IResult> SetUpTwoFactor(
        TwoFactorSetupRequest request,
        ClaimsPrincipal principal,
        KubicoDbContext db,
        TwoFactorService twoFactor,
        IPasswordHasher<User> hasher,
        LoginThrottle throttle,
        HttpContext http,
        CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var user = await db.Users.SingleOrDefaultAsync(u => u.Id == userId, ct);
        if (user is null)
        {
            return Results.Unauthorized();
        }

        if (user.IsChildProfile)
        {
            return Results.Problem(
                title: "Os perfis de criança entram com o PIN e não têm verificação em dois passos.",
                statusCode: StatusCodes.Status403Forbidden);
        }

        if (user.TwoFactorEnabled)
        {
            return Results.Problem(
                title: "A verificação em dois passos já está ligada.", statusCode: StatusCodes.Status409Conflict);
        }

        if (AuthEndpoints.CheckPassword(throttle, hasher, http, user, request.Password) is { } wrong)
        {
            return wrong;
        }

        var secret = twoFactor.BeginSetup(user);
        await db.SaveChangesAsync(ct);
        return Results.Ok(new TwoFactorSetupDto(secret, Totp.SetupUri(secret, user.Email!)));
    }

    /// <summary>
    /// Confirma com um código da app: fica ligada e recebe os códigos de recuperação. As outras sessões terminam (só
    /// fica esta).
    /// </summary>
    private static async Task<IResult> EnableTwoFactor(
        TwoFactorCodeRequest request,
        ClaimsPrincipal principal,
        KubicoDbContext db,
        TwoFactorService twoFactor,
        SessionService sessions,
        TimeProvider clock,
        CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var user = await db.Users.SingleOrDefaultAsync(u => u.Id == userId, ct);
        if (user is null)
        {
            return Results.Unauthorized();
        }

        if (twoFactor.Enable(user, request.Code, clock.GetUtcNow()) is not { } codes)
        {
            return Results.Problem(
                title: "O código não está certo. Confirma que o telemóvel está com a hora certa e tenta outra vez.",
                statusCode: StatusCodes.Status400BadRequest);
        }

        await db.SaveChangesAsync(ct);
        await sessions.SignOutEverywhereAsync(userId, ct, keep: HouseholdHub.SessionOf(principal));
        return Results.Ok(new TwoFactorEnabledDto(codes));
    }

    /// <summary>
    /// Desliga (pede a palavra-passe e um código da app ou de recuperação, com os mesmos limites de tentativas da
    /// entrada). As outras sessões terminam.
    /// </summary>
    private static async Task<IResult> DisableTwoFactor(
        DisableTwoFactorRequest request,
        ClaimsPrincipal principal,
        KubicoDbContext db,
        IPasswordHasher<User> hasher,
        TwoFactorService twoFactor,
        LoginThrottle throttle,
        SessionService sessions,
        HttpContext http,
        TimeProvider clock,
        CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var user = await db.Users.SingleOrDefaultAsync(u => u.Id == userId, ct);
        if (user is null)
        {
            return Results.Unauthorized();
        }

        if (AuthEndpoints.CheckPassword(throttle, hasher, http, user, request.Password) is { } wrong)
        {
            return wrong;
        }

        if (!user.TwoFactorEnabled)
        {
            return Results.NoContent();
        }

        if (await AuthEndpoints.CheckTwoFactorAsync(
            db, twoFactor, user, request.Code, clock.GetUtcNow(), ct, StatusCodes.Status400BadRequest) is { } refused)
        {
            return refused;
        }

        TwoFactorService.Disable(user);
        await db.SaveChangesAsync(ct);
        await sessions.SignOutEverywhereAsync(userId, ct, keep: HouseholdHub.SessionOf(principal));
        return Results.NoContent();
    }

    /// <summary>
    /// Antes de apagar a conta: o que acontece a cada casa (para a app dizer quem fica a administrar, ou que é preciso
    /// passar a administração primeiro).
    /// </summary>
    private static async Task<IResult> DeletionPreview(ClaimsPrincipal principal, KubicoDbContext db, CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var result = new List<AccountDeletionHouseholdDto>();
        foreach (var (membership, outcome, successor) in await PlanDeletionAsync(db, userId, ct))
        {
            var balances = await Expenses.ExpenseEndpoints.BalancesAsync(db, membership.HouseholdId, ct);
            result.Add(new AccountDeletionHouseholdDto(
                membership.HouseholdId, membership.Household.Name, outcome, successor?.User.DisplayName, balances.GetValueOrDefault(userId)));
        }

        return Results.Ok(result);
    }

    /// <summary>
    /// Para cada casa: apagá-la (mais ninguém tem conta), passar a administração ao adulto que está lá há mais tempo,
    /// ou recusar (é o único administrador e não há adultos: a administração nunca passa para um convidado ou uma
    /// criança).
    /// </summary>
    private static async Task<List<(Membership Membership, string Outcome, Membership? Successor)>> PlanDeletionAsync(
        KubicoDbContext db, Guid userId, CancellationToken ct)
    {
        var plan = new List<(Membership, string, Membership?)>();
        var mine = await db.Memberships.Include(m => m.User).Include(m => m.Household)
            .Where(m => m.UserId == userId).OrderBy(m => m.Household.Name).ToListAsync(ct);
        foreach (var membership in mine)
        {
            var others = await db.Memberships
                .Include(m => m.User)
                .Where(m => m.HouseholdId == membership.HouseholdId && m.UserId != userId && m.User.ManagedByHouseholdId == null)
                .OrderBy(m => m.JoinedAt)
                .ToListAsync(ct);
            if (others.Count == 0)
            {
                plan.Add((membership, "Deleted", null));
            }
            else if (membership.Role != HouseholdRole.Admin || others.Any(m => m.Role == HouseholdRole.Admin))
            {
                plan.Add((membership, "Leaves", null));
            }
            else if (others.FirstOrDefault(m => m.Role == HouseholdRole.Adult) is { } adult)
            {
                plan.Add((membership, "AdminPassesTo", adult));
            }
            else
            {
                plan.Add((membership, "Blocked", null));
            }
        }

        return plan;
    }

    /// <summary>Apaga a conta (pede a palavra-passe outra vez). Um perfil de criança é apagado por um adulto da casa.</summary>
    private static async Task<IResult> DeleteAccount(
        [FromBody] DeleteAccountRequest request,
        ClaimsPrincipal principal,
        KubicoDbContext db,
        IPasswordHasher<User> hasher,
        LoginThrottle throttle,
        MembershipService memberships,
        SessionService sessions,
        HouseholdNotifier notifier,
        HttpContext http,
        CancellationToken ct)
    {
        var userId = principal.GetUserId();
        var user = await db.Users.SingleOrDefaultAsync(u => u.Id == userId, ct);
        if (user is null)
        {
            return Results.Unauthorized();
        }

        if (user.IsChildProfile)
        {
            return Results.Problem(
                title: "Um perfil de criança é apagado por um adulto da casa.", statusCode: StatusCodes.Status403Forbidden);
        }

        if (AuthEndpoints.CheckPassword(throttle, hasher, http, user, request.Password) is { } wrong)
        {
            return wrong;
        }

        // Primeiro confirma-se tudo (nada muda se alguma casa ficasse sem administrador adulto).
        // Tudo numa transação: se uma das casas falhar a meio (409, tempo esgotado), a pessoa não fica fora de umas e
        // dentro de outras com a conta ainda a existir. As ligações a calendários externos apagam-se lá fora antes
        // (melhor esforço) e os avisos de tempo real podem já ter saído.
        await using var transaction = await db.Database.BeginTransactionAsync(ct);

        // Tranca as casas antes de as ler: quem sair ou mudar de papel ao mesmo tempo não deixa uma casa sem
        // administrador (um dos pedidos recebe 409).
        foreach (var householdId in await db.Memberships.Where(m => m.UserId == userId).Select(m => m.HouseholdId).ToListAsync(ct))
        {
            await MemberEndpoints.LockHouseholdAsync(db, householdId, ct);
        }

        var plan = await PlanDeletionAsync(db, userId, ct);
        if (plan.FirstOrDefault(p => p.Outcome == "Blocked") is { Membership: { } blocked })
        {
            return Results.Problem(
                title: $"Antes de apagares a conta, passa a administração de «{blocked.Household.Name}» a um adulto.",
                statusCode: StatusCodes.Status409Conflict);
        }

        foreach (var (membership, outcome, successor) in plan)
        {
            if (outcome == "Deleted")
            {
                // Mais ninguém com conta: a casa (e os perfis de criança) vão com ela.
                await memberships.DeleteHouseholdAsync(membership.HouseholdId, ct);
                continue;
            }

            if (successor is not null)
            {
                // A casa fica sempre com um administrador: o adulto que está lá há mais tempo.
                successor.Role = HouseholdRole.Admin;
                await db.SaveChangesAsync(ct);
                await notifier.MemberUpserted(membership.HouseholdId, MemberEndpoints.ToDto(successor), ct);
            }

            await memberships.RemoveAsync(membership, ct, deletingAccount: true);
        }

        // As ligações de tempo real e os telemóveis desta conta deixam de receber já.
        await sessions.SignOutEverywhereAsync(userId, ct);

        // As fotos que enviou saem do histórico; o resto (sessões, avisos, telemóveis, sugestões) vai com a conta.
        var photos = await db.ChorePhotos.Where(p => p.UploadedByUserId == userId).Select(p => p.Id).ToListAsync(ct);
        if (photos.Count > 0)
        {
            await db.ChoreCompletions.Where(c => c.PhotoId != null && photos.Contains(c.PhotoId.Value))
                .ExecuteUpdateAsync(s => s.SetProperty(c => c.PhotoId, (Guid?)null), ct);
            await db.ChorePhotos.Where(p => photos.Contains(p.Id)).ExecuteDeleteAsync(ct);
        }

        db.ChangeTracker.Clear();
        await db.Users.Where(u => u.Id == userId).ExecuteDeleteAsync(ct);
        await transaction.CommitAsync(ct);
        return Results.NoContent();
    }
}
