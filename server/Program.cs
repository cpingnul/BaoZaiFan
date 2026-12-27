using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Net.WebSockets;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading.RateLimiting;
using Microsoft.AspNetCore.HttpsPolicy;
using Microsoft.AspNetCore.HttpOverrides;
using Microsoft.AspNetCore.RateLimiting;
using Baozaifan.Server;

var builder = WebApplication.CreateBuilder(args);

// ---------------- 监听地址 / HTTPS ----------------
// 开发模式（不设 BAOZAIFAN_CERT）：明文 HTTP，默认 http://0.0.0.0:5000，可用 BAOZAIFAN_URLS 覆盖。
// 生产模式（设置 BAOZAIFAN_CERT=PFX 路径，可配 BAOZAIFAN_CERT_PASSWORD）：
//   只在 https://0.0.0.0:${BAOZAIFAN_HTTPS_PORT:-5443} 上监听 HTTPS；
//   若再设置 BAOZAIFAN_HTTP_PORT，则额外监听该 HTTP 端口并把请求 301 重定向到 HTTPS。
string httpUrls = Environment.GetEnvironmentVariable("BAOZAIFAN_URLS") ?? "http://0.0.0.0:5000";
string? certPath = Environment.GetEnvironmentVariable("BAOZAIFAN_CERT");
string? certPassword = Environment.GetEnvironmentVariable("BAOZAIFAN_CERT_PASSWORD");
string? httpPort = Environment.GetEnvironmentVariable("BAOZAIFAN_HTTP_PORT");
string httpsPort = Environment.GetEnvironmentVariable("BAOZAIFAN_HTTPS_PORT") ?? "5443";
bool httpsEnabled = !string.IsNullOrWhiteSpace(certPath);
bool httpsRedirect = false;
int httpsPortNum = 0;

if (httpsEnabled)
{
    if (!File.Exists(certPath))
        throw new FileNotFoundException($"找不到 BAOZAIFAN_CERT 指定的证书文件（需为 PFX 格式）：{certPath}", certPath);
    if (!int.TryParse(httpsPort, out httpsPortNum) || httpsPortNum <= 0 || httpsPortNum > 65535)
        throw new InvalidOperationException("BAOZAIFAN_HTTPS_PORT 非法");
    builder.WebHost.ConfigureKestrel(k =>
    {
        k.ConfigureHttpsDefaults(h =>
            h.ServerCertificate = X509CertificateLoader.LoadPkcs12FromFile(certPath!, certPassword));
    });
    string listen = $"https://0.0.0.0:{httpsPortNum}";
    if (!string.IsNullOrWhiteSpace(httpPort))
    {
        if (!int.TryParse(httpPort, out int httpPortNum) || httpPortNum <= 0 || httpPortNum > 65535)
            throw new InvalidOperationException("BAOZAIFAN_HTTP_PORT 非法");
        listen += $";http://0.0.0.0:{httpPortNum}";
        httpsRedirect = true;
        builder.Services.Configure<HttpsRedirectionOptions>(o => o.HttpsPort = httpsPortNum);
    }
    builder.WebHost.UseUrls(listen);
}
else
{
    builder.WebHost.UseUrls(httpUrls);
}

// ---------------- HTTP 限流 ----------------
// 全局：每个 IP 每分钟最多 300 次请求；登录 / 注册：每个 IP 每分钟最多 10 次。
builder.Services.AddRateLimiter(options =>
{
    options.RejectionStatusCode = StatusCodes.Status429TooManyRequests;
    options.OnRejected = async (context, ct) =>
    {
        int retryAfter = 1;
        if (context.Lease.TryGetMetadata(MetadataName.RetryAfter, out var ra))
            retryAfter = Math.Max(1, (int)Math.Ceiling(ra.TotalSeconds));
        context.HttpContext.Response.StatusCode = StatusCodes.Status429TooManyRequests;
        context.HttpContext.Response.Headers.RetryAfter = retryAfter.ToString();
        context.HttpContext.Response.ContentType = "application/json; charset=utf-8";
        await context.HttpContext.Response.WriteAsync(
            JsonSerializer.Serialize(new { code = 429, message = $"请求过于频繁，请 {retryAfter} 秒后再试" }), ct);
    };
    options.GlobalLimiter = PartitionedRateLimiter.Create<HttpContext, string>(ctx =>
        RateLimitPartition.GetFixedWindowLimiter(ClientIp(ctx), _ => new FixedWindowRateLimiterOptions
        {
            PermitLimit = 300,
            Window = TimeSpan.FromMinutes(1),
            QueueLimit = 0,
        }));
    options.AddPolicy("auth", ctx =>
        RateLimitPartition.GetFixedWindowLimiter("auth:" + ClientIp(ctx), _ => new FixedWindowRateLimiterOptions
        {
            PermitLimit = 10,
            Window = TimeSpan.FromMinutes(1),
            QueueLimit = 0,
        }));
});

var app = builder.Build();

// 反代模式（Nginx/Caddy 后面）时信任 X-Forwarded-* 头，拿到真实客户端 IP / 协议
if (Environment.GetEnvironmentVariable("BAOZAIFAN_TRUST_PROXY") == "1")
{
    var fwd = new ForwardedHeadersOptions
    {
        ForwardedHeaders = ForwardedHeaders.XForwardedFor | ForwardedHeaders.XForwardedProto
    };
    fwd.KnownNetworks.Clear();
    fwd.KnownProxies.Clear();
    app.UseForwardedHeaders(fwd);
}
app.Use(async (ctx, next) =>
{
    ctx.Response.Headers["X-Content-Type-Options"] = "nosniff";
    ctx.Response.Headers["X-Frame-Options"] = "DENY";
    ctx.Response.Headers["Referrer-Policy"] = "no-referrer";
    await next();
});

Db.Init();
var hub = new WsHub();
var jsonOpts = new JsonSerializerOptions(JsonSerializerDefaults.Web);
if (httpsEnabled) app.UseHsts();
if (httpsRedirect) app.UseHttpsRedirection();
app.UseWebSockets();
app.UseRateLimiter();

UserRow? Auth(HttpContext ctx)
{
    string? token = GetBearer(ctx.Request);
    return token == null ? null : Db.FindUserByToken(token);
}

IResult Error(int status, string message) =>
    Results.Json(new { code = status, message }, statusCode: status);

app.MapGet("/api/health", () => Results.Ok(new { code = 0, message = "ok", time = Db.NowMs() }));

// ---------------- 认证 ----------------

