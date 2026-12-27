using System.Collections.Concurrent;
using System.Net.WebSockets;
using System.Text;
using System.Text.Json;

namespace Baozaifan.Server;

/// <summary>一条在线 WebSocket 连接。同一连接上的多次发送要串行化。</summary>
public sealed class WsClient
{
    public required WebSocket Socket { get; init; }
    public required long UserId { get; init; }
    public SemaphoreSlim SendLock { get; } = new(1, 1);

    public async Task SendTextAsync(string json)
    {
        if (Socket.State != WebSocketState.Open)
            return;
        byte[] bytes = Encoding.UTF8.GetBytes(json);
        await SendLock.WaitAsync();
        try
        {
            if (Socket.State == WebSocketState.Open)
                await Socket.SendAsync(bytes, WebSocketMessageType.Text, true, CancellationToken.None);
        }
        catch
        {
            // 发送失败交给接收循环清理连接
        }
        finally
        {
            SendLock.Release();
        }
    }
}

/// <summary>在线连接表：userId -> 该用户所有设备的连接。</summary>
public sealed class WsHub
{
    private static readonly JsonSerializerOptions JsonOpts = new(JsonSerializerDefaults.Web);
    private readonly ConcurrentDictionary<long, ConcurrentDictionary<WsClient, byte>> _clients = new();

    public event Action<long>? UserOnlineChanged;

    public void Add(WsClient c)
    {
        var set = _clients.GetOrAdd(c.UserId, _ => new ConcurrentDictionary<WsClient, byte>());
        set[c] = 0;
        UserOnlineChanged?.Invoke(c.UserId);
    }

    public void Remove(WsClient c)
    {
        if (_clients.TryGetValue(c.UserId, out var set))
        {
            set.TryRemove(c, out _);
            if (set.IsEmpty)
                _clients.TryRemove(c.UserId, out _);
        }
        UserOnlineChanged?.Invoke(c.UserId);
    }

    public bool IsOnline(long userId) => _clients.TryGetValue(userId, out var s) && !s.IsEmpty;

    /// <summary>当前在线用户数（按用户计，不重复算多端连接）。</summary>
    public int OnlineUserCount => _clients.Count;

    public async Task BroadcastAsync(IEnumerable<long> userIds, object payload)
    {
        string json = JsonSerializer.Serialize(payload, JsonOpts);
        foreach (long uid in userIds.Distinct())
        {
            if (!_clients.TryGetValue(uid, out var set))
                continue;
            foreach (var client in set.Keys)
                await client.SendTextAsync(json);
        }
    }

    public async Task SendToUserAsync(long userId, object payload)
    {
        if (!_clients.TryGetValue(userId, out var set))
            return;
        string json = JsonSerializer.Serialize(payload, JsonOpts);
        foreach (var client in set.Keys)
            await client.SendTextAsync(json);
    }

    /// <summary>把一段现成的 JSON 文本原样发给该用户的所有在线连接（通话信令 / 媒体帧中继）。</summary>
    public async Task SendRawToUserAsync(long userId, string json)
    {
        if (!_clients.TryGetValue(userId, out var set))
            return;
        foreach (var client in set.Keys)
            await client.SendTextAsync(json);
    }
}
