using System.Security.Cryptography;
using System.Text;
using Microsoft.Data.Sqlite;

namespace Baozaifan.Server;

/// <summary>用户表的持久化行。</summary>
public sealed class UserRow
{
    public long Id { get; set; }
    public string Username { get; set; } = "";
    public string Nickname { get; set; } = "";
    public string PasswordHash { get; set; } = "";
    public string Salt { get; set; } = "";
    /// <summary>头像更新时间（0 表示没有头像），客户端用它做头像 URL 的缓存版本号。</summary>
    public long AvatarVersion { get; set; }
    /// <summary>煲仔饭号：唯一展示 / 搜索标识，默认 baozaifan_&lt;id&gt;，用户可修改。</summary>
    public string BaozaifanId { get; set; } = "";
    public bool Banned { get; set; }
}

/// <summary>
/// SQLite 访问层。测试版每次操作新建连接（SQLite 进程内开销很小），
/// 后续要上量再换连接池或 ORM。
/// </summary>
public static class Db
{
    public static string ConnectionString { get; private set; } = "Data Source=data/chat.db";

    /// <summary>初始化数据库文件、表结构和消息加密密钥。数据文件默认放在程序目录的 data/chat.db。</summary>
    public static void Init(string? dbPath = null)
    {
        string path = dbPath
            ?? Environment.GetEnvironmentVariable("BAOZAIFAN_DB")
            ?? Path.Combine(AppContext.BaseDirectory, "data", "chat.db");
        path = Path.GetFullPath(path);
        string? dir = Path.GetDirectoryName(path);
        if (!string.IsNullOrEmpty(dir))
            Directory.CreateDirectory(dir);
        ConnectionString = $"Data Source={path}";
        MessageCipher.Init(path);

        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            CREATE TABLE IF NOT EXISTS users (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                username TEXT NOT NULL UNIQUE COLLATE NOCASE,
                nickname TEXT NOT NULL,
                baozaifan_id TEXT NOT NULL DEFAULT '',
                password_hash TEXT NOT NULL,
                salt TEXT NOT NULL,
                created_at INTEGER NOT NULL
            );
            CREATE TABLE IF NOT EXISTS sessions (
                token TEXT PRIMARY KEY,
                user_id INTEGER NOT NULL,
                created_at INTEGER NOT NULL,
                expires_at INTEGER NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_sessions_user ON sessions(user_id);
            CREATE TABLE IF NOT EXISTS messages (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                from_user_id INTEGER NOT NULL,
                to_user_id INTEGER NOT NULL,
                content TEXT NOT NULL,
                created_at INTEGER NOT NULL,
                is_read INTEGER NOT NULL DEFAULT 0
            );
            CREATE INDEX IF NOT EXISTS idx_messages_pair ON messages(from_user_id, to_user_id, id);
            CREATE INDEX IF NOT EXISTS idx_messages_inbox ON messages(to_user_id, is_read);
            CREATE TABLE IF NOT EXISTS friend_requests (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                from_user_id INTEGER NOT NULL,
                to_user_id INTEGER NOT NULL,
                message TEXT NOT NULL DEFAULT '',
                status INTEGER NOT NULL DEFAULT 0,
                created_at INTEGER NOT NULL,
                handled_at INTEGER
            );
            CREATE INDEX IF NOT EXISTS idx_friend_requests_to ON friend_requests(to_user_id, status);
            CREATE INDEX IF NOT EXISTS idx_friend_requests_from ON friend_requests(from_user_id, status);
            CREATE UNIQUE INDEX IF NOT EXISTS ux_friend_requests_pending
                ON friend_requests(from_user_id, to_user_id) WHERE status = 0;
            CREATE TABLE IF NOT EXISTS friends (
                user_id INTEGER NOT NULL,
                friend_id INTEGER NOT NULL,
                created_at INTEGER NOT NULL,
                PRIMARY KEY (user_id, friend_id)
            );
            CREATE TABLE IF NOT EXISTS conversation_clears (
                user_id INTEGER NOT NULL,
                peer_id INTEGER NOT NULL,
                cleared_before_id INTEGER NOT NULL,
                PRIMARY KEY (user_id, peer_id)
            );
            CREATE TABLE IF NOT EXISTS conversation_states (
                user_id INTEGER NOT NULL,
                peer_id INTEGER NOT NULL,
                pinned INTEGER NOT NULL DEFAULT 0,
                hidden INTEGER NOT NULL DEFAULT 0,
                muted INTEGER NOT NULL DEFAULT 0,
                marked_unread INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (user_id, peer_id)
            );
            CREATE TABLE IF NOT EXISTS avatars (
                user_id INTEGER PRIMARY KEY,
                mime TEXT NOT NULL,
                data BLOB NOT NULL,
                updated_at INTEGER NOT NULL
            );
            CREATE TABLE IF NOT EXISTS files (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                mime TEXT NOT NULL,
                size INTEGER NOT NULL,
                data BLOB NOT NULL,
                created_at INTEGER NOT NULL
            );
            CREATE TABLE IF NOT EXISTS group_avatars (
                group_id INTEGER PRIMARY KEY,
                mime TEXT NOT NULL,
                data BLOB NOT NULL,
                updated_at INTEGER NOT NULL
            );
            CREATE TABLE IF NOT EXISTS groups (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                owner_id INTEGER NOT NULL,
                notice TEXT NOT NULL DEFAULT '',
                created_at INTEGER NOT NULL
            );
            CREATE TABLE IF NOT EXISTS group_members (
                group_id INTEGER NOT NULL,
                user_id INTEGER NOT NULL,
                joined_at INTEGER NOT NULL,
                last_read_id INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (group_id, user_id)
            );
            CREATE INDEX IF NOT EXISTS idx_group_members_user ON group_members(user_id);
            CREATE TABLE IF NOT EXISTS group_messages (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                group_id INTEGER NOT NULL,
                from_user_id INTEGER NOT NULL,
                content TEXT NOT NULL,
                created_at INTEGER NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_group_messages_group ON group_messages(group_id, id);
            CREATE TABLE IF NOT EXISTS group_states (
                group_id INTEGER NOT NULL,
                user_id INTEGER NOT NULL,
                pinned INTEGER NOT NULL DEFAULT 0,
                hidden INTEGER NOT NULL DEFAULT 0,
                muted INTEGER NOT NULL DEFAULT 0,
                marked_unread INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (group_id, user_id)
            );
            CREATE TABLE IF NOT EXISTS group_clears (
                group_id INTEGER NOT NULL,
                user_id INTEGER NOT NULL,
                cleared_before_id INTEGER NOT NULL,
                PRIMARY KEY (group_id, user_id)
            );
            """;
        cmd.ExecuteNonQuery();

        // 迁移：会话状态新增免打扰字段
        if (!HasColumn(conn, "conversation_states", "muted"))
        {
            using var alterMuted = conn.CreateCommand();
            alterMuted.CommandText = "ALTER TABLE conversation_states ADD COLUMN muted INTEGER NOT NULL DEFAULT 0";
            alterMuted.ExecuteNonQuery();
        }
        // 迁移：消息表新增类型 / 文件 / 撤回 / 引用字段
        foreach (var table in new[] { "messages", "group_messages" })
        {
            EnsureColumn(conn, table, "kind", "TEXT NOT NULL DEFAULT 'text'");
            EnsureColumn(conn, table, "file_id", "INTEGER NOT NULL DEFAULT 0");
            EnsureColumn(conn, table, "file_name", "TEXT NOT NULL DEFAULT ''");
            EnsureColumn(conn, table, "file_size", "INTEGER NOT NULL DEFAULT 0");
            EnsureColumn(conn, table, "recalled", "INTEGER NOT NULL DEFAULT 0");
            EnsureColumn(conn, table, "reply_to_id", "INTEGER NOT NULL DEFAULT 0");
            EnsureColumn(conn, table, "reply_preview", "TEXT NOT NULL DEFAULT ''");
            EnsureColumn(conn, table, "duration", "INTEGER NOT NULL DEFAULT 0");
        }
        EnsureColumn(conn, "users", "banned", "INTEGER NOT NULL DEFAULT 0");

        // 迁移：新增煲仔饭号（baozaifan_id）列，老用户回填为 baozaifan_<id>，并建立不区分大小写的唯一索引
        if (!HasColumn(conn, "users", "baozaifan_id"))
        {
            using var alter = conn.CreateCommand();
            alter.CommandText = "ALTER TABLE users ADD COLUMN baozaifan_id TEXT NOT NULL DEFAULT ''";
            alter.ExecuteNonQuery();
        }
        using (var mig = conn.CreateCommand())
        {
            mig.CommandText = """
                UPDATE users SET baozaifan_id = 'baozaifan_' || id WHERE baozaifan_id = '';
                CREATE UNIQUE INDEX IF NOT EXISTS ux_users_baozaifan_id ON users(baozaifan_id COLLATE NOCASE);
                """;
            mig.ExecuteNonQuery();
        }

        // 一次性迁移（v1）：旧版本没有好友校验，历史上互相发过消息的用户自动成为好友，
        // 让旧会话可以继续聊天；用 PRAGMA user_version 记录，避免以后删除好友后重启又被加回。
        using (var verCmd = conn.CreateCommand())
        {
            verCmd.CommandText = "PRAGMA user_version";
            long version = Convert.ToInt64(verCmd.ExecuteScalar());
            if (version < 1)
            {
                using var mig = conn.CreateCommand();
                mig.CommandText = """
                    INSERT OR IGNORE INTO friends(user_id, friend_id, created_at)
                    SELECT DISTINCT m.from_user_id, m.to_user_id, @t
                    FROM messages m
                    JOIN users a ON a.id = m.from_user_id
                    JOIN users b ON b.id = m.to_user_id
                    WHERE m.from_user_id <> m.to_user_id
                    UNION
                    SELECT DISTINCT m.to_user_id, m.from_user_id, @t
                    FROM messages m
                    JOIN users a ON a.id = m.from_user_id
                    JOIN users b ON b.id = m.to_user_id
                    WHERE m.from_user_id <> m.to_user_id;
                    """;
                mig.Parameters.AddWithValue("@t", NowMs());
                int added = mig.ExecuteNonQuery();
                using var setVer = conn.CreateCommand();
                setVer.CommandText = "PRAGMA user_version = 1";
                setVer.ExecuteNonQuery();
                Console.WriteLine($"[db] migrated to v1: backfilled {added} friend relations from message history");
            }
        }
        Console.WriteLine($"[db] ready: {path}");
    }

    private static bool HasColumn(SqliteConnection conn, string table, string column)
    {
        using var cmd = conn.CreateCommand();
        cmd.CommandText = $"PRAGMA table_info({table})";
        using var r = cmd.ExecuteReader();
        while (r.Read())
        {
            if (string.Equals(r.GetString(1), column, StringComparison.OrdinalIgnoreCase))
                return true;
        }
        return false;
    }

    private static void EnsureColumn(SqliteConnection conn, string table, string column, string definition)
    {
        if (HasColumn(conn, table, column)) return;
        using var cmd = conn.CreateCommand();
        cmd.CommandText = $"ALTER TABLE {table} ADD COLUMN {column} {definition}";
        cmd.ExecuteNonQuery();
    }

    public static SqliteConnection Open()
    {
        var conn = new SqliteConnection(ConnectionString);
        conn.Open();
        using var pragma = conn.CreateCommand();
        pragma.CommandText = "PRAGMA journal_mode=WAL; PRAGMA busy_timeout=3000;";
        pragma.ExecuteNonQuery();
        return conn;
    }

    public static long NowMs() => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();

    // ---------------- 用户 ----------------

    public static UserRow? FindUserByUsername(string username)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT id, username, nickname, password_hash, salt,
                   COALESCE((SELECT updated_at FROM avatars WHERE user_id = users.id), 0),
                   baozaifan_id, banned
            FROM users WHERE username = @u COLLATE NOCASE
            """;
        cmd.Parameters.AddWithValue("@u", username);
        using var r = cmd.ExecuteReader();
        return r.Read() ? ReadUser(r) : null;
    }

    public static UserRow? FindUserById(long id)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT id, username, nickname, password_hash, salt,
                   COALESCE((SELECT updated_at FROM avatars WHERE user_id = users.id), 0),
                   baozaifan_id, banned
            FROM users WHERE id = @id
            """;
        cmd.Parameters.AddWithValue("@id", id);
        using var r = cmd.ExecuteReader();
        return r.Read() ? ReadUser(r) : null;
    }

    public static UserRow? FindUserByBaozaifanId(string baozaifanId)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT id, username, nickname, password_hash, salt,
                   COALESCE((SELECT updated_at FROM avatars WHERE user_id = users.id), 0),
                   baozaifan_id, banned
            FROM users WHERE baozaifan_id = @j COLLATE NOCASE
            """;
        cmd.Parameters.AddWithValue("@j", baozaifanId);
        using var r = cmd.ExecuteReader();
        return r.Read() ? ReadUser(r) : null;
    }

    private static UserRow ReadUser(SqliteDataReader r) => new()
    {
        Id = r.GetInt64(0),
        Username = r.GetString(1),
        Nickname = r.GetString(2),
        PasswordHash = r.GetString(3),
        Salt = r.GetString(4),
        AvatarVersion = r.GetInt64(5),
        BaozaifanId = r.GetString(6),
        Banned = r.GetInt64(7) != 0,
    };

    /// <summary>创建用户；用户名已存在时返回 null。</summary>
    public static UserRow? CreateUser(string username, string nickname, string passwordHash, string salt)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            INSERT INTO users(username, nickname, password_hash, salt, created_at)
            VALUES(@u, @n, @h, @s, @t);
            SELECT last_insert_rowid();
            """;
        cmd.Parameters.AddWithValue("@u", username);
        cmd.Parameters.AddWithValue("@n", nickname);
        cmd.Parameters.AddWithValue("@h", passwordHash);
        cmd.Parameters.AddWithValue("@s", salt);
        cmd.Parameters.AddWithValue("@t", NowMs());
        try
        {
            long id = (long)(cmd.ExecuteScalar() ?? 0L);
            // 默认煲仔饭号：baozaifan_<id>，用户以后可以修改
            string baozaifanId = $"baozaifan_{id}";
            using var up = conn.CreateCommand();
            up.CommandText = "UPDATE users SET baozaifan_id = @j WHERE id = @id";
            up.Parameters.AddWithValue("@j", baozaifanId);
            up.Parameters.AddWithValue("@id", id);
            up.ExecuteNonQuery();
            return new UserRow { Id = id, Username = username, Nickname = nickname, PasswordHash = passwordHash, Salt = salt, BaozaifanId = baozaifanId };
        }
        catch (SqliteException ex) when (ex.SqliteErrorCode == 19) // SQLITE_CONSTRAINT
        {
            return null;
        }
    }

    public static bool UpdateBaozaifanId(long userId, string baozaifanId)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "UPDATE users SET baozaifan_id = @j WHERE id = @id";
        cmd.Parameters.AddWithValue("@j", baozaifanId);
        cmd.Parameters.AddWithValue("@id", userId);
        return cmd.ExecuteNonQuery() > 0;
    }

    public static bool UpdateNickname(long userId, string nickname)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "UPDATE users SET nickname = @n WHERE id = @id";
        cmd.Parameters.AddWithValue("@n", nickname);
        cmd.Parameters.AddWithValue("@id", userId);
        return cmd.ExecuteNonQuery() > 0;
    }

    public static bool UpdatePassword(long userId, string passwordHash, string salt)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "UPDATE users SET password_hash = @h, salt = @s WHERE id = @id";
        cmd.Parameters.AddWithValue("@h", passwordHash);
        cmd.Parameters.AddWithValue("@s", salt);
        cmd.Parameters.AddWithValue("@id", userId);
        return cmd.ExecuteNonQuery() > 0;
    }

    /// <summary>修改密码后注销该用户除当前 token 以外的所有会话。</summary>
    public static int DeleteOtherSessions(long userId, string keepToken)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "DELETE FROM sessions WHERE user_id = @u AND token <> @t";
        cmd.Parameters.AddWithValue("@u", userId);
        cmd.Parameters.AddWithValue("@t", HashToken(keepToken));
        return cmd.ExecuteNonQuery();
    }

    /// <summary>按煲仔饭号精确查找用户（煲仔饭号唯一；名字 / 账号都不能用来搜索）。</summary>
    public static List<SearchUserDto> SearchUsers(long me, string baozaifanId, int limit = 30)
    {
        var users = new List<UserDto>();
        using (var conn = Open())
        using (var cmd = conn.CreateCommand())
        {
            cmd.CommandText = """
                SELECT id, username, nickname,
                       COALESCE((SELECT updated_at FROM avatars WHERE user_id = users.id), 0),
                       baozaifan_id
                FROM users
                WHERE baozaifan_id = @kw COLLATE NOCASE
                ORDER BY username COLLATE NOCASE LIMIT @lim
                """;
            cmd.Parameters.AddWithValue("@kw", baozaifanId);
            cmd.Parameters.AddWithValue("@lim", limit);
            using var r = cmd.ExecuteReader();
            while (r.Read())
                users.Add(new UserDto(r.GetInt64(0), r.GetString(1), r.GetString(2), r.GetInt64(3), r.GetString(4)));
        }

        var list = new List<SearchUserDto>(users.Count);
        foreach (var u in users)
            list.Add(new SearchUserDto(
                u.Id, u.Username, u.Nickname,
                u.Id == me ? "self" : GetRelation(me, u.Id),
                u.AvatarVersion, u.BaozaifanId));
        return list;
    }

    // ---------------- 头像（图片二进制存在 SQLite 的 avatars 表里） ----------------

    public static long SetAvatar(long userId, string mime, byte[] data)
    {
        long now = NowMs();
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            INSERT INTO avatars(user_id, mime, data, updated_at) VALUES(@u, @m, @d, @t)
            ON CONFLICT(user_id) DO UPDATE
                SET mime = excluded.mime, data = excluded.data, updated_at = excluded.updated_at
            """;
        cmd.Parameters.AddWithValue("@u", userId);
        cmd.Parameters.AddWithValue("@m", mime);
        cmd.Parameters.AddWithValue("@d", data);
        cmd.Parameters.AddWithValue("@t", now);
        cmd.ExecuteNonQuery();
        return now;
    }

