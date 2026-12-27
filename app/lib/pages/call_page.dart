import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../call_controller.dart';
import '../models.dart';
import '../widgets/user_avatar.dart';

/// 音视频通话页面：来电 / 呼叫中 / 通话中（语音或视频）/ 已结束。
class CallPage extends StatefulWidget {
  const CallPage({super.key});

  @override
  State<CallPage> createState() => _CallPageState();
}

class _CallPageState extends State<CallPage> {
  Timer? _tick;
  bool _popScheduled = false;

  @override
  void initState() {
    super.initState();
    callController.addListener(_onCallChanged);
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && callController.phase == CallPhase.connected) {
        setState(() {});
      }
    });
  }

  void _onCallChanged() {
    if (!mounted) return;
    final phase = callController.phase;
    if (phase == CallPhase.ended || phase == CallPhase.idle) {
      if (!_popScheduled) {
        _popScheduled = true;
        Future.delayed(const Duration(milliseconds: 900), () {
          if (!mounted) return;
          final nav = Navigator.of(context);
          if (nav.canPop()) nav.pop();
        });
      }
    } else {
      _popScheduled = false;
    }
  }

  @override
  void dispose() {
    callController.removeListener(_onCallChanged);
    _tick?.cancel();
    super.dispose();
  }

  Widget _roundButton(
      IconData icon, Color color, String label, VoidCallback onTap) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color: color,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: 66,
              height: 66,
              child: Icon(icon, color: Colors.white, size: 30),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(label, style: const TextStyle(color: Colors.white, fontSize: 13)),
      ],
    );
  }

  Widget _videoPlaceholder(User peer, String text) {
    return Container(
      color: const Color(0xFF2B2B2B),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          UserAvatar(user: peer, radius: 52),
          const SizedBox(height: 16),
          Text(peer.nickname,
              style: const TextStyle(color: Colors.white, fontSize: 20)),
          const SizedBox(height: 8),
          Text(text,
              style: const TextStyle(color: Colors.white60, fontSize: 13)),
        ],
      ),
    );
  }

  Widget _localVideoPlaceholder() {
    return const ColoredBox(
      color: Colors.black54,
      child: Center(
        child: Icon(Icons.videocam_off_outlined,
            color: Colors.white38, size: 28),
      ),
    );
  }

  String _formatDuration(int seconds) {
    final mm = (seconds ~/ 60).toString().padLeft(2, '0');
    final ss = (seconds % 60).toString().padLeft(2, '0');
    return '$mm:$ss';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: callController,
      builder: (context, _) {
        final c = callController;
        final inCall = c.inCall;
        return PopScope(
          canPop: !inCall,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) c.hangup();
          },
          child: Scaffold(
            backgroundColor: const Color(0xFF1F1F1F),
            body: SafeArea(child: _buildBody(c)),
          ),
        );
      },
    );
  }

  Widget _buildBody(CallController c) {
    final peer = c.peer;
    final phase = c.phase;
    if (peer == null) return const SizedBox.shrink();

    if (phase == CallPhase.ended) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            UserAvatar(user: peer, radius: 48),
            const SizedBox(height: 16),
            Text(peer.nickname,
                style: const TextStyle(color: Colors.white, fontSize: 20)),
            const SizedBox(height: 8),
            Text(c.statusText,
                style: const TextStyle(color: Colors.white70, fontSize: 15)),
          ],
        ),
      );
    }

    if (phase == CallPhase.incoming || phase == CallPhase.outgoing) {
      final incoming = phase == CallPhase.incoming;
      final String hint;
      if (incoming) {
        hint = c.isVideo ? '邀请你进行视频通话…' : '邀请你进行语音通话…';
      } else {
        hint = c.isVideo ? '正在等待对方接受视频通话…' : '正在等待对方接受语音通话…';
      }
      return Stack(
        fit: StackFit.expand,
        children: [
          Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  UserAvatar(user: peer, radius: 56),
                  const SizedBox(height: 18),
                  Text(peer.nickname,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 22,
                          fontWeight: FontWeight.w600)),
                  const SizedBox(height: 10),
                  Text(hint,
                      textAlign: TextAlign.center,
                      style:
                          const TextStyle(color: Colors.white70, fontSize: 14)),
                  if (c.mediaNotice.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(c.mediaNotice,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            color: Colors.orangeAccent, fontSize: 12)),
                  ],
                ],
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 48,
            child: incoming
                ? Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      _roundButton(Icons.call_end, Colors.redAccent, '拒绝',
                          () => c.reject()),
                      _roundButton(
                          c.isVideo ? Icons.videocam : Icons.call,
                          Colors.green,
                          '接听',
                          () => c.accept()),
                    ],
                  )
                : Center(
                    child: _roundButton(Icons.call_end, Colors.redAccent,
                        '取消', () => c.hangup()),
                  ),
          ),
        ],
      );
    }

    // 通话中
    final duration = _formatDuration(c.elapsedSeconds);
    if (c.isVideo) {
      return Stack(
        fit: StackFit.expand,
        children: [
          if (c.remoteVideoFrame != null)
            Image.memory(
              c.remoteVideoFrame!,
              gaplessPlayback: true,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => _videoPlaceholder(peer, '等待对方画面…'),
            )
          else
            _videoPlaceholder(peer, '等待对方画面…'),
          Positioned(
            top: 16,
            right: 16,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Container(
                width: 110,
                height: 150,
                color: Colors.black54,
                child: c.localVideoFrame != null
                    ? Image.memory(
                        c.localVideoFrame!,
                        gaplessPlayback: true,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => _localVideoPlaceholder(),
                      )
                    : _localVideoPlaceholder(),
              ),
            ),
          ),
          Positioned(
            top: 18,
            left: 18,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: Colors.black45,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '${peer.nickname}  $duration',
                style: const TextStyle(color: Colors.white, fontSize: 14),
              ),
            ),
          ),
          if (c.mediaNotice.isNotEmpty)
            Positioned(
              bottom: 132,
              left: 16,
              right: 16,
              child: Center(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(c.mediaNotice,
                      style: const TextStyle(
                          color: Colors.white70, fontSize: 12)),
                ),
              ),
            ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 40,
            child: Center(
              child: _roundButton(Icons.call_end, Colors.redAccent, '挂断',
                  () => c.hangup()),
            ),
          ),
        ],
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                UserAvatar(user: peer, radius: 56),
                const SizedBox(height: 18),
                Text(peer.nickname,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: Colors.white,
                        fontSize: 22,
                        fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                Text(duration,
                    style: const TextStyle(color: Colors.white70, fontSize: 16)),
                if (c.mediaNotice.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    c.mediaNotice,
                    textAlign: TextAlign.center,
                    style:
                        const TextStyle(color: Colors.orangeAccent, fontSize: 12),
                  ),
                ],
              ],
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 48,
          child: Center(
            child: _roundButton(
                Icons.call_end, Colors.redAccent, '挂断', () => c.hangup()),
          ),
        ),
      ],
    );
  }
}
