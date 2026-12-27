# 煲仔饭服务端（C# 测试版）

基于 .NET 11 + ASP.NET Core Minimal API + SQLite 的即时通讯服务端。
功能：注册 / 登录 / 搜索用户 / 好友申请与同意 / 单聊文本消息 / 会话列表 / 未读数 / 已读 / WebSocket 实时推送 / 好友语音视频通话（WebSocket 中继），
以及 HTTPS、限流、消息加密等生产化基础。

## 运行

```shell
cd my/server
dotnet run
```

默认监听 `http://0.0.0.0:5000`，数据库文件在 `bin/Debug/net11.0/data/chat.db`（首次启动自动创建）。

可用环境变量：

| 变量 | 说明 | 默认值 |
| --- | --- | --- |
| `BAOZAIFAN_URLS` | 监听地址（未配置 HTTPS 时生效） | `http://0.0.0.0:5000` |
| `BAOZAIFAN_DB` | SQLite 数据库文件路径 | 程序目录下 `data/chat.db` |
| `BAOZAIFAN_CERT` | PFX 证书路径；设置后启用 HTTPS（仅监听 HTTPS） | 不启用 |
| `BAOZAIFAN_CERT_PASSWORD` | PFX 证书口令 | 空 |
| `BAOZAIFAN_HTTPS_PORT` | HTTPS 监听端口 | `5443` |
| `BAOZAIFAN_HTTP_PORT` | 设置后额外监听该 HTTP 端口，并 307 重定向到 HTTPS | 不监听 |
| `BAOZAIFAN_MSG_KEY` | 消息加密密钥（Base64 编码的 32 字节） | 自动生成/读取数据库同目录 `msg.key` |

## HTTPS

本地自签证书示例（生产环境请换成正式证书）：

```shell
dotnet dev-certs https -ep data/cert.pfx -p changeit
BAOZAIFAN_CERT=data/cert.pfx BAOZAIFAN_CERT_PASSWORD=changeit BAOZAIFAN_HTTPS_PORT=5443 dotnet run
# 可选：同时监听 80/5000 并重定向到 HTTPS
BAOZAIFAN_CERT=data/cert.pfx BAOZAIFAN_CERT_PASSWORD=changeit BAOZAIFAN_HTTP_PORT=5000 dotnet run
```

客户端（Flutter）登录页填 `https://<主机>:5443` 即可。自签证书需要设备信任（Android 真机需安装并信任该证书），
否则客户端会报证书校验失败。

## 接口

除 `/api/health`、注册 / 登录、`GET /api/users/{id}/avatar`、`GET /api/files/{id}`、`GET /api/groups/{id}/avatar` 外，请求头需带 `Authorization: Bearer <token>`。