    public static void DeleteAvatar(long userId)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "DELETE FROM avatars WHERE user_id = @u";
        cmd.Parameters.AddWithValue("@u", userId);
        cmd.ExecuteNonQuery();
    }

    public static (string Mime, byte[] Data)? GetAvatar(long userId)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "SELECT mime, data FROM avatars WHERE user_id = @u";
        cmd.Parameters.AddWithValue("@u", userId);
        using var r = cmd.ExecuteReader();
        if (!r.Read()) return null;
        return (r.GetString(0), (byte[])r["data"]);
    }

    // ---------------- 会话 token（库里存 SHA-256 哈希，不存明文） ----------------

    private static string HashToken(string token) =>
        Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(token))).ToLowerInvariant();

    /// <summary>删除该用户的所有会话（同一账号只允许一个客户端在线）。</summary>
    public static int DeleteUserSessions(long userId)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "DELETE FROM sessions WHERE user_id = @u";
        cmd.Parameters.AddWithValue("@u", userId);
        return cmd.ExecuteNonQuery();
    }

    public static string CreateSession(long userId)
    {
        string token = Convert.ToHexString(RandomNumberGenerator.GetBytes(32)).ToLowerInvariant();
        long now = NowMs();
        const long ttlMs = 30L * 24 * 3600 * 1000;
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "INSERT INTO sessions(token, user_id, created_at, expires_at) VALUES(@t, @u, @c, @e)";
        cmd.Parameters.AddWithValue("@t", HashToken(token));
        cmd.Parameters.AddWithValue("@u", userId);
        cmd.Parameters.AddWithValue("@c", now);
        cmd.Parameters.AddWithValue("@e", now + ttlMs);
        cmd.ExecuteNonQuery();
        return token;
    }

    public static UserRow? FindUserByToken(string token)
    {
        if (string.IsNullOrWhiteSpace(token))
            return null;
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT u.id, u.username, u.nickname, u.password_hash, u.salt,
                   COALESCE((SELECT updated_at FROM avatars a WHERE a.user_id = u.id), 0),
                   u.baozaifan_id, u.banned
            FROM sessions s JOIN users u ON u.id = s.user_id
            WHERE s.token = @t AND s.expires_at > @now AND u.banned = 0
            """;
        cmd.Parameters.AddWithValue("@t", HashToken(token));
        cmd.Parameters.AddWithValue("@now", NowMs());
        using var r = cmd.ExecuteReader();
        return r.Read() ? ReadUser(r) : null;
    }

    public static void DeleteSession(string token)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "DELETE FROM sessions WHERE token = @t";
        cmd.Parameters.AddWithValue("@t", HashToken(token));
        cmd.ExecuteNonQuery();
    }

    // ---------------- 好友关系 ----------------

    public static bool AreFriends(long a, long b)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "SELECT EXISTS(SELECT 1 FROM friends WHERE user_id = @a AND friend_id = @b)";
        cmd.Parameters.AddWithValue("@a", a);
        cmd.Parameters.AddWithValue("@b", b);
        return Convert.ToInt64(cmd.ExecuteScalar() ?? 0L) != 0;
    }

    /// <summary>me 与 other 的关系：friend / outgoing（我已申请）/ incoming（对方已申请）/ none。</summary>
    public static string GetRelation(long me, long other)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT
                EXISTS(SELECT 1 FROM friends WHERE user_id = @me AND friend_id = @other),
                EXISTS(SELECT 1 FROM friend_requests WHERE from_user_id = @me AND to_user_id = @other AND status = 0),
                EXISTS(SELECT 1 FROM friend_requests WHERE from_user_id = @other AND to_user_id = @me AND status = 0)
            """;
        cmd.Parameters.AddWithValue("@me", me);
        cmd.Parameters.AddWithValue("@other", other);
        using var r = cmd.ExecuteReader();
        if (!r.Read()) return "none";
        if (r.GetInt64(0) != 0) return "friend";
        if (r.GetInt64(1) != 0) return "outgoing";
        if (r.GetInt64(2) != 0) return "incoming";
        return "none";
    }

    public static List<UserDto> GetFriends(long me)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT u.id, u.username, u.nickname,
                   COALESCE((SELECT updated_at FROM avatars a WHERE a.user_id = u.id), 0),
                   u.baozaifan_id
            FROM friends f JOIN users u ON u.id = f.friend_id
            WHERE f.user_id = @me
            ORDER BY u.nickname COLLATE NOCASE, u.id
            """;
        cmd.Parameters.AddWithValue("@me", me);
        var list = new List<UserDto>();
        using var r = cmd.ExecuteReader();
        while (r.Read())
            list.Add(new UserDto(r.GetInt64(0), r.GetString(1), r.GetString(2), r.GetInt64(3), r.GetString(4)));
        return list;
    }

    public static FriendRequestRow? FindPendingRequest(long fromUserId, long toUserId)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT id, from_user_id, to_user_id, message, status, created_at
            FROM friend_requests
            WHERE from_user_id = @f AND to_user_id = @t AND status = 0
            """;
        cmd.Parameters.AddWithValue("@f", fromUserId);
        cmd.Parameters.AddWithValue("@t", toUserId);
        using var r = cmd.ExecuteReader();
        return r.Read() ? ReadFriendRequest(r) : null;
    }

    public static FriendRequestRow? FindRequestById(long id)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "SELECT id, from_user_id, to_user_id, message, status, created_at FROM friend_requests WHERE id = @id";
        cmd.Parameters.AddWithValue("@id", id);
        using var r = cmd.ExecuteReader();
        return r.Read() ? ReadFriendRequest(r) : null;
    }

    private static FriendRequestRow ReadFriendRequest(SqliteDataReader r) => new(
        r.GetInt64(0), r.GetInt64(1), r.GetInt64(2), r.GetString(3), r.GetInt32(4), r.GetInt64(5));

    public static FriendRequestRow CreateFriendRequest(long fromUserId, long toUserId, string message)
    {
        long now = NowMs();
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            INSERT INTO friend_requests(from_user_id, to_user_id, message, status, created_at)
            VALUES(@f, @t, @m, 0, @c);
            SELECT last_insert_rowid();
            """;
        cmd.Parameters.AddWithValue("@f", fromUserId);
        cmd.Parameters.AddWithValue("@t", toUserId);
        cmd.Parameters.AddWithValue("@m", message);
        cmd.Parameters.AddWithValue("@c", now);
        long id = (long)(cmd.ExecuteScalar() ?? 0L);
        return new FriendRequestRow(id, fromUserId, toUserId, message, 0, now);
    }

    public static List<FriendRequestDto> GetIncomingFriendRequests(long me)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT fr.id, u.id, u.username, u.nickname,
                   COALESCE((SELECT updated_at FROM avatars a WHERE a.user_id = u.id), 0),
                   u.baozaifan_id, fr.message, fr.created_at
            FROM friend_requests fr JOIN users u ON u.id = fr.from_user_id
            WHERE fr.to_user_id = @me AND fr.status = 0
            ORDER BY fr.id DESC
            """;
        cmd.Parameters.AddWithValue("@me", me);
        var list = new List<FriendRequestDto>();
        using var r = cmd.ExecuteReader();
        while (r.Read())
        {
            list.Add(new FriendRequestDto(
                r.GetInt64(0),
                new UserDto(r.GetInt64(1), r.GetString(2), r.GetString(3), r.GetInt64(4), r.GetString(5)),
                r.GetString(6),
                r.GetInt64(7)));
        }
        return list;
    }

    /// <summary>同意申请：申请置为已同意，并双向写入 friends 表。</summary>
    public static void AcceptFriendRequest(FriendRequestRow request)
    {
        long now = NowMs();
        using var conn = Open();
        using var tx = conn.BeginTransaction();
        using (var cmd = conn.CreateCommand())
        {
            cmd.Transaction = tx;
            cmd.CommandText = "UPDATE friend_requests SET status = 1, handled_at = @t WHERE id = @id AND status = 0";
            cmd.Parameters.AddWithValue("@t", now);
            cmd.Parameters.AddWithValue("@id", request.Id);
            cmd.ExecuteNonQuery();
        }
        using (var cmd = conn.CreateCommand())
        {
            cmd.Transaction = tx;
            cmd.CommandText = "INSERT OR IGNORE INTO friends(user_id, friend_id, created_at) VALUES(@a, @b, @t), (@b, @a, @t)";
            cmd.Parameters.AddWithValue("@a", request.FromUserId);
            cmd.Parameters.AddWithValue("@b", request.ToUserId);
            cmd.Parameters.AddWithValue("@t", now);
            cmd.ExecuteNonQuery();
        }
        tx.Commit();
    }

    public static void RejectFriendRequest(long requestId)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "UPDATE friend_requests SET status = 2, handled_at = @t WHERE id = @id AND status = 0";
        cmd.Parameters.AddWithValue("@t", NowMs());
        cmd.Parameters.AddWithValue("@id", requestId);
        cmd.ExecuteNonQuery();
    }

    /// <summary>删除好友（双向删除），返回是否删掉了记录。</summary>
    public static int DeleteFriend(long me, long friendId)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "DELETE FROM friends WHERE (user_id = @me AND friend_id = @f) OR (user_id = @f AND friend_id = @me)";
        cmd.Parameters.AddWithValue("@me", me);
        cmd.Parameters.AddWithValue("@f", friendId);
        return cmd.ExecuteNonQuery();
    }

    // ---------------- 文件存储 ----------------

    public static (long Id, string Name, string Mime, long Size) InsertFile(string name, string mime, byte[] data)
    {
        long now = NowMs();
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            INSERT INTO files(name, mime, size, data, created_at) VALUES(@n, @m, @s, @d, @t);
            SELECT last_insert_rowid();
            """;
        cmd.Parameters.AddWithValue("@n", name);
        cmd.Parameters.AddWithValue("@m", mime);
        cmd.Parameters.AddWithValue("@s", data.Length);
        cmd.Parameters.AddWithValue("@d", data);
        cmd.Parameters.AddWithValue("@t", now);
        long id = (long)(cmd.ExecuteScalar() ?? 0L);
        return (id, name, mime, data.Length);
    }

    public static (string Name, string Mime, byte[] Data)? GetFile(long id)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "SELECT name, mime, data FROM files WHERE id = @id";
        cmd.Parameters.AddWithValue("@id", id);
        using var r = cmd.ExecuteReader();
        if (!r.Read()) return null;
        return (r.GetString(0), r.GetString(1), (byte[])r["data"]);
    }

    public static (string Name, long Size)? GetFileMeta(long id)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "SELECT name, size FROM files WHERE id = @id";
        cmd.Parameters.AddWithValue("@id", id);
        using var r = cmd.ExecuteReader();
        return r.Read() ? (r.GetString(0), r.GetInt64(1)) : null;
    }

    private static string TruncatePreview(string text)
    {
        string s = text.Replace('\n', ' ').Replace('\r', ' ').Trim();
        return s.Length <= 60 ? s : s[..60] + "…";
    }

    private static string PreviewFromFields(string kind, string content, string fileName, bool recalled)
    {
        if (recalled) return "撤回了一条消息";
        if (kind == "image") return "[图片]";
        if (kind == "file") return string.IsNullOrEmpty(fileName) ? "[文件]" : "[文件] " + fileName;
        if (kind == "voice") return "[语音]";
        if (kind == "location") return "[位置]";
        return TruncatePreview(content);
    }

    /// <summary>单聊引用预览：只能引用同一对话里的消息。</summary>
    private static string BuildPrivateReplyPreview(long a, long b, long replyToId)
    {
        if (replyToId <= 0) return "";
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT kind, content, file_name, recalled FROM messages
            WHERE id = @id AND ((from_user_id = @a AND to_user_id = @b) OR (from_user_id = @b AND to_user_id = @a))
            """;
        cmd.Parameters.AddWithValue("@id", replyToId);
        cmd.Parameters.AddWithValue("@a", a);
        cmd.Parameters.AddWithValue("@b", b);
        using var r = cmd.ExecuteReader();
        if (!r.Read()) return "";
        return PreviewFromFields(r.GetString(0), MessageCipher.Decrypt(r.GetString(1)), r.GetString(2), r.GetInt64(3) != 0);
    }

    /// <summary>群聊引用预览：只能引用同一个群里的消息，带发送者名字。</summary>
    private static string BuildGroupReplyPreview(long groupId, long replyToId)
    {
        if (replyToId <= 0) return "";
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT gm.kind, gm.content, gm.file_name, gm.recalled, u.nickname
            FROM group_messages gm JOIN users u ON u.id = gm.from_user_id
            WHERE gm.id = @id AND gm.group_id = @g
            """;
        cmd.Parameters.AddWithValue("@id", replyToId);
        cmd.Parameters.AddWithValue("@g", groupId);
        using var r = cmd.ExecuteReader();
        if (!r.Read()) return "";
        string preview = PreviewFromFields(r.GetString(0), MessageCipher.Decrypt(r.GetString(1)), r.GetString(2), r.GetInt64(3) != 0);
        return $"{r.GetString(4)}: {preview}";
    }

    // ---------------- 消息（正文 AES-256-GCM 加密落库） ----------------

    public static MessageDto InsertMessage(long fromUserId, long toUserId, string content,
        string kind = "text", long fileId = 0, long replyToId = 0, int duration = 0)
    {
        long now = NowMs();
        string fileName = "";
        long fileSize = 0;
        if (kind == "location")
        {
            fileId = 0;
            duration = 0;
        }
        else if (kind != "text")
        {
            var meta = GetFileMeta(fileId);
            if (meta == null) { kind = "text"; fileId = 0; duration = 0; }
            else { fileName = meta.Value.Name; fileSize = meta.Value.Size; }
        }
        string replyPreview = BuildPrivateReplyPreview(fromUserId, toUserId, replyToId);
        if (replyPreview.Length == 0) replyToId = 0;
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            INSERT INTO messages(from_user_id, to_user_id, content, created_at, is_read, kind, file_id, file_name, file_size, reply_to_id, reply_preview, duration)
            VALUES(@f, @t, @c, @ts, 0, @k, @fid, @fn, @fs, @rid, @rp, @dur);
            SELECT last_insert_rowid();
            """;
        cmd.Parameters.AddWithValue("@f", fromUserId);
        cmd.Parameters.AddWithValue("@t", toUserId);
        cmd.Parameters.AddWithValue("@c", MessageCipher.Encrypt(content));
        cmd.Parameters.AddWithValue("@ts", now);
        cmd.Parameters.AddWithValue("@k", kind);
        cmd.Parameters.AddWithValue("@fid", fileId);
        cmd.Parameters.AddWithValue("@fn", fileName);
        cmd.Parameters.AddWithValue("@fs", fileSize);
        cmd.Parameters.AddWithValue("@rid", replyToId);
        cmd.Parameters.AddWithValue("@rp", replyPreview);
        cmd.Parameters.AddWithValue("@dur", duration);
        long id = (long)(cmd.ExecuteScalar() ?? 0L);
        return new MessageDto(id, fromUserId, toUserId, content, now, false, kind, fileId, fileName, fileSize, false, replyToId, replyPreview, duration);
    }

    private static MessageDto ReadMessage(SqliteDataReader r) => new(
        r.GetInt64(0), r.GetInt64(1), r.GetInt64(2),
        MessageCipher.Decrypt(r.GetString(3)), r.GetInt64(4), r.GetInt64(5) != 0,
        r.GetString(6), r.GetInt64(7), r.GetString(8), r.GetInt64(9),
        r.GetInt64(10) != 0, r.GetInt64(11), r.GetString(12), (int)r.GetInt64(13));

    private const string MessageColumns =
        "id, from_user_id, to_user_id, content, created_at, is_read, kind, file_id, file_name, file_size, recalled, reply_to_id, reply_preview, duration";

    /// <summary>取与指定用户的历史消息，返回按 id 升序排列的最近 limit 条；beforeId&gt;0 时取更早的。</summary>
    public static List<MessageDto> GetMessages(long me, long peer, long beforeId, int limit)
    {
        if (limit <= 0) limit = 50;
        if (limit > 200) limit = 200;
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = $"""
            SELECT {MessageColumns} FROM messages
            WHERE ((from_user_id = @me AND to_user_id = @peer) OR (from_user_id = @peer AND to_user_id = @me))
              AND id > COALESCE((SELECT cleared_before_id FROM conversation_clears
                                 WHERE user_id = @me AND peer_id = @peer), 0)
              AND (@before = 0 OR id < @before)
            ORDER BY id DESC LIMIT @lim
            """;
        cmd.Parameters.AddWithValue("@me", me);
        cmd.Parameters.AddWithValue("@peer", peer);
        cmd.Parameters.AddWithValue("@before", beforeId);
        cmd.Parameters.AddWithValue("@lim", limit);
        var list = new List<MessageDto>();
        using var r = cmd.ExecuteReader();
        while (r.Read())
            list.Add(ReadMessage(r));
        list.Reverse();
        return list;
    }

    /// <summary>查询单聊消息元信息（撤回权限 / 时间校验用）。</summary>
    public static (long FromUserId, long ToUserId, long CreatedAt, bool Recalled)? GetMessageMeta(long id)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "SELECT from_user_id, to_user_id, created_at, recalled FROM messages WHERE id = @id";
        cmd.Parameters.AddWithValue("@id", id);
        using var r = cmd.ExecuteReader();
        return r.Read() ? (r.GetInt64(0), r.GetInt64(1), r.GetInt64(2), r.GetInt64(3) != 0) : null;
    }

    public static void MarkMessageRecalled(long id)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "UPDATE messages SET recalled = 1, content = @c, reply_preview = '' WHERE id = @id";
        cmd.Parameters.AddWithValue("@c", MessageCipher.Encrypt(""));
        cmd.Parameters.AddWithValue("@id", id);
        cmd.ExecuteNonQuery();
    }

    /// <summary>清空 me 与 peer 的聊天记录（只对 me 生效，不影响对方）。返回清空到的消息 id。</summary>
    public static long ClearConversation(long me, long peer)
    {
        using var conn = Open();
        long maxId;
        using (var cmd = conn.CreateCommand())
        {
            cmd.CommandText = """
                SELECT COALESCE(MAX(id), 0) FROM messages
                WHERE (from_user_id = @me AND to_user_id = @peer)
                   OR (from_user_id = @peer AND to_user_id = @me)
                """;
            cmd.Parameters.AddWithValue("@me", me);
            cmd.Parameters.AddWithValue("@peer", peer);
            maxId = Convert.ToInt64(cmd.ExecuteScalar());
        }
        if (maxId <= 0) return 0;
        using (var cmd = conn.CreateCommand())
        {
            cmd.CommandText = """
                INSERT INTO conversation_clears(user_id, peer_id, cleared_before_id)
                VALUES(@me, @peer, @id)
                ON CONFLICT(user_id, peer_id) DO UPDATE
                    SET cleared_before_id = MAX(cleared_before_id, excluded.cleared_before_id)
                """;
            cmd.Parameters.AddWithValue("@me", me);
            cmd.Parameters.AddWithValue("@peer", peer);
            cmd.Parameters.AddWithValue("@id", maxId);
            cmd.ExecuteNonQuery();
        }
        return maxId;
    }

    public static int MarkRead(long me, long peer)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "UPDATE messages SET is_read = 1 WHERE to_user_id = @me AND from_user_id = @peer AND is_read = 0";
        cmd.Parameters.AddWithValue("@me", me);
        cmd.Parameters.AddWithValue("@peer", peer);
        int marked = cmd.ExecuteNonQuery();
        ClearMarkedUnread(me, peer);
        return marked;
    }

    // ---------------- 会话状态（按用户独立：置顶 / 隐藏 / 手动标为未读） ----------------

    public static void SetPinned(long me, long peer, bool pinned)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            INSERT INTO conversation_states(user_id, peer_id, pinned) VALUES(@me, @peer, @p)
            ON CONFLICT(user_id, peer_id) DO UPDATE SET pinned = excluded.pinned
            """;
        cmd.Parameters.AddWithValue("@me", me);
        cmd.Parameters.AddWithValue("@peer", peer);
        cmd.Parameters.AddWithValue("@p", pinned ? 1 : 0);
        cmd.ExecuteNonQuery();
    }

    public static void SetMarkedUnread(long me, long peer)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            INSERT INTO conversation_states(user_id, peer_id, marked_unread) VALUES(@me, @peer, 1)
            ON CONFLICT(user_id, peer_id) DO UPDATE SET marked_unread = 1
            """;
        cmd.Parameters.AddWithValue("@me", me);
        cmd.Parameters.AddWithValue("@peer", peer);
        cmd.ExecuteNonQuery();
    }

    public static void ClearMarkedUnread(long me, long peer)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            INSERT INTO conversation_states(user_id, peer_id, marked_unread) VALUES(@me, @peer, 0)
            ON CONFLICT(user_id, peer_id) DO UPDATE SET marked_unread = 0
            """;
        cmd.Parameters.AddWithValue("@me", me);
        cmd.Parameters.AddWithValue("@peer", peer);
        cmd.ExecuteNonQuery();
    }

    /// <summary>隐藏 / 恢复会话在列表中的显示（消息记录不受影响）。</summary>
    public static void SetHidden(long me, long peer, bool hidden)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            INSERT INTO conversation_states(user_id, peer_id, hidden) VALUES(@me, @peer, @h)
            ON CONFLICT(user_id, peer_id) DO UPDATE SET hidden = excluded.hidden
            """;
        cmd.Parameters.AddWithValue("@me", me);
        cmd.Parameters.AddWithValue("@peer", peer);
        cmd.Parameters.AddWithValue("@h", hidden ? 1 : 0);
        cmd.ExecuteNonQuery();
    }

    /// <summary>消息免打扰（只影响自己：不显示未读红点、不计入未读总数）。</summary>
    public static void SetMuted(long me, long peer, bool muted)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            INSERT INTO conversation_states(user_id, peer_id, muted) VALUES(@me, @peer, @m)
            ON CONFLICT(user_id, peer_id) DO UPDATE SET muted = excluded.muted
            """;
        cmd.Parameters.AddWithValue("@me", me);
        cmd.Parameters.AddWithValue("@peer", peer);
        cmd.Parameters.AddWithValue("@m", muted ? 1 : 0);
        cmd.ExecuteNonQuery();
    }

    public static List<ConversationDto> GetConversations(long me)
    {
        // 1) 每个对端的最后一条消息（跳过已被自己清空的部分）
        var latest = new List<(long PeerId, MessageDto Msg)>();
        using (var conn = Open())
        using (var cmd = conn.CreateCommand())
        {
            cmd.CommandText = """
                SELECT m.id, m.from_user_id, m.to_user_id, m.content, m.created_at, m.is_read,
                       m.kind, m.file_id, m.file_name, m.file_size, m.recalled, m.reply_to_id, m.reply_preview, m.duration,
                       CASE WHEN m.from_user_id = @me THEN m.to_user_id ELSE m.from_user_id END AS peer_id
                FROM messages m
                JOIN (
                    SELECT MAX(m2.id) AS max_id FROM messages m2
                    LEFT JOIN conversation_clears c
                      ON c.user_id = @me
                     AND c.peer_id = CASE WHEN m2.from_user_id = @me THEN m2.to_user_id ELSE m2.from_user_id END
                    WHERE (m2.from_user_id = @me OR m2.to_user_id = @me)
                      AND m2.id > COALESCE(c.cleared_before_id, 0)
                    GROUP BY CASE WHEN m2.from_user_id = @me THEN m2.to_user_id ELSE m2.from_user_id END
                ) t ON m.id = t.max_id
                ORDER BY m.id DESC
                """;
            cmd.Parameters.AddWithValue("@me", me);
            using var r = cmd.ExecuteReader();
            while (r.Read())
            {
                var msg = ReadMessage(r);
                latest.Add((r.GetInt64(14), msg));
            }
        }

        // 2) 每个对端的未读数（跳过已被自己清空的部分）
        var unread = new Dictionary<long, int>();
        using (var conn = Open())
        using (var cmd = conn.CreateCommand())
        {
            cmd.CommandText = """
                SELECT m.from_user_id, COUNT(*) FROM messages m
                LEFT JOIN conversation_clears c
                  ON c.user_id = @me AND c.peer_id = m.from_user_id
                WHERE m.to_user_id = @me AND m.is_read = 0
                  AND m.id > COALESCE(c.cleared_before_id, 0)
                GROUP BY m.from_user_id
                """;
            cmd.Parameters.AddWithValue("@me", me);
            using var r = cmd.ExecuteReader();
            while (r.Read())
                unread[r.GetInt64(0)] = r.GetInt32(1);
        }

        // 3) 每个会话的用户状态（置顶 / 隐藏 / 免打扰 / 手动标为未读）
        var states = new Dictionary<long, (bool Pinned, bool Hidden, bool Muted, bool MarkedUnread)>();
        using (var conn = Open())
        using (var cmd = conn.CreateCommand())
        {
            cmd.CommandText = "SELECT peer_id, pinned, hidden, muted, marked_unread FROM conversation_states WHERE user_id = @me";
            cmd.Parameters.AddWithValue("@me", me);
            using var r = cmd.ExecuteReader();
            while (r.Read())
                states[r.GetInt64(0)] = (r.GetInt64(1) != 0, r.GetInt64(2) != 0, r.GetInt64(3) != 0, r.GetInt64(4) != 0);
        }

        // 4) 拼上对方用户信息；隐藏的会话不出现在列表里（记录仍保留）
        var result = new List<ConversationDto>();
        foreach (var (peerId, msg) in latest)
        {
            var peer = FindUserById(peerId);
            if (peer == null) continue;
            states.TryGetValue(peerId, out var st);
            if (st.Hidden) continue;
            int u = unread.TryGetValue(peerId, out int count) ? count : 0;
            if (st.MarkedUnread && u == 0) u = 1;
            result.Add(new ConversationDto(
                new UserDto(peer.Id, peer.Username, peer.Nickname, peer.AvatarVersion, peer.BaozaifanId),
                msg,
                u,
                st.Pinned,
                st.Muted,
                null));
        }

        // 5) 群会话：我加入的群 + 群状态 + 最后一条群消息 + 未读数
        var groupRows = new List<(GroupDto Group, long LastReadId)>();
        using (var conn = Open())
        using (var cmd = conn.CreateCommand())
        {
            cmd.CommandText = """
                SELECT g.id, g.name, g.owner_id, g.notice, g.created_at,
                       (SELECT COUNT(*) FROM group_members gm2 WHERE gm2.group_id = g.id),
                       COALESCE((SELECT updated_at FROM group_avatars ga WHERE ga.group_id = g.id), 0),
                       gm.last_read_id
                FROM group_members gm JOIN groups g ON g.id = gm.group_id
                WHERE gm.user_id = @me
                """;
            cmd.Parameters.AddWithValue("@me", me);
            using var r = cmd.ExecuteReader();
            while (r.Read())
            {
                var gd = new GroupDto(r.GetInt64(0), r.GetString(1), r.GetInt64(2), r.GetString(3), r.GetInt64(4), r.GetInt32(5), r.GetInt64(6));
                groupRows.Add((gd, r.GetInt64(7)));
            }
        }
        var gStates = new Dictionary<long, (bool Pinned, bool Hidden, bool Muted, bool MarkedUnread)>();
        using (var conn = Open())
        using (var cmd = conn.CreateCommand())
        {
            cmd.CommandText = "SELECT group_id, pinned, hidden, muted, marked_unread FROM group_states WHERE user_id = @me";
            cmd.Parameters.AddWithValue("@me", me);
            using var r = cmd.ExecuteReader();
            while (r.Read())
                gStates[r.GetInt64(0)] = (r.GetInt64(1) != 0, r.GetInt64(2) != 0, r.GetInt64(3) != 0, r.GetInt64(4) != 0);
        }
        var gClears = new Dictionary<long, long>();
        using (var conn = Open())
        using (var cmd = conn.CreateCommand())
        {
            cmd.CommandText = "SELECT group_id, cleared_before_id FROM group_clears WHERE user_id = @me";
            cmd.Parameters.AddWithValue("@me", me);
            using var r = cmd.ExecuteReader();
            while (r.Read())
                gClears[r.GetInt64(0)] = r.GetInt64(1);
        }
        foreach (var (gd, lastReadId) in groupRows)
        {
            gStates.TryGetValue(gd.Id, out var gst);
            if (gst.Hidden) continue;
            long cleared = gClears.TryGetValue(gd.Id, out long cb) ? cb : 0;
            // 最后一条群消息（跳过已清空部分）；清空后没有新消息则不在列表中显示
            var last = GetLastGroupMessage(gd.Id, cleared);
            if (last == null) continue;
            int groupUnread = CountGroupUnread(gd.Id, me, Math.Max(lastReadId, cleared));
            if (gst.MarkedUnread && groupUnread == 0) groupUnread = 1;
            var lastDto = new MessageDto(
                last.Value.Id, last.Value.FromUserId, 0,
                last.Value.Content, last.Value.CreatedAt, true,
                last.Value.Kind, last.Value.FileId, last.Value.FileName, last.Value.FileSize,
                last.Value.Recalled, last.Value.ReplyToId, last.Value.ReplyPreview, last.Value.Duration);
            result.Add(new ConversationDto(null, lastDto, groupUnread, gst.Pinned, gst.Muted, gd));
        }

        // 置顶的排前面，其余按最后一条消息时间倒序
        result.Sort((a, b) =>
        {
            if (a.Pinned != b.Pinned) return a.Pinned ? -1 : 1;
            int cmp = b.LastMessage.CreatedAt.CompareTo(a.LastMessage.CreatedAt);
            return cmp != 0 ? cmp : b.LastMessage.Id.CompareTo(a.LastMessage.Id);
        });
        return result;
    }

    // ---------------- 群聊 ----------------

    public static GroupDto CreateGroup(string name, long ownerId, IReadOnlyList<long> memberIds)
    {
        long now = NowMs();
        using var conn = Open();
        using var tx = conn.BeginTransaction();
        long groupId;
        using (var cmd = conn.CreateCommand())
        {
            cmd.Transaction = tx;
            cmd.CommandText = "INSERT INTO groups(name, owner_id, notice, created_at) VALUES(@n, @o, '', @t); SELECT last_insert_rowid();";
            cmd.Parameters.AddWithValue("@n", name);
            cmd.Parameters.AddWithValue("@o", ownerId);
            cmd.Parameters.AddWithValue("@t", now);
            groupId = (long)(cmd.ExecuteScalar() ?? 0L);
        }
        var ids = new List<long>();
        ids.Add(ownerId);
        foreach (var id in memberIds)
            if (id != ownerId && !ids.Contains(id)) ids.Add(id);
        foreach (var uid in ids)
        {
            using var cmd = conn.CreateCommand();
            cmd.Transaction = tx;
            cmd.CommandText = "INSERT OR IGNORE INTO group_members(group_id, user_id, joined_at) VALUES(@g, @u, @t)";
            cmd.Parameters.AddWithValue("@g", groupId);
            cmd.Parameters.AddWithValue("@u", uid);
            cmd.Parameters.AddWithValue("@t", now);
            cmd.ExecuteNonQuery();
        }
        tx.Commit();
        return GetGroup(groupId)!;
    }

    public static GroupDto? GetGroup(long groupId)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT g.id, g.name, g.owner_id, g.notice, g.created_at,
                   (SELECT COUNT(*) FROM group_members gm WHERE gm.group_id = g.id),
                   COALESCE((SELECT updated_at FROM group_avatars ga WHERE ga.group_id = g.id), 0)
            FROM groups g WHERE g.id = @g
            """;
        cmd.Parameters.AddWithValue("@g", groupId);
        using var r = cmd.ExecuteReader();
        return r.Read()
            ? new GroupDto(r.GetInt64(0), r.GetString(1), r.GetInt64(2), r.GetString(3), r.GetInt64(4), r.GetInt32(5), r.GetInt64(6))
            : null;
    }

    /// <summary>我加入的所有群（按创建时间倒序）。</summary>
    public static List<GroupDto> GetGroupsOfUser(long me)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT g.id, g.name, g.owner_id, g.notice, g.created_at,
                   (SELECT COUNT(*) FROM group_members gm2 WHERE gm2.group_id = g.id),
                   COALESCE((SELECT updated_at FROM group_avatars ga WHERE ga.group_id = g.id), 0)
            FROM group_members gm JOIN groups g ON g.id = gm.group_id
            WHERE gm.user_id = @me
            ORDER BY g.id DESC
            """;
        cmd.Parameters.AddWithValue("@me", me);
        var list = new List<GroupDto>();
        using var r = cmd.ExecuteReader();
        while (r.Read())
            list.Add(new GroupDto(r.GetInt64(0), r.GetString(1), r.GetInt64(2), r.GetString(3), r.GetInt64(4), r.GetInt32(5), r.GetInt64(6)));
        return list;
    }

    public static void UpdateGroupName(long groupId, string name)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "UPDATE groups SET name = @n WHERE id = @g";
        cmd.Parameters.AddWithValue("@n", name);
        cmd.Parameters.AddWithValue("@g", groupId);
        cmd.ExecuteNonQuery();
    }

    // ---------------- 群头像 ----------------

    public static long SetGroupAvatar(long groupId, string mime, byte[] data)
    {
        long now = NowMs();
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            INSERT INTO group_avatars(group_id, mime, data, updated_at) VALUES(@g, @m, @d, @t)
            ON CONFLICT(group_id) DO UPDATE
                SET mime = excluded.mime, data = excluded.data, updated_at = excluded.updated_at
            """;
        cmd.Parameters.AddWithValue("@g", groupId);
        cmd.Parameters.AddWithValue("@m", mime);
        cmd.Parameters.AddWithValue("@d", data);
        cmd.Parameters.AddWithValue("@t", now);
        cmd.ExecuteNonQuery();
        return now;
    }

    public static void DeleteGroupAvatar(long groupId)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "DELETE FROM group_avatars WHERE group_id = @g";
        cmd.Parameters.AddWithValue("@g", groupId);
        cmd.ExecuteNonQuery();
    }

    public static (string Mime, byte[] Data)? GetGroupAvatar(long groupId)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "SELECT mime, data FROM group_avatars WHERE group_id = @g";
        cmd.Parameters.AddWithValue("@g", groupId);
        using var r = cmd.ExecuteReader();
        if (!r.Read()) return null;
        return (r.GetString(0), (byte[])r["data"]);
    }

    public static bool IsGroupMember(long groupId, long userId)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "SELECT EXISTS(SELECT 1 FROM group_members WHERE group_id = @g AND user_id = @u)";
        cmd.Parameters.AddWithValue("@g", groupId);
        cmd.Parameters.AddWithValue("@u", userId);
        return Convert.ToInt64(cmd.ExecuteScalar()) != 0;
    }

    public static List<UserDto> GetGroupMembers(long groupId)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT u.id, u.username, u.nickname,
                   COALESCE((SELECT updated_at FROM avatars a WHERE a.user_id = u.id), 0),
                   u.baozaifan_id
            FROM group_members gm JOIN users u ON u.id = gm.user_id
            WHERE gm.group_id = @g
            ORDER BY gm.joined_at, gm.user_id
            """;
        cmd.Parameters.AddWithValue("@g", groupId);
        var list = new List<UserDto>();
        using var r = cmd.ExecuteReader();
        while (r.Read())
            list.Add(new UserDto(r.GetInt64(0), r.GetString(1), r.GetString(2), r.GetInt64(3), r.GetString(4)));
        return list;
    }

    public static List<long> GetGroupMemberIds(long groupId)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "SELECT user_id FROM group_members WHERE group_id = @g";
        cmd.Parameters.AddWithValue("@g", groupId);
        var list = new List<long>();
        using var r = cmd.ExecuteReader();
        while (r.Read()) list.Add(r.GetInt64(0));
        return list;
    }

    /// <summary>把用户加入群，返回实际新增的用户 id。</summary>
    public static List<long> AddGroupMembers(long groupId, IEnumerable<long> userIds)
    {
        long now = NowMs();
        var added = new List<long>();
        using var conn = Open();
        foreach (var uid in userIds.Distinct())
        {
            using var cmd = conn.CreateCommand();
            cmd.CommandText = "INSERT OR IGNORE INTO group_members(group_id, user_id, joined_at) VALUES(@g, @u, @t)";
            cmd.Parameters.AddWithValue("@g", groupId);
            cmd.Parameters.AddWithValue("@u", uid);
            cmd.Parameters.AddWithValue("@t", now);
            if (cmd.ExecuteNonQuery() > 0) added.Add(uid);
        }
        return added;
    }

    public static bool RemoveGroupMember(long groupId, long userId)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "DELETE FROM group_members WHERE group_id = @g AND user_id = @u";
        cmd.Parameters.AddWithValue("@g", groupId);
        cmd.Parameters.AddWithValue("@u", userId);
        return cmd.ExecuteNonQuery() > 0;
    }

    public static void UpdateGroupOwner(long groupId, long newOwnerId)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "UPDATE groups SET owner_id = @o WHERE id = @g";
        cmd.Parameters.AddWithValue("@o", newOwnerId);
        cmd.Parameters.AddWithValue("@g", groupId);
        cmd.ExecuteNonQuery();
    }

    public static void UpdateGroupNotice(long groupId, string notice)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "UPDATE groups SET notice = @n WHERE id = @g";
        cmd.Parameters.AddWithValue("@n", notice);
        cmd.Parameters.AddWithValue("@g", groupId);
        cmd.ExecuteNonQuery();
    }

    public static void DeleteGroup(long groupId)
    {
        using var conn = Open();
        using var tx = conn.BeginTransaction();
        foreach (var sql in new[]
                 {
                     "DELETE FROM group_members WHERE group_id = @g",
                     "DELETE FROM group_messages WHERE group_id = @g",
                     "DELETE FROM group_clears WHERE group_id = @g",
                     "DELETE FROM group_states WHERE group_id = @g",
                     "DELETE FROM group_avatars WHERE group_id = @g",
                     "DELETE FROM groups WHERE id = @g",
                 })
        {
            using var cmd = conn.CreateCommand();
            cmd.Transaction = tx;
            cmd.CommandText = sql;
            cmd.Parameters.AddWithValue("@g", groupId);
            cmd.ExecuteNonQuery();
        }
        tx.Commit();
    }

    public static GroupMessageDto InsertGroupMessage(long groupId, long fromUserId, string content,
        string kind = "text", long fileId = 0, long replyToId = 0, int duration = 0)
    {
        long now = NowMs();
        string fileName = "";
        long fileSize = 0;
        if (kind == "location")
        {
            fileId = 0;
            duration = 0;
        }
        else if (kind != "text" && kind != "system")
        {
            var meta = GetFileMeta(fileId);
            if (meta == null) { kind = "text"; fileId = 0; duration = 0; }
            else { fileName = meta.Value.Name; fileSize = meta.Value.Size; }
        }
        string replyPreview = kind == "system" ? "" : BuildGroupReplyPreview(groupId, replyToId);
        if (replyPreview.Length == 0) replyToId = 0;
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            INSERT INTO group_messages(group_id, from_user_id, content, created_at, kind, file_id, file_name, file_size, reply_to_id, reply_preview, duration)
            VALUES(@g, @f, @c, @t, @k, @fid, @fn, @fs, @rid, @rp, @dur);
            SELECT last_insert_rowid();
            """;
        cmd.Parameters.AddWithValue("@g", groupId);
        cmd.Parameters.AddWithValue("@f", fromUserId);
        cmd.Parameters.AddWithValue("@c", MessageCipher.Encrypt(content));
        cmd.Parameters.AddWithValue("@t", now);
        cmd.Parameters.AddWithValue("@k", kind);
        cmd.Parameters.AddWithValue("@fid", fileId);
        cmd.Parameters.AddWithValue("@fn", fileName);
        cmd.Parameters.AddWithValue("@fs", fileSize);
        cmd.Parameters.AddWithValue("@rid", replyToId);
        cmd.Parameters.AddWithValue("@rp", replyPreview);
        cmd.Parameters.AddWithValue("@dur", duration);
        long id = (long)(cmd.ExecuteScalar() ?? 0L);
        // 新消息到来时，之前「不显示」的群会话重新出现
        using (var unhide = conn.CreateCommand())
        {
            unhide.CommandText = "UPDATE group_states SET hidden = 0 WHERE group_id = @g";
            unhide.Parameters.AddWithValue("@g", groupId);
            unhide.ExecuteNonQuery();
        }
        var from = FindUserById(fromUserId)!;
        return new GroupMessageDto(
            id, groupId,
            new UserDto(from.Id, from.Username, from.Nickname, from.AvatarVersion, from.BaozaifanId),
            content, now, kind, fileId, fileName, fileSize, false, replyToId, replyPreview, duration);
    }

    /// <summary>取群历史消息，按 id 升序返回最近 limit 条；跳过已被自己清空的部分。</summary>
    public static List<GroupMessageDto> GetGroupMessages(long me, long groupId, long beforeId, int limit)
    {
        if (limit <= 0) limit = 50;
        if (limit > 200) limit = 200;
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT gm.id, gm.group_id, gm.from_user_id, gm.content, gm.created_at,
                   gm.kind, gm.file_id, gm.file_name, gm.file_size, gm.recalled, gm.reply_to_id, gm.reply_preview, gm.duration,
                   u.username, u.nickname,
                   COALESCE((SELECT updated_at FROM avatars a WHERE a.user_id = u.id), 0),
                   u.baozaifan_id
            FROM group_messages gm JOIN users u ON u.id = gm.from_user_id
            WHERE gm.group_id = @g
              AND gm.id > COALESCE((SELECT cleared_before_id FROM group_clears WHERE group_id = @g AND user_id = @me), 0)
              AND (@before = 0 OR gm.id < @before)
            ORDER BY gm.id DESC LIMIT @lim
            """;
        cmd.Parameters.AddWithValue("@g", groupId);
        cmd.Parameters.AddWithValue("@me", me);
        cmd.Parameters.AddWithValue("@before", beforeId);
        cmd.Parameters.AddWithValue("@lim", limit);
        var list = new List<GroupMessageDto>();
        using var r = cmd.ExecuteReader();
        while (r.Read())
        {
            var from = new UserDto(r.GetInt64(2), r.GetString(13), r.GetString(14), r.GetInt64(15), r.GetString(16));
            list.Add(new GroupMessageDto(
                r.GetInt64(0), r.GetInt64(1), from, MessageCipher.Decrypt(r.GetString(3)), r.GetInt64(4),
                r.GetString(5), r.GetInt64(6), r.GetString(7), r.GetInt64(8),
                r.GetInt64(9) != 0, r.GetInt64(10), r.GetString(11), (int)r.GetInt64(12)));
        }
        list.Reverse();
        return list;
    }

    private static (long Id, long FromUserId, string Content, long CreatedAt, string Kind, long FileId, string FileName, long FileSize, bool Recalled, long ReplyToId, string ReplyPreview, int Duration)?
        GetLastGroupMessage(long groupId, long clearedBefore)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT id, from_user_id, content, created_at, kind, file_id, file_name, file_size, recalled, reply_to_id, reply_preview, duration
            FROM group_messages
            WHERE group_id = @g AND id > @c
            ORDER BY id DESC LIMIT 1
            """;
        cmd.Parameters.AddWithValue("@g", groupId);
        cmd.Parameters.AddWithValue("@c", clearedBefore);
        using var r = cmd.ExecuteReader();
        if (!r.Read()) return null;
        return (r.GetInt64(0), r.GetInt64(1), MessageCipher.Decrypt(r.GetString(2)), r.GetInt64(3),
            r.GetString(4), r.GetInt64(5), r.GetString(6), r.GetInt64(7),
            r.GetInt64(8) != 0, r.GetInt64(9), r.GetString(10), (int)r.GetInt64(11));
    }

    /// <summary>查询群消息元信息（撤回权限 / 时间校验用）。</summary>
    public static (long GroupId, long FromUserId, long CreatedAt, bool Recalled)? GetGroupMessageMeta(long id)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "SELECT group_id, from_user_id, created_at, recalled FROM group_messages WHERE id = @id";
        cmd.Parameters.AddWithValue("@id", id);
        using var r = cmd.ExecuteReader();
        return r.Read() ? (r.GetInt64(0), r.GetInt64(1), r.GetInt64(2), r.GetInt64(3) != 0) : null;
    }

    public static void MarkGroupMessageRecalled(long id)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "UPDATE group_messages SET recalled = 1, content = @c, reply_preview = '' WHERE id = @id";
        cmd.Parameters.AddWithValue("@c", MessageCipher.Encrypt(""));
        cmd.Parameters.AddWithValue("@id", id);
        cmd.ExecuteNonQuery();
    }

    private static int CountGroupUnread(long groupId, long me, long readUpTo)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "SELECT COUNT(*) FROM group_messages WHERE group_id = @g AND id > @r AND from_user_id <> @me";
        cmd.Parameters.AddWithValue("@g", groupId);
        cmd.Parameters.AddWithValue("@r", readUpTo);
        cmd.Parameters.AddWithValue("@me", me);
        return Convert.ToInt32(cmd.ExecuteScalar());
    }

    public static long ClearGroupConversation(long groupId, long me)
    {
        using var conn = Open();
        long maxId;
        using (var cmd = conn.CreateCommand())
        {
            cmd.CommandText = "SELECT COALESCE(MAX(id), 0) FROM group_messages WHERE group_id = @g";
            cmd.Parameters.AddWithValue("@g", groupId);
            maxId = Convert.ToInt64(cmd.ExecuteScalar());
        }
        if (maxId <= 0) return 0;
        using (var cmd = conn.CreateCommand())
        {
            cmd.CommandText = """
                INSERT INTO group_clears(group_id, user_id, cleared_before_id) VALUES(@g, @u, @id)
                ON CONFLICT(group_id, user_id) DO UPDATE
                    SET cleared_before_id = MAX(cleared_before_id, excluded.cleared_before_id)
                """;
            cmd.Parameters.AddWithValue("@g", groupId);
            cmd.Parameters.AddWithValue("@u", me);
            cmd.Parameters.AddWithValue("@id", maxId);
            cmd.ExecuteNonQuery();
        }
        return maxId;
    }

    public static void MarkGroupRead(long groupId, long me)
    {
        using var conn = Open();
        long maxId;
        using (var cmd = conn.CreateCommand())
        {
            cmd.CommandText = "SELECT COALESCE(MAX(id), 0) FROM group_messages WHERE group_id = @g";
            cmd.Parameters.AddWithValue("@g", groupId);
            maxId = Convert.ToInt64(cmd.ExecuteScalar());
        }
        using (var cmd = conn.CreateCommand())
        {
            cmd.CommandText = "UPDATE group_members SET last_read_id = MAX(last_read_id, @m) WHERE group_id = @g AND user_id = @u";
            cmd.Parameters.AddWithValue("@m", maxId);
            cmd.Parameters.AddWithValue("@g", groupId);
            cmd.Parameters.AddWithValue("@u", me);
            cmd.ExecuteNonQuery();
        }
        using (var cmd = conn.CreateCommand())
        {
            cmd.CommandText = """
                INSERT INTO group_states(group_id, user_id, marked_unread) VALUES(@g, @u, 0)
                ON CONFLICT(group_id, user_id) DO UPDATE SET marked_unread = 0
                """;
            cmd.Parameters.AddWithValue("@g", groupId);
            cmd.Parameters.AddWithValue("@u", me);
            cmd.ExecuteNonQuery();
        }
    }

    public static void SetGroupPinned(long groupId, long me, bool pinned)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            INSERT INTO group_states(group_id, user_id, pinned) VALUES(@g, @u, @p)
            ON CONFLICT(group_id, user_id) DO UPDATE SET pinned = excluded.pinned
            """;
        cmd.Parameters.AddWithValue("@g", groupId);
        cmd.Parameters.AddWithValue("@u", me);
        cmd.Parameters.AddWithValue("@p", pinned ? 1 : 0);
        cmd.ExecuteNonQuery();
    }

    public static void SetGroupHidden(long groupId, long me, bool hidden)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            INSERT INTO group_states(group_id, user_id, hidden) VALUES(@g, @u, @h)
            ON CONFLICT(group_id, user_id) DO UPDATE SET hidden = excluded.hidden
            """;
        cmd.Parameters.AddWithValue("@g", groupId);
        cmd.Parameters.AddWithValue("@u", me);
        cmd.Parameters.AddWithValue("@h", hidden ? 1 : 0);
        cmd.ExecuteNonQuery();
    }

    public static void SetGroupMuted(long groupId, long me, bool muted)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            INSERT INTO group_states(group_id, user_id, muted) VALUES(@g, @u, @m)
            ON CONFLICT(group_id, user_id) DO UPDATE SET muted = excluded.muted
            """;
        cmd.Parameters.AddWithValue("@g", groupId);
        cmd.Parameters.AddWithValue("@u", me);
        cmd.Parameters.AddWithValue("@m", muted ? 1 : 0);
        cmd.ExecuteNonQuery();
    }

    public static void SetGroupMarkedUnread(long groupId, long me)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            INSERT INTO group_states(group_id, user_id, marked_unread) VALUES(@g, @u, 1)
            ON CONFLICT(group_id, user_id) DO UPDATE SET marked_unread = 1
            """;
        cmd.Parameters.AddWithValue("@g", groupId);
        cmd.Parameters.AddWithValue("@u", me);
        cmd.ExecuteNonQuery();
    }

    // ---------------- 管理后台 ----------------

    public static void SetUserBanned(long userId, bool banned)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "UPDATE users SET banned = @b WHERE id = @id";
        cmd.Parameters.AddWithValue("@b", banned ? 1 : 0);
        cmd.Parameters.AddWithValue("@id", userId);
        cmd.ExecuteNonQuery();
    }

    public static List<AdminUserDto> ListAdminUsers(string? query, int limit, int offset)
    {
        using var conn = Open();
        using var cmd = conn.CreateCommand();
        string where = "";
        if (!string.IsNullOrWhiteSpace(query))
        {
            where = "WHERE u.username LIKE @kw COLLATE NOCASE OR u.nickname LIKE @kw OR u.baozaifan_id LIKE @kw COLLATE NOCASE";
            cmd.Parameters.AddWithValue("@kw", "%" + query.Trim() + "%");
        }
        cmd.CommandText = $"SELECT u.id, u.username, u.nickname, u.baozaifan_id, u.banned, u.created_at " +
                          $"FROM users u {where} ORDER BY u.id DESC LIMIT @lim OFFSET @off";
        cmd.Parameters.AddWithValue("@lim", limit);
        cmd.Parameters.AddWithValue("@off", offset);
        var list = new List<AdminUserDto>();
        using var r = cmd.ExecuteReader();
        while (r.Read())
        {
            list.Add(new AdminUserDto(
                r.GetInt64(0), r.GetString(1), r.GetString(2), r.GetString(3),
                r.GetInt64(4) != 0, r.GetInt64(5), false));
        }
        return list;
    }

    public static AdminStatsDto GetAdminStats()
    {
        using var conn = Open();
        long Scalar(string sql)
        {
            using var cmd = conn.CreateCommand();
            cmd.CommandText = sql;
            var v = cmd.ExecuteScalar();
            return v == null || v == DBNull.Value ? 0 : Convert.ToInt64(v);
        }
        long users = Scalar("SELECT COUNT(*) FROM users");
        long banned = Scalar("SELECT COUNT(*) FROM users WHERE banned = 1");
        long messages = Scalar("SELECT COUNT(*) FROM messages WHERE recalled = 0");
        long groupMessages = Scalar("SELECT COUNT(*) FROM group_messages WHERE recalled = 0");
        long groups = Scalar("SELECT COUNT(*) FROM groups");
        long files = Scalar("SELECT COUNT(*) FROM files");
        long dayStart = new DateTimeOffset(DateTime.UtcNow.Date, TimeSpan.Zero).ToUnixTimeMilliseconds();
        long newToday = Scalar($"SELECT COUNT(*) FROM users WHERE created_at >= {dayStart}");
        long msgToday = Scalar($"SELECT COUNT(*) FROM messages WHERE created_at >= {dayStart}")
                      + Scalar($"SELECT COUNT(*) FROM group_messages WHERE created_at >= {dayStart}");
        return new AdminStatsDto(users, banned, messages, groupMessages, groups, files, 0, newToday, msgToday);
    }
}
