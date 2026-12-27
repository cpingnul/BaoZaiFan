import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'models.dart';
import 'nav.dart';
import 'pages/call_page.dart';
import 'utils/call_media.dart';

enum CallPhase { idle, incoming, outgoing, connected, ended }

/// 音视频通话状态机：负责通话信令、来电弹窗、音频/视频帧的中继与本地设备控制。
/// 信令和媒体帧通过已有的 WebSocket 连接经服务端转发给对端。
class CallController extends ChangeNotifier {
  CallPhase phase = CallPhase.idle;
  User? peer;
  String? callId;
  bool isVideo = false;
  bool isCaller = false;
  String statusText = '';
  String mediaNotice = '';
  Uint8List? remoteVideoFrame;
  Uint8List? localVideoFrame;
  DateTime? connectedAt;

  Timer? _ringTimer;
  Timer? _audioTimer;
  Timer? _videoTimer;
  bool _mediaStarted = false;
  bool _audioBusy = false;
  bool _videoBusy = false;

  bool get inCall =>
      phase == CallPhase.incoming ||
      phase == CallPhase.outgoing ||
      phase == CallPhase.connected;

  int get elapsedSeconds =>
      connectedAt == null ? 0 : DateTime.now().difference(connectedAt!).inSeconds;

  void _send(String type, Map<String, dynamic> data) {
    appState.sendWs({'type': type, 'data': data});
  }

  String _genCallId() => '${DateTime.now().microsecondsSinceEpoch}';

  /// 主叫：向好友发起语音 / 视频通话。
  void startCall(User target, {required bool video, required User me}) {
    if (inCall) return;
    _clear();
    peer = target;
    callId = _genCallId();
    isVideo = video;
    isCaller = true;
    phase = CallPhase.outgoing;
    notifyListeners();
    _openPage();
    _send('call_invite', {
      'toUserId': target.id,
      'callId': callId,
      'media': video ? 'video' : 'audio',
      'from': me.toJson(),
    });
    _ringTimer?.cancel();
    _ringTimer = Timer(const Duration(seconds: 40), () {
      if (phase == CallPhase.outgoing && peer != null) {
        _send('call_hangup', {'toUserId': peer!.id, 'callId': callId});
        _finish('对方无应答');
      }
    });
  }

  /// 处理服务端转发来的通话事件（type 以 call_ 开头）。
  void handleEvent(String type, Map<String, dynamic> data) {
    switch (type) {
      case 'call_invite':
        _onInvite(data);
        return;
      case 'call_accept':
        if (!_matches(data)) return;
        if (phase != CallPhase.outgoing) return;
        _ringTimer?.cancel();
        _ringTimer = null;
        phase = CallPhase.connected;
        connectedAt = DateTime.now();
        notifyListeners();
        _startMedia();
        return;
      case 'call_reject':
        if (!_matches(data)) return;
        _finish('对方已拒绝');
        return;
      case 'call_busy':
        if (!_matches(data)) return;
        _finish('对方正在通话中');
        return;
      case 'call_hangup':
        if (!_matches(data)) return;
        _finish(phase == CallPhase.connected ? '通话已结束' : '对方已取消');
        return;
      case 'call_frame':
        if (!_matches(data) || phase != CallPhase.connected) return;
        final b64 = data['data'];
        if (b64 is! String || b64.isEmpty) return;
        Uint8List bytes;
        try {
          bytes = base64Decode(b64);
        } catch (_) {
          return;
        }
        final kind = data['kind'];
        if (kind == 'audio') {
          unawaited(playCallAudio(bytes));
        } else if (kind == 'video') {
          remoteVideoFrame = bytes;
          notifyListeners();
        }
        return;
    }
  }

  void _onInvite(Map<String, dynamic> data) {
    final fromMap = data['from'];
    final cid = data['callId'];
    if (fromMap is! Map || cid is! String || cid.isEmpty) return;
    final from = User.fromJson(Map<String, dynamic>.from(fromMap));
    if (inCall || from.id == appState.me?.id) {
      if (from.id != appState.me?.id) {
        _send('call_busy', {'toUserId': from.id, 'callId': cid});
      }
      return;
    }
    final wasEnded = phase == CallPhase.ended;
    _clear();
    peer = from;
    callId = cid;
    isVideo = data['media'] == 'video';
    isCaller = false;
    phase = CallPhase.incoming;
    notifyListeners();
    if (!wasEnded) _openPage();
    if (wasEnded) {
      // 上一个通话页面可能还在关闭动画中，稍后再弹出新来电页
      Future.delayed(const Duration(milliseconds: 1000), () {
        if (phase == CallPhase.incoming && callId == cid) _openPage();
      });
    }
    _ringTimer?.cancel();
    _ringTimer = Timer(const Duration(seconds: 40), () {
      if (phase == CallPhase.incoming && peer != null) {
        _send('call_reject', {'toUserId': peer!.id, 'callId': callId});
        _finish('未接听');
      }
    });
  }

  bool _matches(Map<String, dynamic> data) {
    final cid = data['callId'];
    return cid is String && callId != null && cid == callId;
  }

  /// 被叫接听来电。
  void accept() {
    if (phase != CallPhase.incoming || peer == null) return;
    _ringTimer?.cancel();
    _ringTimer = null;
    _send('call_accept', {'toUserId': peer!.id, 'callId': callId});
    phase = CallPhase.connected;
    connectedAt = DateTime.now();
    notifyListeners();
    _startMedia();
  }