app.MapPost("/api/auth/register", async (HttpContext ctx) =>
{
    var req = await ReadJson<RegisterRequest>(ctx);
    if (req == null) return Error(400, "请求体不是合法 JSON");

    // 家庭 / 小范围使用：设置 BAOZAIFAN_INVITE_CODE 后，注册必须带正确邀请码
    string requiredInvite = Environment.GetEnvironmentVariable("BAOZAIFAN_INVITE_CODE") ?? "";
    if (!string.IsNullOrEmpty(requiredInvite) && (req.InviteCode ?? "").Trim() != requiredInvite)
        return Error(403, "邀请码不正确，无法注册");

    string username = (req.Username ?? "").Trim();
    string password = req.Password ?? "";
    string nickname = string.IsNullOrWhiteSpace(req.Nickname) ? username : req.Nickname!.Trim();

    if (!Regex.IsMatch(username, "^[a-zA-Z0-9_]{3,32}$"))
        return Error(400, "用户名须为 3~32 位字母、数字或下划线");
    if (password.Length < 6 || password.Length > 128)
        return Error(400, "密码长度须为 6~128 位");
    if (nickname.Length > 32)
        return Error(400, "昵称不能超过 32 个字符");
    if (Db.FindUserByUsername(username) != null)
        return Error(409, "用户名已存在");

    var (hash, salt) = PasswordHasher.Hash(password);
    var user = Db.CreateUser(username, nickname, hash, salt);
    if (user == null) return Error(409, "用户名已存在");

    string token = Db.CreateSession(user.Id);
    return Results.Ok(new AuthResponse(token, ToDto(user)));
}).RequireRateLimiting("auth");

app.MapPost("/api/auth/login", async (HttpContext ctx) =>
{
    var req = await ReadJson<LoginRequest>(ctx);
    if (req == null) return Error(400, "请求体不是合法 JSON");

    string username = (req.Username ?? "").Trim();
    string password = req.Password ?? "";
    string lockKey = $"{ClientIp(ctx)}:{username.ToLowerInvariant()}";
    if (RateLimits.IsLoginLocked(lockKey, out int retryAfter))
        return Error(429, $"登录失败次数过多，请 {retryAfter} 秒后再试");

    var user = Db.FindUserByUsername(username);
    if (user == null || !PasswordHasher.Verify(password, user.PasswordHash, user.Salt))
    {
        RateLimits.RecordLoginFailure(lockKey);
        return Error(401, "用户名或密码错误");
    }
    if (user.Banned) return Error(403, "该账号已被封禁");
    RateLimits.ClearLoginFailures(lockKey);

    // 同一账号只允许一个客户端在线：踢掉之前的登录（旧客户端收到 session_kicked 后会退出到登录页）
    Db.DeleteUserSessions(user.Id);
    await hub.SendToUserAsync(user.Id, new { type = "session_kicked" });
    string token = Db.CreateSession(user.Id);
    return Results.Ok(new LoginResponse(token, ToDto(user)));
}).RequireRateLimiting("auth");

app.MapPost("/api/auth/logout", (HttpContext ctx) =>
{
    string? token = GetBearer(ctx.Request);
    if (token == null) return Error(401, "未登录");
    Db.DeleteSession(token);
    return Results.Ok(new { code = 0 });
});

app.MapGet("/api/me", (HttpContext ctx) =>
{
    var user = Auth(ctx);
    return user == null ? Error(401, "未登录或登录已过期") : Results.Ok(ToDto(user));
});

// 上传头像：请求体为图片二进制（PNG / JPEG / GIF / WebP，≤2MB），返回更新后的用户信息
app.MapPost("/api/me/avatar", async (HttpContext ctx) =>
{
    var user = Auth(ctx);
    if (user == null) return Error(401, "未登录或登录已过期");
    const int maxBytes = 2 * 1024 * 1024;
    if (ctx.Request.ContentLength is long len && len > maxBytes)
        return Error(400, "头像图片不能超过 2MB");
    byte[] bytes;
    using (var ms = new MemoryStream())
    {
        byte[] buf = new byte[8192];
        int n;
        while ((n = await ctx.Request.Body.ReadAsync(buf)) > 0)
        {
            ms.Write(buf, 0, n);
            if (ms.Length > maxBytes) return Error(400, "头像图片不能超过 2MB");
        }
        bytes = ms.ToArray();
    }
    if (bytes.Length == 0) return Error(400, "头像内容为空");
    string? mime = DetectImageMime(bytes);
    if (mime == null) return Error(400, "仅支持 PNG / JPEG / GIF / WebP 图片");
    long at = Db.SetAvatar(user.Id, mime, bytes);
    user.AvatarVersion = at;
    return Results.Ok(ToDto(user));
});

// 恢复默认头像
app.MapDelete("/api/me/avatar", (HttpContext ctx) =>
{
    var user = Auth(ctx);
    if (user == null) return Error(401, "未登录或登录已过期");
    Db.DeleteAvatar(user.Id);
    user.AvatarVersion = 0;
    return Results.Ok(ToDto(user));
});

// 获取用户头像（需要登录，无头像返回 404）
app.MapGet("/api/users/{id:long}/avatar", (HttpContext ctx, long id) =>
{
    if (Auth(ctx) == null) return Error(401, "未登录或登录已过期");
    var avatar = Db.GetAvatar(id);
    if (avatar == null) return Results.NotFound();
    ctx.Response.Headers.CacheControl = "public, max-age=86400";
    return Results.File(avatar.Value.Data, avatar.Value.Mime);
});

// 修改昵称
app.MapPost("/api/me/nickname", async (HttpContext ctx) =>
{
    var user = Auth(ctx);
    if (user == null) return Error(401, "未登录或登录已过期");
    var req = await ReadJson<UpdateNicknameRequest>(ctx);
    if (req == null) return Error(400, "请求体不是合法 JSON");
    string nickname = (req.Nickname ?? "").Trim();
    if (nickname.Length == 0) return Error(400, "昵称不能为空");
    if (nickname.Length > 32) return Error(400, "昵称不能超过 32 个字符");
    Db.UpdateNickname(user.Id, nickname);
    user.Nickname = nickname;
    return Results.Ok(ToDto(user));
});

// 修改煲仔饭号（唯一展示 / 搜索标识）
app.MapPost("/api/me/baozaifan-id", async (HttpContext ctx) =>
{
    var user = Auth(ctx);
    if (user == null) return Error(401, "未登录或登录已过期");
    var req = await ReadJson<UpdateBaozaifanIdRequest>(ctx);
    if (req == null) return Error(400, "请求体不是合法 JSON");
    string baozaifanId = (req.BaozaifanId ?? "").Trim();
    if (!Regex.IsMatch(baozaifanId, "^[a-zA-Z][a-zA-Z0-9_]{3,19}$"))
        return Error(400, "煲仔饭号须为 4~20 位字母、数字或下划线，且以字母开头");
    var owner = Db.FindUserByBaozaifanId(baozaifanId);
    if (owner != null && owner.Id != user.Id)
        return Error(409, "该煲仔饭号已被占用");
    if (owner == null || owner.Id == user.Id)
        Db.UpdateBaozaifanId(user.Id, baozaifanId);
    user.BaozaifanId = baozaifanId;
    return Results.Ok(ToDto(user));
});

