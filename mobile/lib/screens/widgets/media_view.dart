import 'dart:io';

import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';

import '../../services/chat/chat_models.dart';
import '../../services/chat/chat_store.dart';

/// A photo or PDF inside a chat bubble.
///
/// The file is downloaded as soon as the bubble is shown (the server keeps
/// it for 48 hours only), checked against the hash the sender signed, and
/// kept on the phone.
class MediaView extends StatefulWidget {
  const MediaView({super.key, required this.message, required this.store, required this.mine});

  final ChatMessage message;
  final ChatStore store;
  final bool mine;

  @override
  State<MediaView> createState() => _MediaViewState();
}

class _MediaViewState extends State<MediaView> {
  String? _path;
  bool _looking = false;

  MediaInfo get _media => widget.message.media!;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(MediaView old) {
    super.didUpdateWidget(old);
    // The upload finished, or the copy moved: look again.
    if (_path == null || _path != _media.localPath) _resolve();
  }

  Future<void> _resolve() async {
    if (_looking) return;
    _looking = true;
    final path = await widget.store.mediaPath(widget.message);
    _looking = false;
    if (mounted && path != _path) setState(() => _path = path);
  }

  void _open() {
    final path = _path;
    if (path == null) {
      _resolve();
      return;
    }
    if (_media.isImage) {
      Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => PhotoViewer(path: path, caption: widget.message.content),
      ));
    } else {
      OpenFilex.open(path, type: 'application/pdf').then((result) {
        if (result.type != ResultType.done && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('No app on this phone can open PDFs.')),
          );
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final message = widget.message;
    final busy = store.isUploading(message) || store.isDownloading(message) || (_path == null && _looking);
    final error = _path == null ? store.mediaError(message) : null;
    return GestureDetector(
      onTap: _open,
      child: _media.isImage ? _photo(busy, error) : _pdf(busy, error),
    );
  }

  Widget _photo(bool busy, String? error) {
    final width = MediaQuery.sizeOf(context).width * 0.62;
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: SizedBox(
        width: width,
        height: _path == null ? width * 0.75 : null,
        child: Stack(
          alignment: Alignment.center,
          children: [
            if (_path != null)
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: width * 1.35),
                child: Image.file(
                  File(_path!),
                  key: ValueKey(_path),
                  width: width,
                  fit: BoxFit.cover,
                  cacheWidth: 1080,
                  semanticLabel: 'Photo',
                  errorBuilder: (_, __, ___) => _placeholder(Icons.broken_image_outlined, "Couldn't show this photo"),
                ),
              )
            else
              _placeholder(Icons.image_outlined, error),
            if (busy)
              Container(
                decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.35), shape: BoxShape.circle),
                padding: const EdgeInsets.all(10),
                child: const SizedBox(
                  width: 26,
                  height: 26,
                  child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _placeholder(IconData icon, String? error) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      color: widget.mine ? Colors.white.withValues(alpha: 0.14) : scheme.surfaceContainerHighest,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 36, color: widget.mine ? Colors.white70 : scheme.onSurfaceVariant),
          if (error != null) ...[
            const SizedBox(height: 6),
            Text(
              error,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: widget.mine ? Colors.white : scheme.onSurfaceVariant),
            ),
          ],
        ],
      ),
    );
  }

  Widget _pdf(bool busy, String? error) {
    final scheme = Theme.of(context).colorScheme;
    final fg = widget.mine ? Colors.white : scheme.onSurface;
    final sub = widget.mine ? Colors.white.withValues(alpha: 0.8) : scheme.onSurfaceVariant;
    return Container(
      constraints: const BoxConstraints(minWidth: 200, maxWidth: 280),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: widget.mine ? Colors.white.withValues(alpha: 0.16) : scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 36,
            height: 36,
            child: busy
                ? Padding(
                    padding: const EdgeInsets.all(6),
                    child: CircularProgressIndicator(strokeWidth: 2.5, color: fg),
                  )
                : Icon(Icons.picture_as_pdf_rounded, size: 34, color: widget.mine ? Colors.white : scheme.error),
          ),
          const SizedBox(width: 10),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _media.name ?? 'Document.pdf',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: fg, fontWeight: FontWeight.w600, fontSize: 14.5),
                ),
                const SizedBox(height: 2),
                Text(
                  error ?? 'PDF · ${formatBytes(_media.size)}',
                  style: TextStyle(color: sub, fontSize: 12),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// "340 KB", "2.4 MB".
String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

/// A photo on its own, full screen; pinch to zoom.
class PhotoViewer extends StatelessWidget {
  const PhotoViewer({super.key, required this.path, this.caption = ''});

  final String path;
  final String caption;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        elevation: 0,
      ),
      body: Column(
        children: [
          Expanded(
            child: InteractiveViewer(
              maxScale: 5,
              child: Center(child: Image.file(File(path), semanticLabel: 'Photo')),
            ),
          ),
          if (caption.isNotEmpty)
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(caption, style: const TextStyle(color: Colors.white, fontSize: 15)),
              ),
            ),
        ],
      ),
    );
  }
}
