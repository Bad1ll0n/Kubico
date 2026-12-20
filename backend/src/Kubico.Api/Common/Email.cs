using System.Net;
using System.Net.Mail;
using System.Threading.Channels;

namespace Kubico.Api.Common;

/// <summary>
/// O email do Kubico (por agora, só a recuperação da palavra-passe). Qualquer fornecedor com SMTP serve:
/// <c>Email:Smtp:Host</c>, <c>Port</c> (587), <c>User</c>, <c>Password</c>, <c>UseTls</c> (STARTTLS) e <c>Email:From</c>.
/// Sem <c>Email:Smtp:Host</c>, não há email e a recuperação diz que não está disponível. No <c>docker-compose</c>, o
/// Mailpit faz de caixa de correio para testar (http://localhost:8025).
/// </summary>
public sealed class EmailOptions
{
    public string From { get; set; } = "Kubico <nao-responder@kubico.local>";
    public SmtpOptions Smtp { get; set; } = new();

    public bool Enabled => !string.IsNullOrWhiteSpace(Smtp.Host);

    public sealed class SmtpOptions
    {
        public string? Host { get; set; }
        public int Port { get; set; } = 587;
        public string? User { get; set; }
        public string? Password { get; set; }
        public bool UseTls { get; set; } = true;
    }
}

public sealed record EmailMessage(string To, string Subject, string Body);

public interface IEmailSender
{
    Task SendAsync(EmailMessage message, CancellationToken ct);
}

public sealed class SmtpEmailSender(Microsoft.Extensions.Options.IOptions<EmailOptions> options) : IEmailSender
{
    public async Task SendAsync(EmailMessage message, CancellationToken ct)
    {
        var o = options.Value;
        using var client = new SmtpClient(o.Smtp.Host, o.Smtp.Port) { EnableSsl = o.Smtp.UseTls, Timeout = 30_000 };
        if (!string.IsNullOrEmpty(o.Smtp.User))
        {
            client.Credentials = new NetworkCredential(o.Smtp.User, o.Smtp.Password);
        }

        using var mail = new MailMessage { From = new MailAddress(o.From), Subject = message.Subject, Body = message.Body };
        mail.To.Add(message.To);
        await client.SendMailAsync(mail, ct);
    }
}

/// <summary>
/// Os emails saem por esta fila, enviados pelo <see cref="EmailWorker"/>: o pedido responde logo, e o tempo de resposta
/// não diz se o email tem conta no Kubico.
/// </summary>
public sealed class EmailOutbox
{
    private readonly Channel<EmailMessage> _queue = Channel.CreateBounded<EmailMessage>(
        new BoundedChannelOptions(1000) { FullMode = BoundedChannelFullMode.DropWrite });

    public void Enqueue(EmailMessage message) => _queue.Writer.TryWrite(message);

    public ChannelReader<EmailMessage> Reader => _queue.Reader;
}

public sealed class EmailWorker(EmailOutbox outbox, IEmailSender sender, ILogger<EmailWorker> logger) : BackgroundService
{
    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        await foreach (var message in outbox.Reader.ReadAllAsync(stoppingToken))
        {
            try
            {
                await sender.SendAsync(message, stoppingToken);
            }
            catch (Exception e) when (e is not OperationCanceledException)
            {
                // Nunca o endereço nem o conteúdo (leva o código).
                logger.LogError("Um email não saiu: {Error}", e.GetType().Name);
            }
        }
    }
}
