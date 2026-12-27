import 'package:flutter_test/flutter_test.dart';
import 'package:baozaifan/api.dart';
import 'package:baozaifan/models.dart';
import 'package:baozaifan/utils/format.dart';

void main() {
  test('User.fromJson 解析与缺省昵称', () {
    final u = User.fromJson({'id': 7, 'username': 'alice', 'nickname': 'Alice'});
    expect(u.id, 7);
    expect(u.username, 'alice');
    expect(u.nickname, 'Alice');
    expect(u.avatarVersion, 0);
    expect(
        User.fromJson(
                {'id': 7, 'username': 'alice', 'nickname': 'Alice', 'avatarVersion': 123})
            .avatarVersion,
        123);
    expect(u.baozaifanId, '');
    expect(
        User.fromJson({
          'id': 7,
          'username': 'alice',
          'nickname': 'Alice',
          'baozaifanId': 'baozaifan_7',
        }).baozaifanId,
        'baozaifan_7');

    final u2 = User.fromJson({'id': 8, 'username': 'bob', 'nickname': ''});
    expect(u2.nickname, 'bob');
  });

  test('User.fromJson 解析好友关系', () {
    final u = User.fromJson(
        {'id': 2, 'username': 'bob', 'nickname': 'Bob', 'relation': 'friend'});
    expect(u.relation, 'friend');
    final u2 = User.fromJson({'id': 3, 'username': 'carol'});
    expect(u2.relation, 'none');
  });

  test('User.copyWith 只替换昵称', () {
    final u = User.fromJson(
        {'id': 2, 'username': 'bob', 'nickname': 'Bob', 'relation': 'friend'});
    final renamed = u.copyWith(nickname: 'Bobby');
    expect(renamed.id, 2);
    expect(renamed.username, 'bob');
    expect(renamed.nickname, 'Bobby');
    expect(renamed.relation, 'friend');
    expect(u.nickname, 'Bob');
  });

  test('FriendRequest.fromJson 解析申请', () {
    final r = FriendRequest.fromJson({
      'id': 11,
      'from': {'id': 2, 'username': 'bob', 'nickname': 'Bob'},
      'message': '我是 Bob',
      'createdAt': 1700000000000,
    });
    expect(r.id, 11);
    expect(r.from.id, 2);
    expect(r.from.nickname, 'Bob');
    expect(r.message, '我是 Bob');
    expect(r.createdAt, 1700000000000);
  });

  test('Message.fromJson 解析字段', () {
    final m = Message.fromJson({
      'id': 1,
      'fromUserId': 2,
      'toUserId': 3,
      'content': '你好',
      'createdAt': 1700000000000,
      'isRead': true,
    });
    expect(m.id, 1);
    expect(m.fromUserId, 2);
    expect(m.toUserId, 3);
    expect(m.content, '你好');
    expect(m.createdAt, 1700000000000);
    expect(m.isRead, isTrue);
  });

  test('Conversation.fromJson 解析未读数与置顶', () {
    final c = Conversation.fromJson({
      'peer': {'id': 2, 'username': 'bob', 'nickname': 'Bob'},
      'lastMessage': {
        'id': 9,
        'fromUserId': 2,
        'toUserId': 1,
        'content': 'hi',
        'createdAt': 1700000000000,
        'isRead': false,
      },
      'unread': 3,
      'pinned': true,
    });
    expect(c.peer!.id, 2);
    expect(c.lastMessage.id, 9);
    expect(c.unread, 3);
    expect(c.pinned, isTrue);
    expect(c.copyWith(unread: 0).pinned, isTrue);
    expect(c.copyWith(pinned: false).unread, 3);
  });

  test('formatChatTime 今天 / 昨天 / 更早', () {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day, 9, 5);
    expect(formatChatTime(today.millisecondsSinceEpoch), '09:05');

    final yesterday = DateTime(now.year, now.month, now.day)
        .subtract(const Duration(days: 1))
        .add(const Duration(hours: 12));
    expect(formatChatTime(yesterday.millisecondsSinceEpoch), '昨天');
  });

  test('normalizeBaseUrl 规范化服务器地址', () {
    final api = ApiClient();
    expect(api.normalizeBaseUrl('127.0.0.1:5000'), 'http://127.0.0.1:5000');
    expect(api.normalizeBaseUrl(' http://10.0.0.2:5000/ '), 'http://10.0.0.2:5000');
    expect(api.normalizeBaseUrl(''), 'http://127.0.0.1:5000');
    expect(api.normalizeBaseUrl('https://im.example.com/'), 'https://im.example.com');
  });
}