// 修改密码：校验当前密码，成功后其它设备的登录态失效
app.MapPost("/api/me/password", async (HttpContext ctx) =>
{
    var user = Auth(ctx);
    if (user == null) return Error(401, "未登录或登录已过期");
    var req = await ReadJson<ChangePasswordRequest>(ctx);
    if (req == null) return Error(400, "请求体不是合法 JSON");
    string oldPassword = req.OldPassword ?? "";
    string newPassword = req.NewPassword ?? "";
    if (!PasswordHasher.Verify(oldPassword, user.PasswordHash, user.Salt))
        return Error(400, "当前密码不正确");
    if (newPassword.Length < 6 || newPassword.Length > 128)
        return Error(400, "新密码长度须为 6~128 位");
    if (newPassword == oldPassword)
        return Error(400, "新密码不能与当前密码相同");
    var (hash, salt) = PasswordHasher.Hash(newPassword);
    Db.UpdatePassword(user.Id, hash, salt);
    Db.DeleteOtherSessions(user.Id, GetBearer(ctx.Request)!);
    return Results.Ok(new { code = 0 });
});

// ---------------- 用户搜索 ----------------

app.MapGet("/api/users/search", (HttpContext ctx) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    string q = (ctx.Request.Query["q"].ToString() ?? "").Trim();
    if (q.Length == 0) return Results.Ok(Array.Empty<SearchUserDto>());
    return Results.Ok(Db.SearchUsers(me.Id, q));
});

// ---------------- 好友关系 ----------------

// 我的好友列表
app.MapGet("/api/friends", (HttpContext ctx) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    return Results.Ok(Db.GetFriends(me.Id));
});

// 我收到的待处理好友申请
app.MapGet("/api/friends/requests", (HttpContext ctx) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    return Results.Ok(Db.GetIncomingFriendRequests(me.Id));
});

// 发送好友申请（若对方已向我发过申请，则直接同意成为好友）
app.MapPost("/api/friends/requests", async (HttpContext ctx) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    var req = await ReadJson<SendFriendRequest>(ctx);
    if (req == null) return Error(400, "请求体不是合法 JSON");
    if (req.ToUserId <= 0) return Error(400, "目标用户非法");
    if (req.ToUserId == me.Id) return Error(400, "不能添加自己为好友");
    var target = Db.FindUserById(req.ToUserId);
    if (target == null) return Error(404, "用户不存在");
    if (Db.AreFriends(me.Id, target.Id)) return Error(409, "你们已经是好友了");
    string message = (req.Message ?? "").Trim();
    if (message.Length > 100) return Error(400, "验证消息不能超过 100 个字符");

    // 对方已经申请过我：我这边点"添加"等同于同意，直接成为好友
    var reverse = Db.FindPendingRequest(target.Id, me.Id);
    if (reverse != null)
    {
        Db.AcceptFriendRequest(reverse);
        await hub.SendToUserAsync(target.Id, new
        {
            type = "friend_accepted",
            data = new { user = ToDto(me) }
        });
        return Results.Ok(new { status = "accepted", friend = ToDto(target) });
    }
    if (Db.FindPendingRequest(me.Id, target.Id) != null)
        return Error(409, "已发送过好友申请，请等待对方同意");

    var fr = Db.CreateFriendRequest(me.Id, target.Id, message);
    await hub.SendToUserAsync(target.Id, new
    {
        type = "friend_request",
        data = new { id = fr.Id, from = ToDto(me), message = fr.Message, createdAt = fr.CreatedAt }
    });
    return Results.Ok(new { status = "pending", requestId = fr.Id });
});

// 同意好友申请
app.MapPost("/api/friends/requests/{id}/accept", async (HttpContext ctx, long id) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    var r = Db.FindRequestById(id);
    if (r == null || r.ToUserId != me.Id || r.Status != 0)
        return Error(404, "好友申请不存在或已处理");
    var requester = Db.FindUserById(r.FromUserId);
    if (requester == null) return Error(404, "好友申请不存在或已处理");

    Db.AcceptFriendRequest(r);
    await hub.SendToUserAsync(r.FromUserId, new
    {
        type = "friend_accepted",
        data = new { user = ToDto(me) }
    });
    return Results.Ok(new { code = 0, friend = ToDto(requester) });
});

// 拒绝好友申请
app.MapPost("/api/friends/requests/{id}/reject", (HttpContext ctx, long id) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    var r = Db.FindRequestById(id);
    if (r == null || r.ToUserId != me.Id || r.Status != 0)
        return Error(404, "好友申请不存在或已处理");
    Db.RejectFriendRequest(r.Id);
    return Results.Ok(new { code = 0 });
});

// 删除好友
app.MapDelete("/api/friends/{userId}", async (HttpContext ctx, long userId) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    if (userId <= 0) return Error(400, "用户非法");
    int removed = Db.DeleteFriend(me.Id, userId);
    if (removed == 0) return Error(404, "对方不是你的好友");
    await hub.SendToUserAsync(userId, new
    {
        type = "friend_removed",
        data = new { userId = me.Id }
    });
    return Results.Ok(new { code = 0 });
});

// ---------------- 会话与消息 ----------------

app.MapGet("/api/conversations", (HttpContext ctx) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    return Results.Ok(Db.GetConversations(me.Id));
});

// 通知当前用户的其它在线设备刷新会话列表
async Task NotifyConversationUpdated(long userId, long peerId) =>
    await hub.SendToUserAsync(userId, new
    {
        type = "conversation_updated",
        data = new { peerId }
    });

// 置顶 / 取消置顶会话
app.MapPost("/api/conversations/pin", async (HttpContext ctx) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    var req = await ReadJson<PinConversationRequest>(ctx);
    if (req == null) return Error(400, "请求体不是合法 JSON");
    if (req.PeerId <= 0) return Error(400, "peerId 非法");
    Db.SetPinned(me.Id, req.PeerId, req.Pinned);
    await NotifyConversationUpdated(me.Id, req.PeerId);
    return Results.Ok(new { code = 0 });
});

// 标为未读（仅当前用户自己的会话列表显示未读标记）
app.MapPost("/api/conversations/mark-unread", async (HttpContext ctx) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    var req = await ReadJson<MarkReadRequest>(ctx);
    if (req == null) return Error(400, "请求体不是合法 JSON");
    if (req.PeerId <= 0) return Error(400, "peerId 非法");
    Db.SetMarkedUnread(me.Id, req.PeerId);
    await NotifyConversationUpdated(me.Id, req.PeerId);
    return Results.Ok(new { code = 0 });
});

// 不显示该聊天：只从自己的会话列表隐藏，聊天记录仍保留；双方再发消息时会重新出现
app.MapPost("/api/conversations/hide", async (HttpContext ctx) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    var req = await ReadJson<MarkReadRequest>(ctx);
    if (req == null) return Error(400, "请求体不是合法 JSON");
    if (req.PeerId <= 0) return Error(400, "peerId 非法");
    Db.SetHidden(me.Id, req.PeerId, true);
    await NotifyConversationUpdated(me.Id, req.PeerId);
    return Results.Ok(new { code = 0 });
});

