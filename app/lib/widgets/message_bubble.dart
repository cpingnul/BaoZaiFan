import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../app_state.dart';
import '../pages/image_preview_page.dart';
import '../utils/file_saver.dart';
import '../utils/format.dart';
import '../utils/location.dart';
import '../utils/voice.dart';

/// 微信风格的圆角气泡 + 朝头像方向的小尖角。
class _BubblePainter extends CustomPainter {
  const _BubblePainter({required this.color, required this.isMine});

  final Color color;
  final bool isMine;

  static const double tailW = 6.0;

  @override
  void paint(Canvas canvas, Size size) {
    const radius = Radius.circular(6);
    const tailW = _BubblePainter.tailW;
    const tailH = 9.0;
    const tailTop = 14.0;
    final paint = Paint()
      ..color = color
      ..isAntiAlias = true;
    final rectLeft = isMine ? 0.0 : tailW;
    final rectRight = isMine ? size.width - tailW : size.width;
    final rect = Rect.fromLTRB(rectLeft, 0, rectRight, size.height);
    final path = Path()..addRRect(RRect.fromRectAndRadius(rect, radius));
    final tail = Path();
    if (isMine) {
      tail.moveTo(rect.right - 0.5, tailTop);
      tail.lineTo(rect.right + tailW, tailTop + 4);
      tail.lineTo(rect.right - 0.5, tailTop + tailH);
    } else {
      tail.moveTo(rect.left + 0.5, tailTop);
      tail.lineTo(rect.left - tailW, tailTop + 4);
      tail.lineTo(rect.left + 0.5, tailTop + tailH);
    }
    tail.close();
    path.addPath(tail, Offset.zero);
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _BubblePainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.isMine != isMine;
}

/// 消息气泡内容（文本 / 图片 / 文件 + 引用回复块），不含头像、时间、已读状态。
class _VoiceBubble extends StatefulWidget {
  const _VoiceBubble({required this.fileId, required this.duration});

  final int fileId;
  final int duration;

  @override
  State<_VoiceBubble> createState() => _VoiceBubbleState();
}

class _VoiceBubbleState extends State<_VoiceBubble> {
  bool _playing = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    if (_playing) unawaited(stopVoicePlayback());
    super.dispose();
  }

  Future<void> _toggle() async {
    if (_playing) {
      await stopVoicePlayback();
      _timer?.cancel();
      if (mounted) setState(() => _playing = false);
      return;
    }
    try {
      await playVoiceFile(widget.fileId, widget.duration);
      if (!mounted) return;
      setState(() => _playing = true);
      _timer?.cancel();
      _timer = Timer(Duration(seconds: widget.duration), () {
        if (mounted) setState(() => _playing = false);
      });
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('语音播放失败')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    const bars = [10.0, 16.0, 12.0, 18.0, 10.0, 14.0];
    final extra = widget.duration.clamp(1, 20) * 2.0;
    return GestureDetector(
      onTap: _toggle,
      behavior: HitTestBehavior.opaque,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            _playing ? Icons.pause_circle_filled : Icons.volume_up_rounded,
            size: 24,
            color: const Color(0xFF0067C0),
          ),
          const SizedBox(width: 8),
          ...bars.map((h) => Container(
                width: 2.5,
                height: h,
                margin: const EdgeInsets.symmetric(horizontal: 1.5),
                decoration: BoxDecoration(
                  color: const Color(0xFF7BA7D7),
                  borderRadius: BorderRadius.circular(1),
                ),
              )),
          SizedBox(width: 6 + extra),
          Text('${widget.duration}″',
              style: const TextStyle(fontSize: 12, color: Color(0xFF444444))),
        ],
      ),
    );
  }
}

class MessageBubble extends StatelessWidget {
  const MessageBubble({
    super.key,
    required this.kind,
    required this.content,
    required this.fileId,
    required this.fileName,
    required this.fileSize,
    required this.replyPreview,
    required this.isMine,
    this.duration = 0,
  });

  final String kind;
  final String content;
  final int fileId;
  final String fileName;
  final int fileSize;
  final String replyPreview;
  final bool isMine;

  /// 语音消息时长（秒）。
  final int duration;