| 方法 | 路径 | 说明 |
| --- | --- | --- |
| GET | `/api/health` | 健康检查 |
| POST | `/api/auth/register` | `{username, password, nickname}` → `{token, user}` |
| POST | `/api/auth/login` | `{username, password}` → `{token, user}` |
| POST | `/api/auth/logout` | 注销当前 token |
| GET | `/api/me` | 当前用户信息 |
| POST | `/api/me/nickname` | `{nickname}` 修改名字（昵称，1~32 个字符） |
| POST | `/api/me/baozaifan-id` | `{baozaifanId}` 修改煲仔饭号（4~20 位字母/数字/下划线，以字母开头，全局唯一） |
| POST | `/api/me/password` | `{oldPassword, newPassword}` 修改密码；成功后其它设备的登录失效 |
| POST | `/api/me/avatar` | 上传头像：请求体为图片二进制（PNG / JPEG / GIF / WebP，≤2MB），返回更新后的用户信息 |
| DELETE | `/api/me/avatar` | 恢复默认头像 |
| GET | `/api/users/{id}/avatar` | 获取用户头像图片（公开；无头像返回 404） |
| GET | `/api/users/search?q=` | 按煲仔饭号精确搜索用户（名字可重名，不能用来搜索），返回 `relation`（self / none / outgoing / incoming / friend） |
| GET | `/api/friends` | 我的好友列表 |
| GET | `/api/friends/requests` | 我收到的待处理好友申请 |
| POST | `/api/friends/requests` | `{toUserId, message?}` 发送好友申请；若对方已申请过我则直接成为好友（返回 `status: accepted`） |
| POST | `/api/friends/requests/{id}/accept` | 同意好友申请 |
| POST | `/api/friends/requests/{id}/reject` | 拒绝好友申请 |
| DELETE | `/api/friends/{userId}` | 删除好友（双向） |
| GET | `/api/conversations` | 会话列表（最后一条消息 + 未读数 + 是否置顶；置顶排前面） |
| POST | `/api/conversations/pin` | `{peerId, pinned}` 置顶 / 取消置顶会话 |
| POST | `/api/conversations/mark-unread` | `{peerId}` 把会话标为未读 |
| POST | `/api/conversations/hide` | `{peerId}` 不显示该聊天（记录仍保留，有新消息时自动恢复显示） |
| POST | `/api/conversations/mute` | `{peerId, muted}` 单聊会话消息免打扰 |
| POST | `/api/groups` | `{name, memberIds}` 创建群聊（只能邀请自己的好友，默认群名「群聊」） |
| GET | `/api/groups` | 我加入的群列表 |
| POST | `/api/groups/{id}/name` | `{name}` 修改群名称（仅群主） |
| POST | `/api/groups/{id}/avatar` | 上传群头像（仅群主，≤2MB 图片） |
| DELETE | `/api/groups/{id}/avatar` | 恢复默认群头像（仅群主） |
| GET | `/api/groups/{id}/avatar` | 获取群头像（公开；无头像返回 404） |
| POST | `/api/groups/{id}/transfer` | `{userId}` 转让群主（仅群主） |
| DELETE | `/api/groups/{id}` | 解散群聊（仅群主） |
| GET | `/api/groups/{id}` | 群资料 + 成员列表 |
| POST | `/api/groups/{id}/members` | `{userIds}` 邀请好友入群 |
| DELETE | `/api/groups/{id}/members/{userId}` | 移除成员（群主）或退出群聊（自己；群主退出自动转让给最早加入的成员） |
| POST | `/api/groups/{id}/notice` | `{notice}` 修改群公告（仅群主，≤500 字） |
| GET | `/api/groups/{id}/messages` | 群历史消息（`beforeId` / `limit`） |
| POST | `/api/groups/{id}/messages` | `{content, kind?, fileId?, replyToId?}` 发群消息（kind：text / image / file） |
| POST | `/api/groups/{id}/messages/{mid}/recall` | 撤回自己发的群消息（2 分钟内） |
| POST | `/api/groups/{id}/read` | 群消息标为已读 |
| POST | `/api/groups/{id}/clear` | 清空群聊天记录（只对自己生效） |
| POST | `/api/groups/{id}/pin` | `{pinned}` 置顶 / 取消置顶群会话 |
| POST | `/api/groups/{id}/mark-unread` | 群会话标为未读 |
| POST | `/api/groups/{id}/hide` | 不显示该群聊（记录保留，有新消息时恢复） |
| POST | `/api/groups/{id}/mute` | `{muted}` 群会话消息免打扰 |
| GET | `/api/messages?peerId=&beforeId=&limit=` | 与某人的历史消息（升序） |
| POST | `/api/messages` | `{toUserId, content, kind?, fileId?, replyToId?}` 发送消息（kind：text / image / file；仅好友可发） |
| POST | `/api/messages/{id}/recall` | 撤回自己发的单聊消息（2 分钟内） |
| POST | `/api/files?name=` | 上传文件（请求体为二进制，≤20MB），返回 `{id, name, size, mime}`（图片按文件头识别） |
| GET | `/api/files/{id}` | 下载 / 预览文件（公开；图片内联显示，其它作为附件下载） |
| POST | `/api/messages/read` | `{peerId}` 标记与某人的消息已读 |
| POST | `/api/messages/clear` | `{peerId}` 清空与某人的聊天记录（只对自己生效，不影响对方） |
| WS | `/ws?token=` | 实时推送：`message` / `group_message` / `message_recalled` / `group_message_recalled` / `read` / `history_cleared` / `group_history_cleared` / `conversation_updated` / `friend_request` / `friend_accepted` / `friend_removed` / `hello` / `pong`；`call_*`（`call_invite` / `call_accept` / `call_reject` / `call_busy` / `call_hangup` / `call_frame`）为客户端之间的语音视频通话信令与媒体帧，按 `data.toUserId` 原样转发给对端 |