// 单聊会话免打扰：新消息不显示红点、不计入未读总数
app.MapPost("/api/conversations/mute", async (HttpContext ctx) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    var req = await ReadJson<MuteConversationRequest>(ctx);
    if (req == null) return Error(400, "请求体不是合法 JSON");
    if (req.PeerId <= 0) return Error(400, "peerId 非法");
    Db.SetMuted(me.Id, req.PeerId, req.Muted);
    await NotifyConversationUpdated(me.Id, req.PeerId);
    return Results.Ok(new { code = 0 });
});

app.MapGet("/api/messages", (HttpContext ctx) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    if (!long.TryParse(ctx.Request.Query["peerId"], out long peerId) || peerId <= 0)
        return Error(400, "peerId 非法");
    long beforeId = long.TryParse(ctx.Request.Query["beforeId"], out long b) ? b : 0;
    int limit = int.TryParse(ctx.Request.Query["limit"], out int l) ? l : 50;
    return Results.Ok(Db.GetMessages(me.Id, peerId, beforeId, limit));
});

// 发送单聊消息：支持文本 / 图片 / 文件，以及引用回复
app.MapPost("/api/messages", async (HttpContext ctx) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    var req = await ReadJson<SendMessageRequest>(ctx);
    if (req == null) return Error(400, "请求体不是合法 JSON");
    string kind = (req.Kind ?? "text").Trim().ToLowerInvariant();
    if (kind != "text" && kind != "image" && kind != "file" && kind != "voice" && kind != "location")
        return Error(400, "不支持的消息类型");
    string content = req.Content ?? "";
    long fileId = req.FileId ?? 0;
    int duration = 0;
    if (kind == "text")
    {
        if (string.IsNullOrWhiteSpace(content)) return Error(400, "消息内容不能为空");
        if (content.Length > 5000) return Error(400, "消息内容过长");
    }
    else if (kind == "location")
    {
        if (!IsValidLocationContent(content)) return Error(400, "位置信息格式不正确");
        fileId = 0;
        duration = 0;
    }
    else
    {
        content = "";
        if (fileId <= 0 || Db.GetFileMeta(fileId) == null) return Error(400, "文件不存在");
        if (kind == "voice")
        {
            duration = req.Duration ?? 0;
            if (duration < 1 || duration > 120) return Error(400, "语音时长非法");
        }
    }
    if (req.ToUserId <= 0) return Error(400, "接收人非法");
    if (req.ToUserId == me.Id) return Error(400, "不能给自己发消息");
    if (Db.FindUserById(req.ToUserId) == null) return Error(404, "接收人不存在");
    if (!Db.AreFriends(me.Id, req.ToUserId))
        return Error(403, "你们还不是好友，请先添加对方并等待对方同意");
    if (!RateLimits.TryAcquireSend(me.Id))
        return Error(429, "发送太频繁，请稍后再试");

    var msg = Db.InsertMessage(me.Id, req.ToUserId, content, kind, fileId, req.ReplyToId ?? 0, duration);
    // 新消息到来时，之前「不显示」的会话重新出现在列表里
    Db.SetHidden(me.Id, req.ToUserId, false);
    Db.SetHidden(req.ToUserId, me.Id, false);
    // 推给接收方和发送方的所有在线设备（发送方多端同步）
    await hub.BroadcastAsync(new[] { msg.ToUserId, msg.FromUserId },
        new { type = "message", data = msg });
    return Results.Ok(msg);
});

app.MapPost("/api/messages/read", async (HttpContext ctx) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    var req = await ReadJson<MarkReadRequest>(ctx);
    if (req == null || req.PeerId <= 0) return Error(400, "peerId 非法");
    int marked = Db.MarkRead(me.Id, req.PeerId);
    if (marked > 0)
    {
        await hub.SendToUserAsync(req.PeerId, new
        {
            type = "read",
            data = new { readerId = me.Id, peerId = req.PeerId }
        });
    }
    return Results.Ok(new { marked });
});

// 清空与某人的聊天记录（只对自己生效，不影响对方）
app.MapPost("/api/messages/clear", async (HttpContext ctx) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    var req = await ReadJson<ClearMessagesRequest>(ctx);
    if (req == null) return Error(400, "请求体不是合法 JSON");
    if (req.PeerId <= 0) return Error(400, "peerId 非法");
    long cleared = Db.ClearConversation(me.Id, req.PeerId);
    await hub.SendToUserAsync(me.Id, new
    {
        type = "history_cleared",
        data = new { peerId = req.PeerId }
    });
    return Results.Ok(new { code = 0, clearedThroughId = cleared });
});

// 撤回单聊消息：只能撤回自己发的、2 分钟内的消息
app.MapPost("/api/messages/{id:long}/recall", async (HttpContext ctx, long id) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    var meta = Db.GetMessageMeta(id);
    if (meta == null) return Error(404, "消息不存在");
    if (meta.Value.FromUserId != me.Id) return Error(403, "只能撤回自己发送的消息");
    if (meta.Value.Recalled) return Error(400, "消息已撤回");
    if (Db.NowMs() - meta.Value.CreatedAt > 2 * 60 * 1000)
        return Error(400, "发送超过 2 分钟的消息不能撤回");
    Db.MarkMessageRecalled(id);
    await hub.BroadcastAsync(new[] { meta.Value.FromUserId, meta.Value.ToUserId }, new
    {
        type = "message_recalled",
        data = new { id, fromUserId = meta.Value.FromUserId, toUserId = meta.Value.ToUserId }
    });
    return Results.Ok(new { code = 0 });
});

// 上传文件（请求体为二进制，文件名通过查询参数 name 传，≤20MB）；图片会按文件头识别类型
app.MapPost("/api/files", async (HttpContext ctx) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    const int maxBytes = 20 * 1024 * 1024;
    if (ctx.Request.ContentLength is long len && len > maxBytes)
        return Error(400, "文件不能超过 20MB");
    byte[] bytes;
    using (var ms = new MemoryStream())
    {
        byte[] buf = new byte[8192];
        int n;
        while ((n = await ctx.Request.Body.ReadAsync(buf)) > 0)
        {
            ms.Write(buf, 0, n);
            if (ms.Length > maxBytes) return Error(400, "文件不能超过 20MB");
        }
        bytes = ms.ToArray();
    }
    if (bytes.Length == 0) return Error(400, "文件内容为空");
    string rawName = ctx.Request.Query["name"].ToString();
    if (string.IsNullOrWhiteSpace(rawName)) rawName = "file";
    string name = new string(rawName.Select(ch =>
        char.IsControl(ch) || ch == '/' || ch == '\\' ? '_' : ch).ToArray()).Trim();
    if (name.Length == 0) name = "file";
    if (name.Length > 200) name = name[^200..];
    string mime = DetectImageMime(bytes) ?? "application/octet-stream";
    var f = Db.InsertFile(name, mime, bytes);
    return Results.Ok(new { id = f.Id, name = f.Name, size = f.Size, mime = f.Mime });
});

