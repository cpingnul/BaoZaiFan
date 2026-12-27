import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../app_state.dart';
import '../pages/location_picker_page.dart';
import '../utils/image_picker.dart';
import '../utils/location.dart';
import '../utils/voice.dart';

class _MoreAction {
  final String id;
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _MoreAction(this.id, this.icon, this.label, this.onTap);
}

/// 聊天输入栏：左侧喇叭按钮切换语音输入；右侧 + 展开功能面板（相册 / 拍照 / 语音通话 / 视频通话 / 位置 / 文件）。
class ChatInputBar extends StatefulWidget {
  const ChatInputBar({
    super.key,
    required this.onSendText,
    required this.onSendAttachment,
    required this.onSendVoice,
    this.onSendLocation,
    this.onStartCall,
    this.replyToId = 0,
    this.replyName,
    this.replyPreview,
    this.onCancelReply,
  });

  final Future<void> Function(String text, int replyToId) onSendText;
  final Future<void> Function(int fileId, String kind) onSendAttachment;
  final Future<void> Function(int fileId, int durationSec) onSendVoice;

  /// 发送位置（content 为 JSON 字符串：lat / lng / name / address）。
  final Future<void> Function(String content, int replyToId)? onSendLocation;

  /// 发起通话（false 语音 / true 视频）；群聊场景不传则不显示通话入口。
  final void Function(bool video)? onStartCall;

  final int replyToId;
  final String? replyName;
  final String? replyPreview;
  final VoidCallback? onCancelReply;

  @override
  State<ChatInputBar> createState() => _ChatInputBarState();
}

class _ChatInputBarState extends State<ChatInputBar> {
  static const List<String> _emojis = [
    '😀', '😁', '😂', '🤣', '😊', '😍', '😘', '😎', '🤔', '😅', '😭', '😡',
    '😴', '🥰', '😳', '🙄', '👍', '👌', '🙏', '👏', '💪', '🤝', '❤️', '💔',
    '🎉', '🌹', '🍺', '☕', '🎂', '🐶', '🐱', '🚀', '✨', '💯', '🔥', '⭐',
  ];

  final _ctrl = TextEditingController();
  final _focusNode = FocusNode();
  bool _hasText = false;
  bool _sending = false;
  bool _busyUpload = false;
  bool _showEmoji = false;
  bool _showMore = false;

