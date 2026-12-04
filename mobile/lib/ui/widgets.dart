import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'avatar_images.dart';

import 'theme.dart';

/// Round avatar: the profile photo when there is one, else the person's
/// initials on a colour picked from their name.
/// Round group picture: a people icon on the brand gradient.
class GroupAvatar extends StatelessWidget {
  const GroupAvatar({super.key, this.size = 48});

  final double size;

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: const BoxDecoration(shape: BoxShape.circle, gradient: Brand.gradient),
        child: Icon(Icons.groups_rounded, color: Colors.white, size: size * 0.55),
      );
}

/// A steady colour per person, for names above group messages.
Color personColor(String userId, Brightness brightness) {
  const light = [Color(0xFF0E7C5A), Color(0xFF1565C0), Color(0xFFAD1457), Color(0xFF6A1B9A),
    Color(0xFFE65100), Color(0xFF00838F), Color(0xFF5D4037), Color(0xFF2E7D32)];
  const dark = [Color(0xFF5FD3A6), Color(0xFF82B1FF), Color(0xFFFF80AB), Color(0xFFCE93D8),
    Color(0xFFFFB74D), Color(0xFF80DEEA), Color(0xFFBCAAA4), Color(0xFFA5D6A7)];
  final palette = brightness == Brightness.dark ? dark : light;
  return palette[userId.codeUnits.fold(0, (a, b) => a + b) % palette.length];
}

class Avatar extends StatefulWidget {
  const Avatar({super.key, required this.name, this.size = 48, this.online = false, this.imageUrl});

  final String name;
  final double size;

  /// Small green dot in the corner.
  final bool online;

  /// Server path of the profile photo (PingMeUser.avatarUrl).
  final String? imageUrl;

  static String initials(String name) {
    final parts = name.trim().split(RegExp(r'[\s._-]+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    final first = parts.first.characters.first;
    final second = parts.length > 1 ? parts[1].characters.first : '';
    return (first + second).toUpperCase();
  }

  @override
  State<Avatar> createState() => _AvatarState();
}

class _AvatarState extends State<Avatar> {
  Uint8List? _photo;

  @override
  void initState() {
    super.initState();
    _loadPhoto();
  }

  @override
  void didUpdateWidget(Avatar old) {
    super.didUpdateWidget(old);
    if (old.imageUrl != widget.imageUrl) _loadPhoto();
  }

  void _loadPhoto() {
    final url = widget.imageUrl;
    _photo = url == null ? null : AvatarImages.instance.cached(url);
    if (url == null || _photo != null) return;
    AvatarImages.instance.load(url).then((bytes) {
      if (mounted && bytes != null && widget.imageUrl == url) setState(() => _photo = bytes);
    });
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.size;
    final key = widget.name.trim().toLowerCase();
    final hash = key.codeUnits.fold<int>(0, (h, c) => (h * 31 + c) & 0x7fffffff);
    final (a, b) = Brand.avatarPairs[hash % Brand.avatarPairs.length];
    final Widget circle = _photo != null
        ? ClipOval(
            child: Image.memory(
              _photo!,
              width: size,
              height: size,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (_, __, ___) => SizedBox(width: size, height: size),
            ),
          )
        : Container(
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [a, b]),
            ),
            child: Text(
              Avatar.initials(widget.name),
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
                fontSize: size * 0.36,
                letterSpacing: 0.5,
              ),
            ),
          );
    if (!widget.online) return ExcludeSemantics(child: circle);
    final dot = size * 0.28;
    return ExcludeSemantics(
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(
          children: [
            circle,
            Positioned(
              right: 0,
              bottom: 0,
              child: Container(
                width: dot,
                height: dot,
                decoration: BoxDecoration(
                  color: Brand.green,
                  shape: BoxShape.circle,
                  border: Border.all(color: Theme.of(context).colorScheme.surface, width: 2),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Friendly "nothing here yet" block with an icon, a line of help and an
/// optional action.
class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.action,
  });

  final IconData icon;
  final String title;
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Space.xxl, vertical: Space.xxl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 88,
            height: 88,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: scheme.primary.withValues(alpha: 0.12),
            ),
            child: Icon(icon, size: 40, color: scheme.primary),
          ),
          const SizedBox(height: Space.xl),
          Text(title, style: theme.textTheme.titleLarge, textAlign: TextAlign.center),
          const SizedBox(height: Space.sm),
          Text(
            message,
            style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            textAlign: TextAlign.center,
          ),
          if (action != null) ...[const SizedBox(height: Space.xl), action!],
        ],
      ),
    );
  }
}

/// Small rounded counter, e.g. unread messages.
class CountPill extends StatelessWidget {
  const CountPill({super.key, required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      constraints: const BoxConstraints(minWidth: 22),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(color: scheme.primary, borderRadius: BorderRadius.circular(Radii.pill)),
      child: Text(
        count > 99 ? '99+' : '$count',
        textAlign: TextAlign.center,
        style: TextStyle(color: scheme.onPrimary, fontSize: 12, fontWeight: FontWeight.w700),
      ),
    );
  }
}

/// Section heading used in lists and settings.
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.xl, Space.lg, Space.sm),
      child: Text(
        text.toUpperCase(),
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.1,
        ),
      ),
    );
  }
}
