import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// 带自动重连与心跳的 WebSocket 客户端。
class WsClient {
  WsClient({required this.baseUrl, required this.token});

  final String baseUrl;
  final String token;

  WebSocket? _socket;
  StreamSubscription? _sub;
  Timer? _reconnectTimer;
  Timer? _pingTimer;
  int _retry = 0;
  bool _disposed = false;
  bool _connecting = false;

  final _controller = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get events => _controller.stream;

  Uri _wsUri() {
    final u = Uri.parse(baseUrl);
    return u.replace(
      scheme: u.scheme == 'https' ? 'wss' : 'ws',
      path: '/ws',
    );
  }

  void connect() {
    if (_disposed || _connecting || _socket != null) return;
    _connecting = true;
    _doConnect();
  }

  Future<void> _doConnect() async {
    _reconnectTimer?.cancel();
    try {
      final s = await WebSocket.connect(
        _wsUri().toString(),
        headers: {'Authorization': 'Bearer $token'},
      ).timeout(const Duration(seconds: 8));
      if (_disposed) {
        await s.close();
        return;
      }
      _socket = s;
      _retry = 0;
      _connecting = false;
      _startPing();
      _sub = s.listen(
        _onData,
        onDone: _onClosed,
        onError: (_) => _onClosed(),
        cancelOnError: true,
      );
    } catch (_) {
      _connecting = false;
      _scheduleReconnect();
    }
  }

  /// 发送一条 JSON 消息（通话信令 / 媒体帧）；连接断开时直接丢弃。
  void sendJson(Map<String, dynamic> payload) {
    final s = _socket;
    if (s != null && s.readyState == WebSocket.open) {
      s.add(jsonEncode(payload));
    }
  }

  void _startPing() {
    _pingTimer?.cancel();
    _pingTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      final s = _socket;
      if (s != null && s.readyState == WebSocket.open) {
        s.add('{"type":"ping"}');
      }
    });
  }

  void _onData(dynamic data) {
    if (data is! String) return;
    try {
      final decoded = jsonDecode(data);
      if (decoded is Map) {
        _controller.add(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {
      // 忽略无法解析的帧
    }
  }

  void _onClosed() {
    _sub?.cancel();
    _sub = null;
    _socket = null;
    _pingTimer?.cancel();
    _pingTimer = null;
    if (!_disposed) _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (_disposed) return;
    _reconnectTimer?.cancel();
    const delays = [1, 2, 4, 8, 10];
    final secs = delays[_retry.clamp(0, delays.length - 1)];
    _retry++;
    _reconnectTimer = Timer(Duration(seconds: secs), () {
      if (!_disposed) _doConnect();
    });
  }

  Future<void> dispose() async {
    _disposed = true;
    _reconnectTimer?.cancel();
    _pingTimer?.cancel();
    await _sub?.cancel();
    _sub = null;
    final s = _socket;
    _socket = null;
    await s?.close();
    await _controller.close();
  }
}