// 下载 / 预览文件（需要登录；图片内联显示，其它作为附件下载）
app.MapGet("/api/files/{id:long}", (HttpContext ctx, long id) =>
{
    if (Auth(ctx) == null) return Error(401, "未登录或登录已过期");
    var file = Db.GetFile(id);
    if (file == null) return Results.NotFound();
    ctx.Response.Headers.CacheControl = "public, max-age=86400";
    if (file.Value.Mime.StartsWith("image/"))
        return Results.File(file.Value.Data, file.Value.Mime);
    string encoded = Uri.EscapeDataString(file.Value.Name);
    ctx.Response.Headers.ContentDisposition = $"attachment; filename*=UTF-8''{encoded}";
    return Results.File(file.Value.Data, "application/octet-stream");
});

// ---------------- 群聊 ----------------

async Task NotifyGroupUpdated(long groupId)
{
    var ids = Db.GetGroupMemberIds(groupId);
    await hub.BroadcastAsync(ids, new { type = "conversation_updated", data = new { groupId } });
}

// 创建群聊：群名 + 好友列表（只能邀请自己的好友）
app.MapPost("/api/groups", async (HttpContext ctx) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    var req = await ReadJson<CreateGroupRequest>(ctx);
    if (req == null) return Error(400, "请求体不是合法 JSON");
    string name = (req.Name ?? "").Trim();
    if (name.Length == 0) name = "群聊";
    if (name.Length > 32) return Error(400, "群名称不能超过 32 个字符");
    var memberIds = (req.MemberIds ?? new List<long>())
        .Where(uid => uid > 0 && uid != me.Id).Distinct().ToList();
    if (memberIds.Count == 0) return Error(400, "请至少选择一位好友");
    foreach (long uid in memberIds)
    {
        if (Db.FindUserById(uid) == null) return Error(404, "好友不存在");
        if (!Db.AreFriends(me.Id, uid)) return Error(400, "只能邀请自己的好友入群");
    }
    var group = Db.CreateGroup(name, me.Id, memberIds);
    Db.InsertGroupMessage(group.Id, me.Id, $"创建了群聊「{name}」", "system");
    await NotifyGroupUpdated(group.Id);
    return Results.Ok(group);
});

// 我加入的群列表（转发 / 选群用）
app.MapGet("/api/groups", (HttpContext ctx) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    return Results.Ok(Db.GetGroupsOfUser(me.Id));
});

// 群资料 + 成员列表
app.MapGet("/api/groups/{id:long}", (HttpContext ctx, long id) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    var group = Db.GetGroup(id);
    if (group == null || !Db.IsGroupMember(id, me.Id)) return Error(404, "群聊不存在或你不在群中");
    return Results.Ok(new GroupDetailDto(group, Db.GetGroupMembers(id)));
});

// 邀请好友入群
app.MapPost("/api/groups/{id:long}/members", async (HttpContext ctx, long id) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    if (!Db.IsGroupMember(id, me.Id)) return Error(404, "群聊不存在或你不在群中");
    var req = await ReadJson<AddGroupMembersRequest>(ctx);
    if (req == null) return Error(400, "请求体不是合法 JSON");
    var candidates = (req.UserIds ?? new List<long>())
        .Where(uid => uid > 0 && uid != me.Id).Distinct().ToList();
    if (candidates.Count == 0) return Error(400, "请选择要邀请的好友");
    foreach (long uid in candidates)
    {
        if (Db.FindUserById(uid) == null) return Error(404, "好友不存在");
        if (!Db.AreFriends(me.Id, uid)) return Error(400, "只能邀请自己的好友入群");
    }
    var added = Db.AddGroupMembers(id, candidates);
    if (added.Count == 0) return Error(400, "这些好友已经在群里了");
    var names = added.Select(uid => Db.FindUserById(uid)?.Nickname ?? "").Where(n => n.Length > 0).ToList();
    var msg = Db.InsertGroupMessage(id, me.Id, $"邀请 {string.Join("、", names)} 加入了群聊", "system");
    var ids = Db.GetGroupMemberIds(id);
    await hub.BroadcastAsync(ids, new { type = "group_message", data = msg });
    await NotifyGroupUpdated(id);
    return Results.Ok(Db.GetGroup(id));
});

// 移除群成员（群主）或退出群聊（自己）
app.MapDelete("/api/groups/{id:long}/members/{userId:long}", async (HttpContext ctx, long id, long userId) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    var group = Db.GetGroup(id);
    if (group == null || !Db.IsGroupMember(id, me.Id)) return Error(404, "群聊不存在或你不在群中");
    if (userId != me.Id && group.OwnerId != me.Id)
        return Error(403, "只有群主可以移除成员");
    if (!Db.IsGroupMember(id, userId)) return Error(404, "该成员不在群里");
    var target = Db.FindUserById(userId);
    string targetName = target?.Nickname ?? "成员";
    string content = userId == me.Id ? $"{targetName} 退出了群聊" : $"将 {targetName} 移出了群聊";
    Db.RemoveGroupMember(id, userId);
    var remaining = Db.GetGroupMemberIds(id);
    if (remaining.Count == 0)
    {
        Db.DeleteGroup(id);
        await hub.SendToUserAsync(userId, new { type = "conversation_updated", data = new { groupId = id } });
        return Results.Ok(new { code = 0 });
    }
    // 群主退群时，把群主转给最早加入的成员
    if (group.OwnerId == userId)
        Db.UpdateGroupOwner(id, Db.GetGroupMembers(id).First().Id);
    var msg = Db.InsertGroupMessage(id, me.Id, content, "system");
    var ids = Db.GetGroupMemberIds(id);
    await hub.BroadcastAsync(ids, new { type = "group_message", data = msg });
    await NotifyGroupUpdated(id);
    if (userId != me.Id)
        await hub.SendToUserAsync(userId, new { type = "conversation_updated", data = new { groupId = id } });
    return Results.Ok(new { code = 0 });
});

// 修改群名称（仅群主）
app.MapPost("/api/groups/{id:long}/name", async (HttpContext ctx, long id) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    var group = Db.GetGroup(id);
    if (group == null || !Db.IsGroupMember(id, me.Id)) return Error(404, "群聊不存在或你不在群中");
    if (group.OwnerId != me.Id) return Error(403, "只有群主可以修改群名称");
    var req = await ReadJson<RenameGroupRequest>(ctx);
    if (req == null) return Error(400, "请求体不是合法 JSON");
    string name = (req.Name ?? "").Trim();
    if (name.Length == 0) return Error(400, "群名称不能为空");
    if (name.Length > 32) return Error(400, "群名称不能超过 32 个字符");
    Db.UpdateGroupName(id, name);
    await NotifyGroupUpdated(id);
    return Results.Ok(Db.GetGroup(id));
});