  /// 语音输入模式（显示「按住 说话」按钮）。
  bool _voiceMode = false;
  bool _recording = false;
  int _recordSeconds = 0;
  Timer? _recordTimer;
  Future<void>? _pendingStart;

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(_onTextChanged);
    _focusNode.addListener(_onFocusChanged);
  }

  void _onTextChanged() {
    final has = _ctrl.text.trim().isNotEmpty;
    if (has != _hasText && mounted) {
      setState(() => _hasText = has);
    }
  }

  void _onFocusChanged() {
    if (_focusNode.hasFocus && (_showMore || _showEmoji) && mounted) {
      setState(() {
        _showMore = false;
        _showEmoji = false;
      });
    }
  }

  @override
  void dispose() {
    _ctrl.removeListener(_onTextChanged);
    _focusNode.removeListener(_onFocusChanged);
    _focusNode.dispose();
    _recordTimer?.cancel();
    if (_recording) {
      unawaited(stopVoiceRecord().then((_) {}, onError: (_) {}));
    }
    _ctrl.dispose();
    super.dispose();
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _sendText() async {
    final text = _ctrl.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() {
      _sending = true;
      _showMore = false;
    });
    _ctrl.clear();
    try {
      await widget.onSendText(text, widget.replyToId);
    } on ApiException catch (e) {
      if (mounted) {
        _ctrl.text = text;
        _snack(e.message);
      }
    } catch (_) {
      if (mounted) {
        _ctrl.text = text;
        _snack('发送失败，请重试');
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  // ---------------- 语音（按住说话） ----------------

  Future<void> _startRecord() async {
    if (_recording || _busyUpload || _pendingStart != null) return;
    final future = _doStartRecord();
    _pendingStart = future;
    try {
      await future;
    } finally {
      if (identical(_pendingStart, future)) _pendingStart = null;
    }
  }

  Future<void> _doStartRecord() async {
    try {
      await startVoiceRecord();
      if (!mounted) {
        unawaited(stopVoiceRecord().then((_) {}, onError: (_) {}));
        return;
      }
      setState(() {
        _recording = true;
        _recordSeconds = 0;
      });
      _recordTimer?.cancel();
      _recordTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() => _recordSeconds++);
        if (_recordSeconds >= 60) {
          unawaited(_finishRecord(send: true));
        }
      });
    } on PlatformException catch (e) {
      _snack(e.code == 'record'
          ? (Platform.isWindows
              ? '无法开始录音：请在 Windows「设置 → 隐私和安全性 → 麦克风」中打开「允许桌面应用访问麦克风」'
              : '无法开始录音，请检查麦克风权限')
          : (e.message ?? '无法开始录音'));
    } catch (_) {
      _snack('无法开始录音');
    }
  }

  Future<void> _cancelRecord() async {
    _recordTimer?.cancel();
    _recordTimer = null;
    if (!_recording) return;
    setState(() => _recording = false);
    try {
      await stopVoiceRecord();
    } catch (_) {
      // 忽略
    }
  }

  Future<void> _finishRecord({required bool send}) async {
    // 如果刚开始（onLongPressStart 还没返回）就松手了，等启动完成再停止录音
    final pending = _pendingStart;
    if (pending != null) {
      try {
        await pending;
      } catch (_) {
        // ignore
      }
    }
    if (!_recording) return;
    _recordTimer?.cancel();
    _recordTimer = null;
    setState(() => _recording = false);
    try {
      final rec = await stopVoiceRecord();
      if (!send || rec == null) return;
      if (rec.durationSec < 1) {
        _snack('说话时间太短');
        return;
      }
      setState(() => _busyUpload = true);
      final f = await appState.api.uploadFile(rec.bytes, rec.name);
      await widget.onSendVoice(f.id, rec.durationSec);
    } on ApiException catch (e) {
      _snack(e.message);
    } on PlatformException catch (e) {
      _snack(e.message ?? '录音失败');
    } on UnsupportedError catch (e) {
      _snack(e.message ?? '当前平台暂不支持录音');
    } catch (_) {
      _snack('发送失败，请重试');
    } finally {
      if (mounted) setState(() => _busyUpload = false);
    }
  }

  // ---------------- 拍照 / 图片 / 文件 / 位置 / 通话 ----------------

  Future<void> _takePhotoAndUpload() async {
    if (_busyUpload) return;
    setState(() => _busyUpload = true);
    try {
      final bytes = await takePhotoFile();
      if (bytes == null) return;
      if (bytes.isEmpty) {
        _snack('照片为空');
        return;
      }
      if (bytes.length > 10 * 1024 * 1024) {
        _snack('图片不能超过 10MB');
        return;
      }
      final mime = guessImageMime(bytes) ?? 'image/jpeg';
      final ext = mime.split('/').last.replaceAll('jpeg', 'jpg');
      final f = await appState.api.uploadFile(
        bytes,
        'photo_${DateTime.now().millisecondsSinceEpoch}.$ext',
        contentType: mime,
      );
      await widget.onSendAttachment(f.id, 'image');
    } on ApiException catch (e) {
      _snack(e.message);
    } on PlatformException catch (e) {
      _snack(e.message ?? '拍照失败');
    } on UnsupportedError catch (e) {
      _snack(e.message ?? '当前平台暂不支持拍照');
    } catch (_) {
      _snack('拍照失败，请重试');
    } finally {
      if (mounted) setState(() => _busyUpload = false);
    }
  }

  Future<void> _pickAndUpload(bool image) async {
    if (_busyUpload) return;
    setState(() => _busyUpload = true);
    try {
      int fileId;
      String kind;
      if (image) {
        final bytes = await pickImageFile();
        if (bytes == null) return;
        if (bytes.length > 10 * 1024 * 1024) {
          _snack('图片不能超过 10MB');
          return;
        }
        final mime = guessImageMime(bytes);
        if (mime == null) {
          _snack('仅支持 PNG / JPEG / GIF / WebP 图片');
          return;
        }
        final ext = mime.split('/').last.replaceAll('jpeg', 'jpg');
        final f = await appState.api.uploadFile(bytes, 'image.$ext',
            contentType: mime);
        fileId = f.id;
        kind = 'image';
      } else {
        final picked = await pickAnyFile();
        if (picked == null) return;
        if (picked.bytes.length > 20 * 1024 * 1024) {
          _snack('文件不能超过 20MB');
          return;
        }
        final f = await appState.api.uploadFile(picked.bytes, picked.name);
        fileId = f.id;
        kind = 'file';
      }
      await widget.onSendAttachment(fileId, kind);
    } on ApiException catch (e) {
      _snack(e.message);
    } on PlatformException catch (e) {
      if (e.code == 'too_large') {
        _snack('文件太大（图片≤10MB，文件≤20MB）');
      } else {
        _snack(e.message ?? '选择文件失败');
      }
    } on UnsupportedError catch (e) {
      _snack(e.message ?? '当前平台暂不支持选择文件');
    } catch (_) {
      _snack('发送失败，请重试');
    } finally {
      if (mounted) setState(() => _busyUpload = false);
    }
  }

  Future<void> _pickLocation() async {
    final send = widget.onSendLocation;
    if (send == null) return;
    setState(() => _showMore = false);
    final loc = await Navigator.of(context).push<LocationInfo>(
      MaterialPageRoute(builder: (_) => const LocationPickerPage()),
    );
    if (loc == null || !mounted) return;
    final content = jsonEncode({
      'lat': loc.lat,
      'lng': loc.lng,
      'name': loc.name,
      'address': loc.address,
    });
    try {
      await send(content, widget.replyToId);
    } on ApiException catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack('发送失败，请重试');
    }
  }

  void _insertEmoji(String emoji) {
    final text = _ctrl.text;
    final sel = _ctrl.selection;
    final start = sel.isValid ? sel.start.clamp(0, text.length) : text.length;
    final end = sel.isValid ? sel.end.clamp(0, text.length) : text.length;
    final newText = text.replaceRange(start, end, emoji);
    _ctrl.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: start + emoji.length),
    );
  }

  void _toggleVoiceMode() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _voiceMode = !_voiceMode;
      _showEmoji = false;
      _showMore = false;
    });
  }

  void _toggleMore() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _showMore = !_showMore;
      _showEmoji = false;
    });
  }

  void _toggleEmoji() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _showEmoji = !_showEmoji;
      _showMore = false;
    });
  }

  Widget _compactIcon({
    required IconData icon,
    required VoidCallback? onPressed,
    String? tooltip,
  }) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon, size: 22),
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints(minWidth: 38, minHeight: 38),
    );
  }

  Widget _buildMorePanel() {
    final items = <_MoreAction>[
      _MoreAction('album', Icons.photo_outlined, '相册', () {
        setState(() => _showMore = false);
        _pickAndUpload(true);
      }),
      if (Platform.isAndroid || Platform.isWindows)
        _MoreAction('camera', Icons.photo_camera_outlined, '拍照', () {
          setState(() => _showMore = false);
          _takePhotoAndUpload();
        }),
      if (widget.onStartCall != null)
        _MoreAction('voice_call', Icons.call_outlined, '语音通话', () {
          setState(() => _showMore = false);
          widget.onStartCall!(false);
        }),
      if (widget.onStartCall != null)
        _MoreAction('video_call', Icons.videocam_outlined, '视频通话', () {
          setState(() => _showMore = false);
          widget.onStartCall!(true);
        }),
      if (widget.onSendLocation != null)
        _MoreAction('location', Icons.location_on_outlined, '位置', _pickLocation),
      _MoreAction('file', Icons.insert_drive_file_outlined, '文件', () {
        setState(() => _showMore = false);
        _pickAndUpload(false);
      }),
    ];
    return Container(
      width: double.infinity,
      color: const Color(0xFFF0F0F0),
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 18),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: GridView.builder(
            shrinkWrap: true,
            padding: EdgeInsets.zero,
        physics: const NeverScrollableScrollPhysics(),
        itemCount: items.length,
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 4,
          mainAxisSpacing: 10,
          crossAxisSpacing: 8,
          childAspectRatio: 0.92,
        ),
            itemBuilder: (context, i) {
              final it = items[i];
              return InkWell(
                key: ValueKey('more-${it.id}'),
                borderRadius: BorderRadius.circular(8),
                onTap: it.onTap,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      width: 54,
                      height: 54,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: const Color(0xFFE3E3E3)),
                      ),
                      child: Icon(it.icon,
                          size: 28, color: const Color(0xFF333333)),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      it.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 12, color: Color(0xFF333333)),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hasReply =
        widget.replyPreview != null && widget.replyPreview!.isNotEmpty;
    return Container(
      color: const Color(0xFFF7F7F7),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (hasReply)
              Container(
                width: double.infinity,
                color: const Color(0xFFEDEDED),
                padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
                child: Row(
                  children: [
                    const Icon(Icons.format_quote,
                        size: 16, color: Colors.grey),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '回复 ${widget.replyName ?? ''}：${widget.replyPreview}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style:
                            const TextStyle(fontSize: 12, color: Colors.black54),
                      ),
                    ),
                    IconButton(
                      tooltip: '取消引用',
                      visualDensity: VisualDensity.compact,
                      icon:
                          const Icon(Icons.close, size: 18, color: Colors.grey),
                      onPressed: widget.onCancelReply,
                    ),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 8, 6, 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  _compactIcon(
                    tooltip: _voiceMode ? '切换文字输入' : '语音消息',
                    onPressed: _toggleVoiceMode,
                    icon: _voiceMode
                        ? Icons.keyboard_outlined
                        : Icons.volume_up_outlined,
                  ),
                  Expanded(
                    child: _voiceMode
                        ? _buildHoldToTalk()
                        : TextField(
                            controller: _ctrl,
                            focusNode: _focusNode,
                            minLines: 1,
                            maxLines: 4,
                            textInputAction: TextInputAction.send,
                            onSubmitted: (_) => _sendText(),
                            decoration: InputDecoration(
                              hintText: '输入消息…',
                              filled: true,
                              fillColor: Colors.white,
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 9),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(18),
                                borderSide: BorderSide.none,
                              ),
                            ),
                          ),
                  ),
                  const SizedBox(width: 4),
                  _compactIcon(
                    tooltip: '表情',
                    onPressed: _toggleEmoji,
                    icon: _showEmoji
                        ? Icons.keyboard_outlined
                        : Icons.sentiment_satisfied_alt_outlined,
                  ),
                  // 没有文字（或语音模式）时显示 +（展开功能面板）；有文字时显示发送按钮
                  if (_voiceMode || !_hasText)
                    Builder(
                      builder: (btnCtx) => _busyUpload
                          ? const SizedBox(
                              width: 38,
                              height: 38,
                              child: Center(
                                child: SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2),
                                ),
                              ),
                            )
                          : _compactIcon(
                              tooltip: '更多功能',
                              onPressed: _toggleMore,
                              icon: Icons.add_circle_outline,
                            ),
                    )
                  else
                    FilledButton(
                      onPressed: _sending ? null : _sendText,
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF0067C0),
                        minimumSize: const Size(52, 36),
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18),
                        ),
                        textStyle: const TextStyle(fontSize: 14),
                      ),
                      child: _sending
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Text('发送'),
                    ),
                ],
              ),
            ),
            if (_showEmoji)
              Container(
                height: 170,
                width: double.infinity,
                color: const Color(0xFFF0F0F0),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: GridView.count(
                  crossAxisCount: 9,
                  mainAxisSpacing: 2,
                  crossAxisSpacing: 2,
                  children: _emojis
                      .map((e) => InkWell(
                            onTap: () => _insertEmoji(e),
                            child: Center(
                              child: Text(e, style: const TextStyle(fontSize: 22)),
                            ),
                          ))
                      .toList(),
                ),
              ),
            if (_showMore) _buildMorePanel(),
          ],
        ),
      ),
    );
  }

  Widget _buildHoldToTalk() {
    return GestureDetector(
      onTap: () => _snack('按住按钮开始说话'),
      onLongPressStart: (_) => _startRecord(),
      onLongPressEnd: (_) => _finishRecord(send: true),
      onLongPressCancel: () => _cancelRecord(),
      child: Container(
        height: 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: _recording ? const Color(0xFFDCE9F7) : Colors.white,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: _recording
                ? const Color(0xFF0067C0)
                : const Color(0xFFD1D1D1),
          ),
        ),
        child: Text(
          _recording ? '松开发送 $_recordSeconds 秒' : '按住 说话',
          style: const TextStyle(fontSize: 14, color: Color(0xFF333333)),
        ),
      ),
    );
  }
}