  Future<void> _download(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      messenger.showSnackBar(SnackBar(content: Text('正在下载「$fileName」…')));
      final bytes = await appState.api.downloadFile(fileId);
      final path = await saveDownloadedFile(fileName, bytes);
      if (path == null) {
        messenger.showSnackBar(const SnackBar(content: Text('已取消保存')));
        return;
      }
      messenger.showSnackBar(SnackBar(content: Text('已保存到：$path')));
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } on PlatformException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message ?? '保存失败')));
    } catch (_) {
      messenger.showSnackBar(const SnackBar(content: Text('下载失败，请重试')));
    }
  }

  Widget _quoteBlock({double marginBottom = 6}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      margin: EdgeInsets.only(bottom: marginBottom),
      decoration: BoxDecoration(
        color: const Color(0x14000000),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.format_quote, size: 13, color: Colors.black54),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              replyPreview,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: Colors.black54),
            ),
          ),
        ],
      ),
    );
  }

  Map<String, dynamic>? _parseLocation() {
    try {
      final j = jsonDecode(content);
      if (j is Map && j['lat'] is num && j['lng'] is num) {
        return Map<String, dynamic>.from(j);
      }
    } catch (_) {
      // 非法的位置内容按普通文本处理
    }
    return null;
  }

  Widget _locationBody(BuildContext context) {
    final loc = _parseLocation();
    final name = ((loc?['name'] as String?) ?? '').trim();
    final address = ((loc?['address'] as String?) ?? '').trim();
    final lat = (loc?['lat'] as num?)?.toDouble();
    final lng = (loc?['lng'] as num?)?.toDouble();
    final cardWidth =
        (MediaQuery.sizeOf(context).width * 0.56).clamp(150.0, 220.0).toDouble();
    return InkWell(
      borderRadius: BorderRadius.circular(4),
      onTap: lat != null && lng != null
          ? () => openLocationOnMap(lat, lng, name)
          : null,
      child: SizedBox(
        width: cardWidth,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.location_on,
                    color: Color(0xFF0067C0), size: 26),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        name.isEmpty ? '位置' : name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: Colors.black87),
                      ),
                      if (address.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          address,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 12, color: Colors.black54),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            if (lat != null && lng != null) ...[
              const SizedBox(height: 6),
              Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                decoration: BoxDecoration(
                  color: const Color(0x140067C0),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.map_outlined,
                        size: 14, color: Color(0xFF0067C0)),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        '${lat.toStringAsFixed(5)}, ${lng.toStringAsFixed(5)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 11, color: Color(0xFF0067C0)),
                      ),
                    ),
                    const SizedBox(width: 4),
                    const Text(
                      '查看地图',
                      style: TextStyle(fontSize: 11, color: Color(0xFF0067C0)),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bg = isMine ? const Color(0xFFCFE4FA) : Colors.white;
    final maxWidth = MediaQuery.sizeOf(context).width * 0.64;

    if (kind == 'image') {
      return ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (replyPreview.isNotEmpty)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                margin: const EdgeInsets.only(bottom: 4),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  replyPreview,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: Colors.black54),
                ),
              ),
            GestureDetector(
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(
                    builder: (_) => ImagePreviewPage(fileId: fileId)),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: Image.network(
                  appState.fileUrl(fileId),
                  width: 160,
                  height: 160,
                  fit: BoxFit.cover,
                  headers: {'Authorization': 'Bearer ${appState.api.token ?? ''}'},
                  errorBuilder: (_, _, _) => Container(
                    width: 160,
                    height: 120,
                    color: const Color(0xFFE8E8E8),
                    alignment: Alignment.center,
                    child: const Icon(Icons.broken_image_outlined,
                        color: Colors.grey),
                  ),
                  loadingBuilder: (context, child, progress) => progress == null
                      ? child
                      : Container(
                          width: 160,
                          height: 120,
                          color: const Color(0xFFE8E8E8),
                          alignment: Alignment.center,
                          child: const SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    Widget body;
    if (kind == 'voice') {
      body = _VoiceBubble(fileId: fileId, duration: duration);
    } else if (kind == 'location') {
      body = _locationBody(context);
    } else if (kind == 'file') {
      body = InkWell(
        onTap: () => _download(context),
        borderRadius: BorderRadius.circular(4),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.insert_drive_file_outlined,
                size: 34,
                color: Color(0xFF0067C0),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      fileName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 14, color: Colors.black87),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${formatFileSize(fileSize)} · 点击下载',
                      style: const TextStyle(fontSize: 11, color: Colors.grey),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    } else {
      body = Text(
        content,
        style:
            const TextStyle(fontSize: 15, height: 1.35, color: Colors.black87),
      );
    }

    const tailW = _BubblePainter.tailW;
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: CustomPaint(
        painter: _BubblePainter(color: bg, isMine: isMine),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            isMine ? 12 : tailW + 12,
            8,
            isMine ? tailW + 12 : 12,
            8,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (replyPreview.isNotEmpty) _quoteBlock(),
              body,
            ],
          ),
        ),
      ),
    );
  }
}
