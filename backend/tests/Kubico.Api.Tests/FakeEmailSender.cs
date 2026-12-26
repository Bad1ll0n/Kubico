using System.Collections.Concurrent;
using Kubico.Api.Common;

namespace Kubico.Api.Tests;

/// <summary>Os emails dos testes: ficam aqui em vez de sair (o <c>EmailWorker</c> corre como em produção).</summary>
public sealed class FakeEmailSender : IEmailSender
{
    private readonly ConcurrentQueue<EmailMessage> _sent = new();

    public IReadOnlyList<EmailMessage> Sent => [.. _sent];

    public Task SendAsync(EmailMessage message, CancellationToken ct)
    {
        _sent.Enqueue(message);
        return Task.CompletedTask;
    }

    /// <summary>Espera (até 5 s) que chegue o <paramref name="count"/>.º email para <paramref name="to"/>.</summary>
    public async Task<EmailMessage> WaitForAsync(string to, int count = 1)
    {
        for (var i = 0; i < 100; i++)
        {
            var mine = Sent.Where(m => m.To == to).ToList();
            if (mine.Count >= count)
            {
                return mine[count - 1];
            }

            await Task.Delay(50);
        }

        throw new TimeoutException($"Não chegou o email {count} para {to}.");
    }
}
