using System.Collections.Concurrent;

namespace Baozaifan.Server;

/// <summary>
/// 业务层限流（进程内内存实现，单实例部署够用）：
/// 1) 登录失败锁定：同一 IP + 用户名连续失败 5 次锁定 10 分钟，防口令爆破；
/// 2) 发消息限速：每个用户 60 秒内最多发 60 条，防刷屏。
/// HTTP 层的 IP 限流由 Program.cs 里的 ASP.NET Core RateLimiter 中间件负责。
/// </summary>
public static class RateLimits
{
    private const int MaxLoginFailures = 5;
    private static readonly TimeSpan LoginLockDuration = TimeSpan.FromMinutes(10);

    private sealed class LoginState
    {
        public int Failures;
        public long LockedUntil;
    }

    private static readonly ConcurrentDictionary<string, LoginState> _login = new();

    public static bool IsLoginLocked(string key, out int retryAfterSeconds)
    {
        retryAfterSeconds = 0;
        if (!_login.TryGetValue(key, out var s))
            return false;
        long now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        lock (s)
        {
            if (s.LockedUntil > now)
            {
                retryAfterSeconds = (int)Math.Ceiling((s.LockedUntil - now) / 1000.0);
                return true;
            }
            if (s.LockedUntil != 0)
            {
                s.LockedUntil = 0;
                s.Failures = 0;
            }
        }
        return false;
    }

    public static void RecordLoginFailure(string key)
    {
        var s = _login.GetOrAdd(key, _ => new LoginState());
        lock (s)
        {
            s.Failures++;
            if (s.Failures >= MaxLoginFailures)
            {
                s.LockedUntil = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds()
                    + (long)LoginLockDuration.TotalMilliseconds;
                s.Failures = 0;
            }
        }
    }

    public static void ClearLoginFailures(string key) => _login.TryRemove(key, out _);

    private const int MaxMessagesPerMinute = 60;

    private sealed class SendState
    {
        public long WindowStart;
        public int Count;
    }

    private static readonly ConcurrentDictionary<long, SendState> _send = new();

    public static bool TryAcquireSend(long userId)
    {
        long now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        var s = _send.GetOrAdd(userId, _ => new SendState { WindowStart = now });
        lock (s)
        {
            if (now - s.WindowStart >= 60_000)
            {
                s.WindowStart = now;
                s.Count = 0;
            }
            if (s.Count >= MaxMessagesPerMinute)
                return false;
            s.Count++;
            return true;
        }
    }
}