// 上传群头像（仅群主，≤2MB 图片）
app.MapPost("/api/groups/{id:long}/avatar", async (HttpContext ctx, long id) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    var group = Db.GetGroup(id);
    if (group == null || !Db.IsGroupMember(id, me.Id)) return Error(404, "群聊不存在或你不在群中");
    if (group.OwnerId != me.Id) return Error(403, "只有群主可以修改群头像");
    const int maxBytes = 2 * 1024 * 1024;
    if (ctx.Request.ContentLength is long len && len > maxBytes)
        return Error(400, "头像图片不能超过 2MB");
    byte[] bytes;
    using (var ms = new MemoryStream())
    {
        byte[] buf = new byte[8192];
        int n;
        while ((n = await ctx.Request.Body.ReadAsync(buf)) > 0)
        {
            ms.Write(buf, 0, n);
            if (ms.Length > maxBytes) return Error(400, "头像图片不能超过 2MB");
        }
        bytes = ms.ToArray();
    }
    if (bytes.Length == 0) return Error(400, "头像内容为空");
    string? mime = DetectImageMime(bytes);
    if (mime == null) return Error(400, "仅支持 PNG / JPEG / GIF / WebP 图片");
    Db.SetGroupAvatar(id, mime, bytes);
    await NotifyGroupUpdated(id);
    return Results.Ok(Db.GetGroup(id));
});

// 恢复默认群头像（仅群主）
app.MapDelete("/api/groups/{id:long}/avatar", async (HttpContext ctx, long id) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    var group = Db.GetGroup(id);
    if (group == null || !Db.IsGroupMember(id, me.Id)) return Error(404, "群聊不存在或你不在群中");
    if (group.OwnerId != me.Id) return Error(403, "只有群主可以修改群头像");
    Db.DeleteGroupAvatar(id);
    await NotifyGroupUpdated(id);
    return Results.Ok(Db.GetGroup(id));
});

// 获取群头像（需要登录，无头像返回 404）
app.MapGet("/api/groups/{id:long}/avatar", (HttpContext ctx, long id) =>
{
    if (Auth(ctx) == null) return Error(401, "未登录或登录已过期");
    var avatar = Db.GetGroupAvatar(id);
    if (avatar == null) return Results.NotFound();
    ctx.Response.Headers.CacheControl = "public, max-age=86400";
    return Results.File(avatar.Value.Data, avatar.Value.Mime);
});

// 转让群主
app.MapPost("/api/groups/{id:long}/transfer", async (HttpContext ctx, long id) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    var group = Db.GetGroup(id);
    if (group == null || !Db.IsGroupMember(id, me.Id)) return Error(404, "群聊不存在或你不在群中");
    if (group.OwnerId != me.Id) return Error(403, "只有群主可以转让群主");
    var req = await ReadJson<TransferGroupRequest>(ctx);
    if (req == null) return Error(400, "请求体不是合法 JSON");
    if (req.UserId == me.Id) return Error(400, "不能转让给自己");
    if (!Db.IsGroupMember(id, req.UserId)) return Error(404, "对方不在群里");
    var target = Db.FindUserById(req.UserId);
    Db.UpdateGroupOwner(id, req.UserId);
    string targetName = target?.Nickname ?? "新群主";
    var msg = Db.InsertGroupMessage(id, me.Id, $"将群主转让给 {targetName}", "system");
    var ids = Db.GetGroupMemberIds(id);
    await hub.BroadcastAsync(ids, new { type = "group_message", data = msg });
    await NotifyGroupUpdated(id);
    return Results.Ok(Db.GetGroup(id));
});

// 解散群聊（仅群主）
app.MapDelete("/api/groups/{id:long}", async (HttpContext ctx, long id) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    var group = Db.GetGroup(id);
    if (group == null || !Db.IsGroupMember(id, me.Id)) return Error(404, "群聊不存在或你不在群中");
    if (group.OwnerId != me.Id) return Error(403, "只有群主可以解散群聊");
    var ids = Db.GetGroupMemberIds(id);
    Db.DeleteGroup(id);
    await hub.BroadcastAsync(ids, new { type = "conversation_updated", data = new { groupId = id } });
    return Results.Ok(new { code = 0 });
});

// 修改群公告（仅群主）
app.MapPost("/api/groups/{id:long}/notice", async (HttpContext ctx, long id) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    var group = Db.GetGroup(id);
    if (group == null || !Db.IsGroupMember(id, me.Id)) return Error(404, "群聊不存在或你不在群中");
    if (group.OwnerId != me.Id) return Error(403, "只有群主可以修改群公告");
    var req = await ReadJson<GroupNoticeRequest>(ctx);
    if (req == null) return Error(400, "请求体不是合法 JSON");
    string notice = (req.Notice ?? "").Trim();
    if (notice.Length > 500) return Error(400, "群公告不能超过 500 个字符");
    Db.UpdateGroupNotice(id, notice);
    await NotifyGroupUpdated(id);
    return Results.Ok(Db.GetGroup(id));
});

// 群历史消息
app.MapGet("/api/groups/{id:long}/messages", (HttpContext ctx, long id) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    if (!Db.IsGroupMember(id, me.Id)) return Error(404, "群聊不存在或你不在群中");
    long beforeId = long.TryParse(ctx.Request.Query["beforeId"], out long b) ? b : 0;
    int limit = int.TryParse(ctx.Request.Query["limit"], out int l) ? l : 50;
    return Results.Ok(Db.GetGroupMessages(me.Id, id, beforeId, limit));
});

// 发群消息：支持文本 / 图片 / 文件，以及引用回复
app.MapPost("/api/groups/{id:long}/messages", async (HttpContext ctx, long id) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    if (!Db.IsGroupMember(id, me.Id)) return Error(404, "群聊不存在或你不在群中");
    var req = await ReadJson<SendGroupMessageRequest>(ctx);
    if (req == null) return Error(400, "请求体不是合法 JSON");
    string kind = (req.Kind ?? "text").Trim().ToLowerInvariant();
    if (kind != "text" && kind != "image" && kind != "file" && kind != "voice" && kind != "location")
        return Error(400, "不支持的消息类型");
    string content = req.Content ?? "";
    long fileId = req.FileId ?? 0;
    int duration = 0;
    if (kind == "text")
    {
        if (string.IsNullOrWhiteSpace(content)) return Error(400, "消息内容不能为空");
        if (content.Length > 5000) return Error(400, "消息内容过长");
    }
    else if (kind == "location")
    {
        if (!IsValidLocationContent(content)) return Error(400, "位置信息格式不正确");
        fileId = 0;
        duration = 0;
    }
    else
    {
        content = "";
        if (fileId <= 0 || Db.GetFileMeta(fileId) == null) return Error(400, "文件不存在");
        if (kind == "voice")
        {
            duration = req.Duration ?? 0;
            if (duration < 1 || duration > 120) return Error(400, "语音时长非法");
        }
    }
    if (!RateLimits.TryAcquireSend(me.Id)) return Error(429, "发送太频繁，请稍后再试");
    var msg = Db.InsertGroupMessage(id, me.Id, content, kind, fileId, req.ReplyToId ?? 0, duration);
    var ids = Db.GetGroupMemberIds(id);
    await hub.BroadcastAsync(ids, new { type = "group_message", data = msg });
    return Results.Ok(msg);
});

