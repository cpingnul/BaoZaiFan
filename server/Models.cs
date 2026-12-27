namespace Baozaifan.Server;

/// <summary>用户公开信息（不含口令相关字段）。AvatarVersion 为头像更新时间，0 表示没有头像。</summary>
public sealed record UserDto(long Id, string Username, string Nickname, long AvatarVersion, string BaozaifanId);

/// <summary>搜索结果：附带与当前用户的好友关系（self / none / outgoing / incoming / friend）。</summary>
public sealed record SearchUserDto(long Id, string Username, string Nickname, string Relation, long AvatarVersion, string BaozaifanId);

/// <summary>
/// 一条单聊消息。Kind：text（文本）/ image（图片）/ file（文件）；Recalled 为 true 表示已撤回；
/// ReplyToId &gt; 0 表示引用回复，ReplyPreview 是引用内容的摘要。
/// </summary>
public sealed record MessageDto(
    long Id,
    long FromUserId,
    long ToUserId,
    string Content,
    long CreatedAt,
    bool IsRead,
    string Kind,
    long FileId,
    string FileName,
    long FileSize,
    bool Recalled,
    long ReplyToId,
    string ReplyPreview,
    int Duration);

/// <summary>群资料。</summary>
public sealed record GroupDto(
    long Id,
    string Name,
    long OwnerId,
    string Notice,
    long CreatedAt,
    int MemberCount,
    long AvatarVersion);

/// <summary>群资料 + 成员列表。</summary>
public sealed record GroupDetailDto(GroupDto Group, List<UserDto> Members);

/// <summary>一条群消息，From 为发送者。Kind 额外支持 system（居中灰色系统提示）。</summary>
public sealed record GroupMessageDto(
    long Id,
    long GroupId,
    UserDto From,
    string Content,
    long CreatedAt,
    string Kind,
    long FileId,
    string FileName,
    long FileSize,
    bool Recalled,
    long ReplyToId,
    string ReplyPreview,
    int Duration);

/// <summary>会话列表中的一项：单聊时 Peer 非空，群聊时 Group 非空。</summary>
public sealed record ConversationDto(
    UserDto? Peer,
    MessageDto LastMessage,
    int Unread,
    bool Pinned,
    bool Muted,
    GroupDto? Group);

/// <summary>收到的待处理好友申请（From 为申请方）。</summary>
public sealed record FriendRequestDto(long Id, UserDto From, string Message, long CreatedAt);

/// <summary>好友申请表的持久化行。</summary>
public sealed record FriendRequestRow(long Id, long FromUserId, long ToUserId, string Message, int Status, long CreatedAt);

public sealed record RegisterRequest(string? Username, string? Password, string? Nickname, string? InviteCode = null);
public sealed record LoginRequest(string? Username, string? Password);
public sealed record UpdateNicknameRequest(string? Nickname);
public sealed record UpdateBaozaifanIdRequest(string? BaozaifanId);
public sealed record ChangePasswordRequest(string? OldPassword, string? NewPassword);
public sealed record SendMessageRequest(long ToUserId, string? Content, string? Kind = null, long? FileId = null, long? ReplyToId = null, int? Duration = null);
public sealed record MarkReadRequest(long PeerId);
public sealed record ClearMessagesRequest(long PeerId);
public sealed record PinConversationRequest(long PeerId, bool Pinned);
public sealed record MuteConversationRequest(long PeerId, bool Muted);
public sealed record SendFriendRequest(long ToUserId, string? Message);
public sealed record CreateGroupRequest(string? Name, List<long>? MemberIds);
public sealed record AddGroupMembersRequest(List<long>? UserIds);
public sealed record SendGroupMessageRequest(string? Content, string? Kind = null, long? FileId = null, long? ReplyToId = null, int? Duration = null);
public sealed record GroupNoticeRequest(string? Notice);
public sealed record RenameGroupRequest(string? Name);
public sealed record TransferGroupRequest(long UserId);
public sealed record MuteGroupRequest(bool Muted);
public sealed record PinGroupRequest(bool Pinned);

public sealed record AuthResponse(string Token, UserDto User);
public sealed record LoginResponse(string Token, UserDto User);

public sealed record AdminLoginRequest(string? Password);
public sealed record AdminBanRequest(bool Banned);
public sealed record AdminUserDto(long Id, string Username, string Nickname, string BaozaifanId, bool Banned, long CreatedAt, bool Online);
public sealed record AdminStatsDto(long Users, long BannedUsers, long Messages, long GroupMessages, long Groups, long Files, int OnlineUsers, long NewUsersToday, long MessagesToday);
