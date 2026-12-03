import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/auth/auth_service.dart';
import '../services/call/call_controller.dart';
import '../services/chat/chat_store.dart';
import '../services/realtime/realtime_service.dart';
import '../ui/theme.dart';
import 'calls_screen.dart';
import 'chat_list_screen.dart';
import 'you_screen.dart';

/// Signed-in home: Chats, Calls and You tabs.
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.auth,
    required this.realtime,
    required this.store,
    required this.calls,
    this.onSignOut,
  });

  final AuthService auth;
  final RealtimeService realtime;
  final ChatStore store;
  final CallController calls;
  final Future<void> Function()? onSignOut;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _tab = 0;
  int _callsVisit = 0; // reloads the call list each time the tab opens

  Future<void> _signOut() async {
    if (widget.onSignOut != null) {
      await widget.onSignOut!();
    } else {
      await widget.realtime.stop();
      await widget.auth.signOut();
    }
  }

  void _select(int tab) {
    if (tab == _tab) return;
    HapticFeedback.selectionClick();
    setState(() {
      _tab = tab;
      if (tab == 1) _callsVisit++;
    });
  }

  @override
  Widget build(BuildContext context) {
    final body = switch (_tab) {
      0 => ChatListScreen(
          auth: widget.auth,
          realtime: widget.realtime,
          store: widget.store,
          calls: widget.calls,
        ),
      1 => CallsScreen(key: ValueKey(_callsVisit), auth: widget.auth, calls: widget.calls),
      _ => YouScreen(auth: widget.auth, realtime: widget.realtime, onSignOut: _signOut),
    };

    return Scaffold(
      body: AnimatedSwitcher(duration: Motion.fast, child: KeyedSubtree(key: ValueKey(_tab), child: body)),
      bottomNavigationBar: ListenableBuilder(
        listenable: widget.store,
        builder: (context, _) {
          final unreadChats = widget.store.conversations.where((c) => c.unreadCount > 0).length;
          return NavigationBar(
            selectedIndex: _tab,
            onDestinationSelected: _select,
            destinations: [
              NavigationDestination(
                icon: Badge(
                  isLabelVisible: unreadChats > 0,
                  label: Text('$unreadChats'),
                  child: const Icon(Icons.chat_bubble_outline_rounded),
                ),
                selectedIcon: Badge(
                  isLabelVisible: unreadChats > 0,
                  label: Text('$unreadChats'),
                  child: const Icon(Icons.chat_bubble_rounded),
                ),
                label: 'Chats',
              ),
              const NavigationDestination(
                icon: Icon(Icons.call_outlined),
                selectedIcon: Icon(Icons.call_rounded),
                label: 'Calls',
              ),
              const NavigationDestination(
                icon: Icon(Icons.person_outline_rounded),
                selectedIcon: Icon(Icons.person_rounded),
                label: 'You',
              ),
            ],
          );
        },
      ),
    );
  }
}