// 撤回群消息：只能撤回自己发的、2 分钟内的消息
app.MapPost("/api/groups/{id:long}/messages/{mid:long}/recall", async (HttpContext ctx, long id, long mid) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    if (!Db.IsGroupMember(id, me.Id)) return Error(404, "群聊不存在或你不在群中");
    var meta = Db.GetGroupMessageMeta(mid);
    if (meta == null || meta.Value.GroupId != id) return Error(404, "消息不存在");
    if (meta.Value.FromUserId != me.Id) return Error(403, "只能撤回自己发送的消息");
    if (meta.Value.Recalled) return Error(400, "消息已撤回");
    if (Db.NowMs() - meta.Value.CreatedAt > 2 * 60 * 1000)
        return Error(400, "发送超过 2 分钟的消息不能撤回");
    Db.MarkGroupMessageRecalled(mid);
    var ids = Db.GetGroupMemberIds(id);
    await hub.BroadcastAsync(ids, new
    {
        type = "group_message_recalled",
        data = new { id = mid, groupId = id }
    });
    return Results.Ok(new { code = 0 });
});

// 群消息标为已读
app.MapPost("/api/groups/{id:long}/read", (HttpContext ctx, long id) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    if (!Db.IsGroupMember(id, me.Id)) return Error(404, "群聊不存在或你不在群中");
    Db.MarkGroupRead(id, me.Id);
    return Results.Ok(new { code = 0 });
});

// 清空群聊天记录（只对自己生效）
app.MapPost("/api/groups/{id:long}/clear", async (HttpContext ctx, long id) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    if (!Db.IsGroupMember(id, me.Id)) return Error(404, "群聊不存在或你不在群中");
    long cleared = Db.ClearGroupConversation(id, me.Id);
    await hub.SendToUserAsync(me.Id, new { type = "group_history_cleared", data = new { groupId = id } });
    return Results.Ok(new { code = 0, clearedThroughId = cleared });
});

// 群会话置顶
app.MapPost("/api/groups/{id:long}/pin", async (HttpContext ctx, long id) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    if (!Db.IsGroupMember(id, me.Id)) return Error(404, "群聊不存在或你不在群中");
    var req = await ReadJson<PinGroupRequest>(ctx);
    if (req == null) return Error(400, "请求体不是合法 JSON");
    Db.SetGroupPinned(id, me.Id, req.Pinned);
    await hub.SendToUserAsync(me.Id, new { type = "conversation_updated", data = new { groupId = id } });
    return Results.Ok(new { code = 0 });
});

// 群会话标为未读
app.MapPost("/api/groups/{id:long}/mark-unread", async (HttpContext ctx, long id) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    if (!Db.IsGroupMember(id, me.Id)) return Error(404, "群聊不存在或你不在群中");
    Db.SetGroupMarkedUnread(id, me.Id);
    await hub.SendToUserAsync(me.Id, new { type = "conversation_updated", data = new { groupId = id } });
    return Results.Ok(new { code = 0 });
});

// 不显示该群聊（记录保留，有新消息时恢复）
app.MapPost("/api/groups/{id:long}/hide", async (HttpContext ctx, long id) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    if (!Db.IsGroupMember(id, me.Id)) return Error(404, "群聊不存在或你不在群中");
    Db.SetGroupHidden(id, me.Id, true);
    await hub.SendToUserAsync(me.Id, new { type = "conversation_updated", data = new { groupId = id } });
    return Results.Ok(new { code = 0 });
});

// 群会话免打扰
app.MapPost("/api/groups/{id:long}/mute", async (HttpContext ctx, long id) =>
{
    var me = Auth(ctx);
    if (me == null) return Error(401, "未登录或登录已过期");
    if (!Db.IsGroupMember(id, me.Id)) return Error(404, "群聊不存在或你不在群中");
    var req = await ReadJson<MuteGroupRequest>(ctx);
    if (req == null) return Error(400, "请求体不是合法 JSON");
    Db.SetGroupMuted(id, me.Id, req.Muted);
    await hub.SendToUserAsync(me.Id, new { type = "conversation_updated", data = new { groupId = id } });
    return Results.Ok(new { code = 0 });
});

// ---------------- 管理后台（/admin 页面 + /api/admin/* 接口） ----------------

string adminPassword = Environment.GetEnvironmentVariable("BAOZAIFAN_ADMIN_PASSWORD") ?? "";
if (string.IsNullOrWhiteSpace(adminPassword)) adminPassword = "admin123";
string? adminToken = null;

bool IsAdmin(HttpContext ctx) => adminToken != null && GetBearer(ctx.Request) == adminToken;

app.MapGet("/admin", () => Results.Content(AdminPage.Html, "text/html; charset=utf-8"));

app.MapPost("/api/admin/login", async (HttpContext ctx) =>
{
    var req = await ReadJson<AdminLoginRequest>(ctx);
    if (req == null) return Error(400, "请求体不是合法 JSON");
    string lockKey = "admin:" + ClientIp(ctx);
    if (RateLimits.IsLoginLocked(lockKey, out int retryAfter))
        return Error(429, $"尝试次数过多，请 {retryAfter} 秒后再试");
    if ((req.Password ?? "") != adminPassword)
    {
        RateLimits.RecordLoginFailure(lockKey);
        return Error(401, "管理员密码错误");
    }
    RateLimits.ClearLoginFailures(lockKey);
    adminToken = Convert.ToHexString(RandomNumberGenerator.GetBytes(32)).ToLowerInvariant();
    return Results.Ok(new { token = adminToken });
});

app.MapGet("/api/admin/stats", (HttpContext ctx) =>
{
    if (!IsAdmin(ctx)) return Error(401, "未登录或登录已过期");
    var stats = Db.GetAdminStats();
    return Results.Ok(stats with { OnlineUsers = hub.OnlineUserCount });
});

app.MapGet("/api/admin/users", (HttpContext ctx) =>
{
    if (!IsAdmin(ctx)) return Error(401, "未登录或登录已过期");
    string q = ctx.Request.Query["q"].ToString();
    int limit = int.TryParse(ctx.Request.Query["limit"], out int l) ? Math.Clamp(l, 1, 200) : 50;
    int offset = int.TryParse(ctx.Request.Query["offset"], out int o) ? Math.Max(o, 0) : 0;
    var list = Db.ListAdminUsers(q, limit, offset)
        .Select(u => u with { Online = hub.IsOnline(u.Id) })
        .ToList();
    return Results.Ok(list);
});

app.MapPost("/api/admin/users/{id:long}/ban", async (HttpContext ctx, long id) =>
{
    if (!IsAdmin(ctx)) return Error(401, "未登录或登录已过期");
    var target = Db.FindUserById(id);
    if (target == null) return Error(404, "用户不存在");
    var req = await ReadJson<AdminBanRequest>(ctx);
    if (req == null) return Error(400, "请求体不是合法 JSON");
    Db.SetUserBanned(id, req.Banned);
    if (req.Banned)
    {
        Db.DeleteUserSessions(id);
        await hub.SendToUserAsync(id, new { type = "session_kicked" });
    }
    return Results.Ok(new { code = 0, banned = req.Banned });
});

