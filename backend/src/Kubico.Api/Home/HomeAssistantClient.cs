using System.Net;
using System.Net.Http.Headers;
using System.Net.Sockets;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Kubico.Api.Home;

/// <summary>Uma entidade do Home Assistant: o id ("sensor.maquina_de_lavar"), o estado atual e o nome que lá tem.</summary>
public record HomeAssistantEntity(string EntityId, string State, string? Name);

/// <summary>
/// Um problema ao falar com o Home Assistant, com a mensagem pronta a mostrar. É sempre a mesma (<see cref="Message"/>
/// por omissão), seja o endereço, a porta, o token ou a resposta: mensagens diferentes deixavam ver o que há na rede.
/// </summary>
public class HomeAssistantException(string message = HomeAssistantException.Unreachable) : Exception(message)
{
    public const string Unreachable = "Não foi possível ligar ao Home Assistant. Confirma o endereço e o token.";
}

/// <summary>A API REST do Home Assistant (<c>/api/</c> e <c>/api/states</c>, com o token de longa duração).</summary>
public interface IHomeAssistantClient
{
    /// <summary>Confirma que o endereço é um Home Assistant e que o token serve.</summary>
    Task CheckAsync(Uri baseUrl, string token, CancellationToken ct);

    Task<IReadOnlyList<HomeAssistantEntity>> StatesAsync(Uri baseUrl, string token, CancellationToken ct);
}

public sealed class HomeAssistantClient(HttpClient http) : IHomeAssistantClient
{
    public async Task CheckAsync(Uri baseUrl, string token, CancellationToken ct)
    {
        using var response = await SendAsync(baseUrl, "api/", token, ct);
        var body = await response.Content.ReadAsStringAsync(ct);
        if (!body.Contains("API running", StringComparison.OrdinalIgnoreCase))
        {
            throw new HomeAssistantException();
        }
    }

    public async Task<IReadOnlyList<HomeAssistantEntity>> StatesAsync(Uri baseUrl, string token, CancellationToken ct)
    {
        using var response = await SendAsync(baseUrl, "api/states", token, ct);
        try
        {
            var states = await response.Content.ReadFromJsonAsync<List<State>>(ct) ?? [];
            return [.. states.Where(s => s.EntityId is not null)
                .Select(s => new HomeAssistantEntity(s.EntityId!, s.Value ?? "", s.Attributes?.FriendlyName))];
        }
        catch (JsonException)
        {
            throw new HomeAssistantException();
        }
    }

    private async Task<HttpResponseMessage> SendAsync(Uri baseUrl, string path, string token, CancellationToken ct)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, new Uri(baseUrl, path));
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
        HttpResponseMessage response;
        try
        {
            // Com o corpo: o tempo e o tamanho máximos do HttpClient valem para a resposta inteira.
            response = await http.SendAsync(request, HttpCompletionOption.ResponseContentRead, ct);
        }
        catch (Exception e) when (e is HttpRequestException or TaskCanceledException && !ct.IsCancellationRequested)
        {
            throw new HomeAssistantException();
        }

        if (!response.IsSuccessStatusCode)
        {
            response.Dispose();
            throw new HomeAssistantException();
        }

        return response;
    }

    private sealed record State(
        [property: JsonPropertyName("entity_id")] string? EntityId,
        [property: JsonPropertyName("state")] string? Value,
        [property: JsonPropertyName("attributes")] Attributes? Attributes);

    private sealed record Attributes([property: JsonPropertyName("friendly_name")] string? FriendlyName);
}

/// <summary>
/// Se a rede privada (192.168.x.x, 10.x.x.x…) se pode usar: num servidor em casa é lá que o Home Assistant está, mas
/// num servidor alojado é a rede do próprio alojamento. Por omissão só em desenvolvimento e nos testes
/// (<c>SmartHome:AllowPrivateNetworks</c>).
/// </summary>
public sealed record HomeAssistantNetwork(bool AllowPrivateNetworks)
{
    /// <summary>
    /// O handler do <see cref="HttpClient"/> do Home Assistant. O endereço volta a verificar-se em cada ligação, e a
    /// ligação faz-se ao IP verificado: um nome que passasse a apontar para o próprio servidor (ou para os metadados da
    /// cloud) depois de a casa o ligar já não chega lá. Sem proxy nem redirecionamentos.
    /// </summary>
    public SocketsHttpHandler Handler() => new()
    {
        AllowAutoRedirect = false,
        UseProxy = false,
        PooledConnectionLifetime = TimeSpan.FromMinutes(5),
        ConnectCallback = async (context, ct) =>
        {
            var addresses = await HomeAssistantUrls.ResolveAsync(context.DnsEndPoint.Host, ct);
            if (addresses.Length == 0 || addresses.Any(a => HomeAssistantUrls.IsForbidden(a, AllowPrivateNetworks)))
            {
                throw new HttpRequestException(HomeAssistantException.Unreachable);
            }

            var socket = new Socket(SocketType.Stream, ProtocolType.Tcp) { NoDelay = true };
            try
            {
                await socket.ConnectAsync(addresses, context.DnsEndPoint.Port, ct);
                return new NetworkStream(socket, ownsSocket: true);
            }
            catch
            {
                socket.Dispose();
                throw;
            }
        },
    };
}

