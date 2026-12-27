class User {
  final int id;
  final String username;
  final String nickname;

  /// 与当前用户的好友关系：none / outgoing（我已申请）/ incoming（对方已申请）/ friend。
  /// 仅搜索接口会返回，其余接口默认 none。
  final String relation;

  /// 头像版本（头像更新时间，0 表示没有自定义头像）。
  final int avatarVersion;

  /// 煲仔饭号：唯一的展示 / 搜索标识（类似微信号），默认为 `baozaifan_<id>`，可修改。
  final String baozaifanId;

  const User({
    required this.id,
    required this.username,
    required this.nickname,
    this.relation = 'none',
    this.avatarVersion = 0,
    this.baozaifanId = '',
  });

  factory User.fromJson(Map<String, dynamic> j) {
    final username = (j['username'] as String?) ?? '';
    final nickname = (j['nickname'] as String?) ?? '';
    return User(
      id: (j['id'] as num).toInt(),
      username: username,
      nickname: nickname.isEmpty ? username : nickname,
      relation: (j['relation'] as String?) ?? 'none',
      avatarVersion: (j['avatarVersion'] as num?)?.toInt() ?? 0,
      baozaifanId: (j['baozaifanId'] as String?) ?? '',
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'username': username,
        'nickname': nickname,
        'relation': relation,
        'avatarVersion': avatarVersion,
        'baozaifanId': baozaifanId,
      };

  User copyWith({String? nickname, int? avatarVersion, String? baozaifanId}) => User(
        id: id,
        username: username,
        nickname: nickname ?? this.nickname,
        relation: relation,
        avatarVersion: avatarVersion ?? this.avatarVersion,
        baozaifanId: baozaifanId ?? this.baozaifanId,
      );
}

class FriendRequest {
  final int id;
  final User from;
  final String message;
  final int createdAt;

  const FriendRequest({
    required this.id,
    required this.from,
    required this.message,
    required this.createdAt,
  });

  factory FriendRequest.fromJson(Map<String, dynamic> j) => FriendRequest(
        id: (j['id'] as num).toInt(),
        from: User.fromJson(Map<String, dynamic>.from(j['from'] as Map)),
        message: (j['message'] as String?) ?? '',
        createdAt: (j['createdAt'] as num?)?.toInt() ?? 0,
      );
}

/// 上传文件后的返回信息。
class UploadedFile {
  final int id;
  final String name;
  final int size;

  const UploadedFile({required this.id, required this.name, required this.size});

  factory UploadedFile.fromJson(Map<String, dynamic> j) => UploadedFile(
        id: (j['id'] as num).toInt(),
        name: (j['name'] as String?) ?? 'file',
        size: (j['size'] as num?)?.toInt() ?? 0,
      );
}

class Message {
  final int id;
  final int fromUserId;
  final int toUserId;
  final String content;
  final int createdAt;
  bool isRead;

  /// text / image / file
  final String kind;
  final int fileId;
  final String fileName;
  final int fileSize;
  bool isRecalled;
  final int replyToId;
  final String replyPreview;

  /// 语音消息时长（秒）。
  final int duration;

  Message({
    required this.id,
    required this.fromUserId,
    required this.toUserId,
    required this.content,
    required this.createdAt,
    required this.isRead,
    this.kind = 'text',
    this.fileId = 0,
    this.fileName = '',
    this.fileSize = 0,
    this.isRecalled = false,
    this.replyToId = 0,
    this.replyPreview = '',
    this.duration = 0,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'fromUserId': fromUserId,
        'toUserId': toUserId,
        'content': content,
        'createdAt': createdAt,
        'isRead': isRead,
        'kind': kind,
        'fileId': fileId,
        'fileName': fileName,
        'fileSize': fileSize,
        'recalled': isRecalled,
        'replyToId': replyToId,
        'replyPreview': replyPreview,
        'duration': duration,
      };

  factory Message.fromJson(Map<String, dynamic> j) => Message(
        id: (j['id'] as num).toInt(),
        fromUserId: (j['fromUserId'] as num).toInt(),
        toUserId: (j['toUserId'] as num).toInt(),
        content: (j['content'] as String?) ?? '',
        createdAt: (j['createdAt'] as num).toInt(),
        isRead: (j['isRead'] as bool?) ?? false,
        kind: (j['kind'] as String?) ?? 'text',
        fileId: (j['fileId'] as num?)?.toInt() ?? 0,
        fileName: (j['fileName'] as String?) ?? '',
        fileSize: (j['fileSize'] as num?)?.toInt() ?? 0,
        isRecalled: (j['recalled'] as bool?) ?? false,
        replyToId: (j['replyToId'] as num?)?.toInt() ?? 0,
        replyPreview: (j['replyPreview'] as String?) ?? '',
        duration: (j['duration'] as num?)?.toInt() ?? 0,
      );
}

/// 群资料。
class Group {
  final int id;
  final String name;
  final int ownerId;
  final String notice;
  final int createdAt;
  final int memberCount;
  final int avatarVersion;

  const Group({
    required this.id,
    required this.name,
    required this.ownerId,
    required this.notice,
    required this.createdAt,
    required this.memberCount,
    this.avatarVersion = 0,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'ownerId': ownerId,
        'notice': notice,
        'createdAt': createdAt,
        'memberCount': memberCount,
        'avatarVersion': avatarVersion,
      };

  factory Group.fromJson(Map<String, dynamic> j) => Group(
        id: (j['id'] as num).toInt(),
        name: (j['name'] as String?) ?? '群聊',
        ownerId: (j['ownerId'] as num?)?.toInt() ?? 0,
        notice: (j['notice'] as String?) ?? '',
        createdAt: (j['createdAt'] as num?)?.toInt() ?? 0,
        memberCount: (j['memberCount'] as num?)?.toInt() ?? 0,
        avatarVersion: (j['avatarVersion'] as num?)?.toInt() ?? 0,
      );
}

/// 群资料 + 成员列表。
class GroupDetail {
  final Group group;
  final List<User> members;

  const GroupDetail({required this.group, required this.members});

  factory GroupDetail.fromJson(Map<String, dynamic> j) => GroupDetail(
        group: Group.fromJson(Map<String, dynamic>.from(j['group'] as Map)),
        members: ((j['members'] as List?) ?? const [])
            .map((e) => User.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
      );
}

/// 一条群消息，from 为发送者。kind 额外支持 system（居中灰色系统提示）。
class GroupMessage {
  final int id;
  final int groupId;
  final User from;
  final String content;
  final int createdAt;
  final String kind;
  final int fileId;
  final String fileName;
  final int fileSize;
  bool isRecalled;
  final int replyToId;
  final String replyPreview;

  /// 语音消息时长（秒）。
  final int duration;

  GroupMessage({
    required this.id,
    required this.groupId,
    required this.from,
    required this.content,
    required this.createdAt,
    this.kind = 'text',
    this.fileId = 0,
    this.fileName = '',
    this.fileSize = 0,
    this.isRecalled = false,
    this.replyToId = 0,
    this.replyPreview = '',
    this.duration = 0,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'groupId': groupId,
        'from': from.toJson(),
        'content': content,
        'createdAt': createdAt,
        'kind': kind,
        'fileId': fileId,
        'fileName': fileName,
        'fileSize': fileSize,
        'recalled': isRecalled,
        'replyToId': replyToId,
        'replyPreview': replyPreview,
        'duration': duration,
      };

  factory GroupMessage.fromJson(Map<String, dynamic> j) => GroupMessage(
        id: (j['id'] as num).toInt(),
        groupId: (j['groupId'] as num).toInt(),
        from: User.fromJson(Map<String, dynamic>.from(j['from'] as Map)),
        content: (j['content'] as String?) ?? '',
        createdAt: (j['createdAt'] as num?)?.toInt() ?? 0,
        kind: (j['kind'] as String?) ?? 'text',
        fileId: (j['fileId'] as num?)?.toInt() ?? 0,
        fileName: (j['fileName'] as String?) ?? '',
        fileSize: (j['fileSize'] as num?)?.toInt() ?? 0,
        isRecalled: (j['recalled'] as bool?) ?? false,
        replyToId: (j['replyToId'] as num?)?.toInt() ?? 0,
        replyPreview: (j['replyPreview'] as String?) ?? '',
        duration: (j['duration'] as num?)?.toInt() ?? 0,
      );
}

/// 会话列表中的一项：单聊时 peer 非空，群聊时 group 非空。
class Conversation {
  final User? peer;
  final Group? group;
  final Message lastMessage;
  final int unread;
  final bool pinned;
  final bool muted;

  const Conversation({
    this.peer,
    this.group,
    required this.lastMessage,
    required this.unread,
    this.pinned = false,
    this.muted = false,
  });

  bool get isGroup => group != null;

  String get title => isGroup ? (group?.name ?? '群聊') : (peer?.nickname ?? '');

  factory Conversation.fromJson(Map<String, dynamic> j) => Conversation(
        peer: j['peer'] == null
            ? null
            : User.fromJson(Map<String, dynamic>.from(j['peer'] as Map)),
        group: j['group'] == null
            ? null
            : Group.fromJson(Map<String, dynamic>.from(j['group'] as Map)),
        lastMessage: Message.fromJson(Map<String, dynamic>.from(j['lastMessage'] as Map)),
        unread: (j['unread'] as num?)?.toInt() ?? 0,
        pinned: (j['pinned'] as bool?) ?? false,
        muted: (j['muted'] as bool?) ?? false,
      );

  Conversation copyWith({int? unread, bool? pinned, bool? muted}) => Conversation(
        peer: peer,
        group: group,
        lastMessage: lastMessage,
        unread: unread ?? this.unread,
        pinned: pinned ?? this.pinned,
        muted: muted ?? this.muted,
      );

  Map<String, dynamic> toJson() => {
        'peer': peer?.toJson(),
        'group': group?.toJson(),
        'lastMessage': lastMessage.toJson(),
        'unread': unread,
        'pinned': pinned,
        'muted': muted,
      };

  /// 是否是同一个会话（同一个人或同一个群）。
  bool isSame(Conversation o) =>
      isGroup ? o.group?.id == group?.id : o.peer?.id == peer?.id;
}