// ---------------- WebSocket 实时推送 ----------------

app.Map("/ws", async (HttpContext ctx) =>
{
    if (!ctx.WebSockets.IsWebSocketRequest)
    {
        ctx.Response.StatusCode = 400;
        return;
    }
    string token = ctx.Request.Query["token"].ToString();
    if (string.IsNullOrEmpty(token))
    {
        string header = ctx.Request.Headers.Authorization.ToString();
        if (header.StartsWith("Bearer ", StringComparison.OrdinalIgnoreCase))
            token = header["Bearer ".Length..].Trim();
    }
    var user = Db.FindUserByToken(token);
    if (user == null)
    {
        ctx.Response.StatusCode = 401;
        return;
    }

    using var ws = await ctx.WebSockets.AcceptWebSocketAsync();
    var client = new WsClient { Socket = ws, UserId = user.Id };
    hub.Add(client);
    await client.SendTextAsync(JsonSerializer.Serialize(new
    {
        type = "hello",
        data = new { userId = user.Id, online = true }
    }, jsonOpts));

    var buffer = new byte[4096];
    var sb = new StringBuilder();
    try
    {
        while (ws.State == WebSocketState.Open)
        {
            var result = await ws.ReceiveAsync(buffer, CancellationToken.None);
            if (result.MessageType == WebSocketMessageType.Close)
                break;
            sb.Append(Encoding.UTF8.GetString(buffer, 0, result.Count));
            if (sb.Length > 2 * 1024 * 1024)
                break;  // 防止超大帧占用内存
            if (!result.EndOfMessage)
                continue;
            string text = sb.ToString();
            sb.Clear();
            try
            {
                using var doc = JsonDocument.Parse(text);
                string type = doc.RootElement.TryGetProperty("type", out var t) ? (t.GetString() ?? "") : "";
                if (type == "ping")
                {
                    await client.SendTextAsync("{\"type\":\"pong\"}");
                }
                else if (type.StartsWith("call_") &&
                         doc.RootElement.TryGetProperty("data", out var cdata) &&
                         cdata.ValueKind == JsonValueKind.Object &&
                         cdata.TryGetProperty("toUserId", out var toEl) &&
                         toEl.TryGetInt64(out long toUserId))
                {
                    // 通话信令 / 音视频帧：原样转发给对端用户的所有在线连接
                    if (toUserId > 0 && toUserId != user.Id)
                        await hub.SendRawToUserAsync(toUserId, text);
                }
            }
            catch (JsonException)
            {
                // 忽略无法解析的客户端帧
            }
        }
    }
    catch (WebSocketException)
    {
        // 连接异常断开，按正常下线清理
    }
    finally
    {
        hub.Remove(client);
    }
});

string listenDesc = httpsEnabled
    ? $"https://0.0.0.0:{httpsPortNum}" + (httpsRedirect ? $"（HTTP :{httpPort} 重定向到 HTTPS）" : "")
    : httpUrls;
Console.WriteLine($"[server] Baozaifan server listening on {listenDesc}");
if (string.IsNullOrEmpty(Environment.GetEnvironmentVariable("BAOZAIFAN_ADMIN_PASSWORD")))
    Console.WriteLine("[server] 警告：未设置 BAOZAIFAN_ADMIN_PASSWORD，管理后台使用默认密码 admin123；公网部署请务必设置！");
if (!httpsEnabled && Environment.GetEnvironmentVariable("BAOZAIFAN_TRUST_PROXY") != "1")
    Console.WriteLine("[server] 提示：当前为明文 HTTP；公网部署请配置 BAOZAIFAN_CERT（HTTPS）或放在 Nginx/Caddy HTTPS 反代后面");
Console.WriteLine(httpsEnabled
    ? "[server] TLS enabled, messages encrypted at rest (AES-256-GCM)"
    : "[server] TLS disabled (dev mode, set BAOZAIFAN_CERT to enable HTTPS); messages encrypted at rest (AES-256-GCM)");
app.Run();

// ---------------- 辅助函数 ----------------

static string ClientIp(HttpContext ctx) =>
    ctx.Connection.RemoteIpAddress?.ToString() ?? "unknown";

static async Task<T?> ReadJson<T>(HttpContext ctx) where T : class
{
    try
    {
        return await ctx.Request.ReadFromJsonAsync<T>();
    }
    catch (JsonException)
    {
        return null;
    }
    catch (InvalidOperationException)
    {
        return null;
    }
}

static string? GetBearer(HttpRequest req)
{
    string h = req.Headers.Authorization.ToString();
    const string prefix = "Bearer ";
    if (h.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
        return h[prefix.Length..].Trim();
    return null;
}

static UserDto ToDto(UserRow u) => new(u.Id, u.Username, u.Nickname, u.AvatarVersion, u.BaozaifanId);

static bool IsValidLocationContent(string content)
{
    if (string.IsNullOrWhiteSpace(content) || content.Length > 1000) return false;
    try
    {
        using var doc = JsonDocument.Parse(content);
        var root = doc.RootElement;
        if (root.ValueKind != JsonValueKind.Object) return false;
        if (!root.TryGetProperty("lat", out var latEl) || latEl.ValueKind != JsonValueKind.Number
            || !latEl.TryGetDouble(out double lat)) return false;
        if (!root.TryGetProperty("lng", out var lngEl) || lngEl.ValueKind != JsonValueKind.Number
            || !lngEl.TryGetDouble(out double lng)) return false;
        if (lat < -90 || lat > 90 || lng < -180 || lng > 180) return false;
        if (root.TryGetProperty("name", out var n) && n.ValueKind == JsonValueKind.String
            && (n.GetString()?.Length ?? 0) > 100) return false;
        if (root.TryGetProperty("address", out var a) && a.ValueKind == JsonValueKind.String
            && (a.GetString()?.Length ?? 0) > 300) return false;
        return true;
    }
    catch (JsonException)
    {
        return false;
    }
    catch (InvalidOperationException)
    {
        return false;
    }
}

static string? DetectImageMime(byte[] b)
{
    if (b.Length >= 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47
        && b[4] == 0x0D && b[5] == 0x0A && b[6] == 0x1A && b[7] == 0x0A)
        return "image/png";
    if (b.Length >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF)
        return "image/jpeg";
    if (b.Length >= 6 && b[0] == (byte)'G' && b[1] == (byte)'I' && b[2] == (byte)'F' && b[3] == (byte)'8')
        return "image/gif";
    if (b.Length >= 12 && b[0] == (byte)'R' && b[1] == (byte)'I' && b[2] == (byte)'F' && b[3] == (byte)'F'
        && b[8] == (byte)'W' && b[9] == (byte)'E' && b[10] == (byte)'B' && b[11] == (byte)'P')
        return "image/webp";
    return null;
}