/// <summary>
/// O endereço do Home Assistant vem de quem gere a casa e é o servidor que lhe faz pedidos: só http(s), sem utilizador
/// no endereço, e nunca o próprio servidor, os endereços de ligação local nem os dos metadados das clouds. A rede
/// privada só com <see cref="HomeAssistantNetwork.AllowPrivateNetworks"/>.
/// </summary>
public static class HomeAssistantUrls
{
    public static async Task<(Uri? Url, string? Error)> ValidateAsync(string? text, bool allowPrivateNetworks, CancellationToken ct)
    {
        if (!Uri.TryCreate(text?.Trim(), UriKind.Absolute, out var url)
            || url.Scheme is not ("http" or "https")
            || !string.IsNullOrEmpty(url.UserInfo)
            || !string.IsNullOrEmpty(url.Query)
            || !string.IsNullOrEmpty(url.Fragment))
        {
            return (null, "Escreve o endereço completo do Home Assistant (por exemplo http://192.168.1.50:8123).");
        }

        IPAddress[] addresses;
        try
        {
            addresses = await ResolveAsync(url.Host, ct);
        }
        catch (SocketException)
        {
            return (null, "Não encontrei esse endereço.");
        }

        if (addresses.Length == 0 || addresses.Any(a => IsForbidden(a, allowPrivateNetworks)))
        {
            return (null, allowPrivateNetworks || addresses.Any(a => IsForbidden(a, true))
                ? "Esse endereço não pode ser usado."
                : "Este servidor não liga a endereços da rede local. Usa o endereço público do Home Assistant (por exemplo o do Nabu Casa).");
        }

        // Sempre com a barra no fim, para os caminhos da API se juntarem bem.
        var normalized = new UriBuilder(url) { Path = url.AbsolutePath.TrimEnd('/') + "/" }.Uri;
        return (normalized, null);
    }

    internal static async Task<IPAddress[]> ResolveAsync(string host, CancellationToken ct) =>
        IPAddress.TryParse(host.Trim('[', ']'), out var literal) ? [literal] : await Dns.GetHostAddressesAsync(host, ct);

    /// <summary>
    /// Nunca: o próprio servidor, "qualquer endereço", ligação local, multicast e os metadados das clouds (AWS, Azure,
    /// Alibaba, Oracle), também quando vêm dentro de um endereço IPv6 (mapeado, NAT64 ou 6to4). A rede privada
    /// (10/8, 172.16/12, 192.168/16, 100.64/10, fc00::/7) só com <paramref name="allowPrivateNetworks"/>.
    /// </summary>
    public static bool IsForbidden(IPAddress address, bool allowPrivateNetworks)
    {
        if (address.Equals(AwsMetadataV6))
        {
            return true;
        }

        address = Embedded(address);
        if (IPAddress.IsLoopback(address) || address.Equals(IPAddress.Any) || address.Equals(IPAddress.IPv6Any)
            || address.IsIPv6LinkLocal || address.IsIPv6Multicast)
        {
            return true;
        }

        var b = address.GetAddressBytes();
        if (address.AddressFamily == AddressFamily.InterNetwork)
        {
            if (b[0] == 0 || b[0] == 127 || (b[0] == 169 && b[1] == 254) || b[0] >= 224
                || (b[0] == 192 && b[1] == 0 && b[2] == 0)
                || address.Equals(AzureWireServer) || address.Equals(AlibabaMetadata))
            {
                return true;
            }

            var isPrivate = b[0] == 10 || (b[0] == 172 && b[1] is >= 16 and <= 31) || (b[0] == 192 && b[1] == 168)
                || (b[0] == 100 && b[1] is >= 64 and <= 127);
            return isPrivate && !allowPrivateNetworks;
        }

        // IPv6: privada (fc00::/7) e a antiga "site-local" (fec0::/10).
        var isPrivateV6 = (b[0] & 0xFE) == 0xFC || address.IsIPv6SiteLocal;
        return isPrivateV6 && !allowPrivateNetworks;
    }

    private static readonly IPAddress AwsMetadataV6 = IPAddress.Parse("fd00:ec2::254");
    private static readonly IPAddress AzureWireServer = IPAddress.Parse("168.63.129.16");
    private static readonly IPAddress AlibabaMetadata = IPAddress.Parse("100.100.100.200");

    /// <summary>O endereço IPv4 que vai dentro de um IPv6 (mapeado, NAT64 64:ff9b::/96 ou 6to4 2002::/16), se houver.</summary>
    private static IPAddress Embedded(IPAddress address)
    {
        if (address.AddressFamily != AddressFamily.InterNetworkV6)
        {
            return address;
        }

        if (address.IsIPv4MappedToIPv6)
        {
            return address.MapToIPv4();
        }

        var b = address.GetAddressBytes();
        if (b[0] == 0x00 && b[1] == 0x64 && b[2] == 0xFF && b[3] == 0x9B && b.Skip(4).Take(8).All(x => x == 0))
        {
            return new IPAddress(b[12..16]);
        }

        return b[0] == 0x20 && b[1] == 0x02 ? new IPAddress(b[2..6]) : address;
    }
}
