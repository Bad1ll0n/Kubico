using System.Net;
using System.Net.Sockets;

namespace Kubico.Api.Common;

/// <summary>
/// De onde vem um pedido, para os limites. Em IPv6, uma ligação de casa (ou um servidor alugado) recebe uma rede /64
/// inteira: a contar por endereço, bastava trocar de endereço a cada tentativa. Conta-se a rede.
/// </summary>
public static class ClientAddress
{
    public static string Of(HttpContext http) => Of(http.Connection.RemoteIpAddress);

    public static string Of(IPAddress? address)
    {
        if (address is null)
        {
            return "?";
        }

        if (address.IsIPv4MappedToIPv6)
        {
            address = address.MapToIPv4();
        }

        if (address.AddressFamily != AddressFamily.InterNetworkV6)
        {
            return address.ToString();
        }

        var bytes = address.GetAddressBytes();
        Array.Clear(bytes, 8, 8);
        return $"{new IPAddress(bytes)}/64";
    }
}
