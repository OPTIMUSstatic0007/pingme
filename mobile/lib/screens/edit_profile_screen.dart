import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:permission_handler/permission_handler.dart';

import '../services/auth/auth_service.dart';
import '../ui/avatar_images.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

/// Change your photo, name, about line and username.
class EditProfileScreen extends StatefulWidget {
  const EditProfileScreen({super.key, required this.auth, this.pickImage});

  final AuthService auth;

  /// Injected in tests; the app uses the phone's gallery/camera.
  final Future<Uint8List?> Function(ImageSource source)? pickImage;

  @override
  State<EditProfileScreen> createState() => _EditProfileScreenState();
}

class _EditProfileScreenState extends State<EditProfileScreen> {
  static const aboutSuggestions = ['Available', 'Busy', 'At work', 'Sleeping 😴', 'Urgent calls only'];

  late final PingMeUser _start = widget.auth.user!;
  late final _name = TextEditingController(text: _start.displayName ?? '');
  late final _about = TextEditingController(text: _start.about ?? '');
  late final _username = TextEditingController(text: _start.username);
  bool _saving = false;
  bool _photoBusy = false;
  String? _usernameError;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _about.dispose();
    _username.dispose();
    super.dispose();
  }

  Future<Uint8List?> _pick(ImageSource source) async {
    if (widget.pickImage != null) return widget.pickImage!(source);
    if (source == ImageSource.camera && !(await Permission.camera.request()).isGranted) {
      _snack('Allow the camera in Settings to take a photo');
      return null;
    }
    // Small and square-ish: avatars are at most a few hundred pixels.
    final file = await ImagePicker().pickImage(source: source, maxWidth: 512, maxHeight: 512, imageQuality: 82);
    return file?.readAsBytes();
  }

  Future<void> _changePhoto() async {
    final hasPhoto = widget.auth.user?.avatarUrl != null;
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Choose from gallery'),
              onTap: () => Navigator.pop(context, 'gallery'),
            ),
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('Take a photo'),
              onTap: () => Navigator.pop(context, 'camera'),
            ),
            if (hasPhoto)
              ListTile(
                leading: Icon(Icons.delete_outline_rounded, color: Theme.of(context).colorScheme.error),
                title: Text('Remove photo', style: TextStyle(color: Theme.of(context).colorScheme.error)),
                onTap: () => Navigator.pop(context, 'remove'),
              ),
            const SizedBox(height: Space.sm),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;
    setState(() => _photoBusy = true);
    try {
      if (choice == 'remove') {
        await widget.auth.removeAvatar();
      } else {
        final bytes = await _pick(choice == 'camera' ? ImageSource.camera : ImageSource.gallery);
        if (bytes == null) return;
        await widget.auth.setAvatar(bytes);
        final url = widget.auth.user?.avatarUrl;
        if (url != null) AvatarImages.instance.put(url, bytes); // no re-download
        HapticFeedback.lightImpact();
      }
    } on AuthFailure catch (e) {
      _snack(e.message);
    } catch (e) {
      _snack('Could not change the photo');
    } finally {
      if (mounted) setState(() => _photoBusy = false);
    }
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final about = _about.text.trim();
    final username = _username.text.trim().replaceFirst('@', '');
    if (!RegExp(r'^[A-Za-z0-9_.]{3,50}$').hasMatch(username)) {
      setState(() => _usernameError = '3 to 50 letters, numbers, _ or .');
      return;
    }
    setState(() {
      _saving = true;
      _usernameError = null;
      _error = null;
    });
    try {
      await widget.auth.updateProfile(
        displayName: name.isNotEmpty && name != (_start.displayName ?? '') ? name : null,
        about: about != (_start.about ?? '') ? about : null,
        username: username != _start.username ? username : null,
      );
      if (mounted) Navigator.of(context).pop();
    } on AuthFailure catch (e) {
      if (!mounted) return;
      setState(() {
        if (e.message.toLowerCase().contains('username')) {
          _usernameError = e.message;
        } else {
          _error = e.message;
        }
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _snack(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Edit profile'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: Space.sm),
            child: TextButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('Save'),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(Space.xl, Space.lg, Space.xl, Space.xxl),
        children: [
          Center(
            child: ListenableBuilder(
              listenable: widget.auth,
              builder: (context, _) {
                final user = widget.auth.user;
                return GestureDetector(
                  onTap: _photoBusy ? null : _changePhoto,
                  child: Stack(
                    children: [
                      Avatar(name: user?.name ?? '', size: 112, imageUrl: user?.avatarUrl),
                      if (_photoBusy)
                        const Positioned.fill(
                          child: DecoratedBox(
                            decoration: BoxDecoration(shape: BoxShape.circle, color: Colors.black38),
                            child: Center(child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.5)),
                          ),
                        ),
                      Positioned(
                        right: 0,
                        bottom: 0,
                        child: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: scheme.primary,
                            shape: BoxShape.circle,
                            border: Border.all(color: scheme.surface, width: 3),
                          ),
                          child: Icon(Icons.photo_camera_rounded, size: 18, color: scheme.onPrimary),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: Space.sm),
          Center(
            child: TextButton(
              onPressed: _photoBusy ? null : _changePhoto,
              child: const Text('Change photo'),
            ),
          ),
          const SizedBox(height: Space.lg),
          _Label('Name'),
          TextField(
            controller: _name,
            maxLength: 100,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(hintText: 'Your name', counterText: ''),
          ),
          const SizedBox(height: Space.lg),
          _Label('About'),
          TextField(
            controller: _about,
            maxLength: 140,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(hintText: 'A short status, e.g. Available'),
          ),
          Wrap(
            spacing: Space.sm,
            runSpacing: Space.xs,
            children: [
              for (final s in aboutSuggestions)
                ActionChip(
                  label: Text(s),
                  onPressed: () => setState(() => _about.text = s),
                ),
            ],
          ),
          const SizedBox(height: Space.xl),
          _Label('Username'),
          TextField(
            controller: _username,
            autocorrect: false,
            maxLength: 50,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.alternate_email_rounded),
              counterText: '',
              errorText: _usernameError,
            ),
          ),
          const SizedBox(height: Space.xs),
          Text(
            'Friends find you by your username.',
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
          if (_error != null) ...[
            const SizedBox(height: Space.lg),
            Text(_error!, style: TextStyle(color: scheme.error)),
          ],
        ],
      ),
    );
  }
}

class _Label extends StatelessWidget {
  const _Label(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: Space.sm, left: Space.xs),
        child: Text(text, style: Theme.of(context).textTheme.labelLarge),
      );
}
