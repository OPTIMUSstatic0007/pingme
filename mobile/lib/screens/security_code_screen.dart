import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/auth/auth_service.dart';
import '../services/identity/identity.dart';
import '../services/identity/identity_crypto.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

/// Shows the security code you share with [user]. If both of you see the
/// same 60 digits, your phones have each other's real keys and nobody in
/// between (not even the server) can pretend to be either of you.
class SecurityCodeScreen extends StatelessWidget {
  const SecurityCodeScreen({super.key, required this.user, this.identity});

  final PingMeUser user;

  /// Injected in tests.
  final Identity? identity;

  @override
  Widget build(BuildContext context) {
    final identity = this.identity ?? Identity.instance;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Security code')),
      body: ListenableBuilder(
        listenable: identity,
        builder: (context, _) {
          final code = identity.safetyNumberWith(user);
          if (code == null) {
            return EmptyState(
              icon: Icons.lock_clock_outlined,
              title: 'No security code yet',
              message: identity.myPublicKey == null
                  ? 'Your phone is still setting up its key. Try again in a moment.'
                  : '${user.name} needs to update PingMe first. The code appears once their app has a key.',
            );
          }
          final verified = identity.isVerified(user.id);
          final groups = safetyNumberGroups(code);
          return ListView(
            padding: const EdgeInsets.fromLTRB(Space.xl, Space.lg, Space.xl, Space.xxl),
            children: [
              Center(child: Avatar(name: user.name, size: 72, imageUrl: user.avatarUrl)),
              const SizedBox(height: Space.md),
              Text(
                'You and ${user.name}',
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: Space.xl),
              Card(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: Space.xl, horizontal: Space.lg),
                  child: GestureDetector(
                    onLongPress: () {
                      Clipboard.setData(ClipboardData(text: groups.join(' ')));
                      ScaffoldMessenger.of(context)
                          .showSnackBar(const SnackBar(content: Text('Security code copied')));
                    },
                    child: Semantics(
                      label: 'Security code: ${groups.join(', ')}',
                      child: ExcludeSemantics(
                        child: Wrap(
                          alignment: WrapAlignment.center,
                          spacing: Space.lg,
                          runSpacing: Space.md,
                          children: [
                            for (final g in groups)
                              Text(
                                g,
                                key: ValueKey('code-$g'),
                                style: theme.textTheme.titleLarge?.copyWith(
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                  letterSpacing: 1.5,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: Space.lg),
              Text(
                'Compare these numbers with the ones on ${user.name}\'s phone, in person or on a call. '
                'If they match, your messages really come from each other. '
                'Every message is signed with a key that never leaves the phone.',
                style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: Space.lg),
              Card(
                clipBehavior: Clip.antiAlias,
                child: SwitchListTile(
                  secondary: Icon(
                    verified ? Icons.verified_user_rounded : Icons.shield_outlined,
                    color: verified ? scheme.primary : scheme.onSurfaceVariant,
                  ),
                  title: const Text('Mark as verified'),
                  subtitle: Text(verified ? 'You checked this code' : 'Turn on after the numbers match'),
                  value: verified,
                  onChanged: (value) {
                    HapticFeedback.selectionClick();
                    identity.setVerified(user.id, value);
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