测试账号示例（注册即可）：

```shell
curl -X POST http://127.0.0.1:5000/api/auth/register -H "Content-Type: application/json" ^
  -d "{\"username\":\"alice\",\"password\":\"123456\",\"nickname\":\"Alice\"}"
```

## 安全与限流

- **HTTPS**：见上文；启用后自动发送 HSTS 头。
- **IP 限流**：全局每个 IP 每分钟最多 300 次请求；注册 / 登录每个 IP 每分钟最多 10 次；超限返回 429 与 `Retry-After`。
- **登录失败锁定**：同一 IP + 用户名连续失败 5 次锁定 10 分钟。
- **发消息限速**：每个用户每分钟最多 60 条。
- **消息加密**：消息正文用 AES-256-GCM 加密后写入 SQLite（`enc:v1:` 前缀），读取时在服务端解密再经 HTTPS 下发；
  密钥来自 `BAOZAIFAN_MSG_KEY` 或数据库同目录自动生成的 `msg.key`（请妥善备份/保管，丢失后旧消息无法解密）。
  旧版本留下的明文消息仍可正常读取。
- **登录 token**：数据库只存 token 的 SHA-256 哈希，不存明文；升级到该版本后旧 token 会失效，需要重新登录。

## 后续

- 群聊、图片 / 文件、消息撤回、离线推送等见 `../docs/ROADMAP.md`。
- 消息端到端加密（客户端之间）留待后续版本，当前是传输 TLS + 服务端静态加密。

## 公网部署安全建议（家庭自用）

1. **必须走 HTTPS**
   - 推荐：用域名 + Caddy / Nginx 反代并自动申请 Let's Encrypt 证书，Kestrel 只监听本机：
     `BAOZAIFAN_URLS=http://127.0.0.1:5000 BAOZAIFAN_TRUST_PROXY=1 dotnet run`
     Caddy 示例：
     ```caddyfile
     im.example.com {
         reverse_proxy 127.0.0.1:5000
     }
     ```
   - 或使用内置 HTTPS：把证书转成 PFX 后设置 `BAOZAIFAN_CERT` / `BAOZAIFAN_CERT_PASSWORD` / `BAOZAIFAN_HTTPS_PORT=443`，
     可再设 `BAOZAIFAN_HTTP_PORT=80` 把 HTTP 307 跳转到 HTTPS（自动带 HSTS）。
2. **修改管理后台密码**：启动前设置 `BAOZAIFAN_ADMIN_PASSWORD=一个强密码`（不设置时默认 `admin123` 并会在启动日志警告；
   管理后台登录已按 IP 限制失败 5 次锁 10 分钟）。
3. **限制注册**：设置 `BAOZAIFAN_INVITE_CODE=你的邀请码`，注册时必须填写正确邀请码，防止陌生人注册账号。
4. **备份密钥**：`msg.key`（或 `BAOZAIFAN_MSG_KEY`）与 `chat.db` 一起备份；丢失 `msg.key` 后旧消息无法解密。
   `.gitignore` 已排除 `msg.key`、`*.db`、`server/bin/`、`server/obj/`，不要提交到 GitHub。
5. **防火墙**：只开放 80 / 443（或反代端口），不要直接暴露 5000 端口；家庭路由器端口转发只映射必要端口。
6. **访问控制**：文件下载、用户头像、群头像接口都要求登录 token；WebSocket 的 token 通过 `Authorization` 头传递；
   同一账号只允许一个地方在线（后登录踢掉先登录）；修改密码会让其它会话失效。