  /// 被叫拒绝来电。
  void reject() {
    if (phase != CallPhase.incoming || peer == null) return;
    _send('call_reject', {'toUserId': peer!.id, 'callId': callId});
    _finish('已拒绝');
  }

  /// 挂断 / 取消通话。
  void hangup() {
    if (!inCall || peer == null || callId == null) return;
    final type = phase == CallPhase.incoming ? 'call_reject' : 'call_hangup';
    _send(type, {'toUserId': peer!.id, 'callId': callId});
    _finish(phase == CallPhase.connected ? '通话已结束' : '通话已取消');
  }

  /// 退出登录 / 被顶下线时清理状态（不发信令）。
  void onLoggedOut() {
    if (inCall && peer != null && callId != null) {
      _send(phase == CallPhase.incoming ? 'call_reject' : 'call_hangup',
          {'toUserId': peer!.id, 'callId': callId});
    }
    _ringTimer?.cancel();
    _ringTimer = null;
    _stopMedia();
    _clear();
    phase = CallPhase.idle;
    notifyListeners();
  }

  void _finish(String notice) {
    _ringTimer?.cancel();
    _ringTimer = null;
    _stopMedia();
    statusText = notice;
    phase = CallPhase.ended;
    notifyListeners();
    // 兜底：若通话页未自动关闭，1.3 秒后重置状态
    Future.delayed(const Duration(milliseconds: 1300), () {
      if (phase == CallPhase.ended) {
        _clear();
        phase = CallPhase.idle;
        notifyListeners();
      }
    });
  }

  void _clear() {
    _ringTimer?.cancel();
    _ringTimer = null;
    _stopMedia();
    peer = null;
    callId = null;
    isVideo = false;
    isCaller = false;
    statusText = '';
    mediaNotice = '';
    remoteVideoFrame = null;
    localVideoFrame = null;
    connectedAt = null;
  }

  void _openPage() {
    Future.microtask(() {
      final nav = navigatorKey.currentState;
      if (nav == null || !inCall) return;
      nav.push(MaterialPageRoute(builder: (_) => const CallPage()));
    });
  }

  // ---------------- 媒体 ---------------- //

  void _startMedia() {
    if (_mediaStarted) return;
    _mediaStarted = true;
    mediaNotice = '';
    notifyListeners();
    unawaited(_initAudio());
    if (isVideo) unawaited(_initVideo());
    _audioTimer?.cancel();
    _audioTimer = Timer.periodic(const Duration(milliseconds: 30), (_) {
      if (phase != CallPhase.connected) return;
      unawaited(_pumpAudio());
    });
    _videoTimer?.cancel();
    _videoTimer = Timer.periodic(const Duration(milliseconds: 150), (_) {
      if (phase != CallPhase.connected || !isVideo) return;
      unawaited(_pumpVideo());
    });
  }

  Future<void> _initAudio() async {
    try {
      await startCallAudio();
    } on PlatformException catch (e) {
      mediaNotice = Platform.isWindows
          ? '无法使用麦克风 / 扬声器，请检查系统声音权限'
          : (e.message ?? '无法使用麦克风，请检查权限');
      notifyListeners();
    } catch (_) {
      mediaNotice = '无法启动音频设备';
      notifyListeners();
    }
  }

  Future<void> _initVideo() async {
    try {
      await startCallVideo();
    } on PlatformException catch (e) {
      mediaNotice = e.message ?? '摄像头不可用，当前仅语音通话';
      notifyListeners();
    } catch (_) {
      mediaNotice = '摄像头不可用，当前仅语音通话';
      notifyListeners();
    }
  }

  Future<void> _pumpAudio() async {
    if (_audioBusy || phase != CallPhase.connected) return;
    _audioBusy = true;
    try {
      final bytes = await readCallAudio();
      if (bytes != null &&
          bytes.isNotEmpty &&
          phase == CallPhase.connected &&
          peer != null) {
        _send('call_frame', {
          'toUserId': peer!.id,
          'callId': callId,
          'kind': 'audio',
          'data': base64Encode(bytes),
        });
      }
    } catch (_) {
      // 忽略单次采集失败
    } finally {
      _audioBusy = false;
    }
  }

  Future<void> _pumpVideo() async {
    if (_videoBusy || phase != CallPhase.connected) return;
    _videoBusy = true;
    try {
      final bytes = await readCallVideoFrame();
      if (bytes != null && bytes.isNotEmpty) {
        localVideoFrame = bytes;
        notifyListeners();
        if (phase == CallPhase.connected && peer != null) {
          _send('call_frame', {
            'toUserId': peer!.id,
            'callId': callId,
            'kind': 'video',
            'data': base64Encode(bytes),
          });
        }
      }
    } catch (_) {
      // 忽略单帧采集失败
    } finally {
      _videoBusy = false;
    }
  }

  void _stopMedia() {
    _audioTimer?.cancel();
    _audioTimer = null;
    _videoTimer?.cancel();
    _videoTimer = null;
    if (_mediaStarted) {
      _mediaStarted = false;
      unawaited(stopCallAudio());
      if (isVideo) unawaited(stopCallVideo());
    }
    _audioBusy = false;
    _videoBusy = false;
  }
}

final CallController callController = CallController();
