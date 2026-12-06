import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/api/api_client.dart';
import '../services/auth/auth_service.dart';
import '../services/chat/chat_models.dart';
import '../services/chat/chat_store.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'widgets/delete_chat.dart';

String _nameOf(PingMeUser user) => user.displayName ?? user.username;

String _errorText(Object error, String fallback) {
  if (error is ApiException && error.message.isNotEmpty) return error.message;
  if (error is AuthFailure) return error.message;
  return fallback;
}

/// Pick people for a group: from your chats, or by username.
///
/// [title] given: it's the "New group" screen and asks for a name too;
/// otherwise it adds people to an existing group. Pops when done.
class GroupPeopleScreen extends StatefulWidget {
  const GroupPeopleScreen.create({super.key, required this.store})
      : conversationId = null,
        alreadyIn = const {};

  const GroupPeopleScreen.add({
    super.key,
    required this.store,
    required String this.conversationId,
    required this.alreadyIn,
  });

  final ChatStore store;

  /// null: making a new group.
  final String? conversationId;

  /// User ids already in the group (they're not offered).
  final Set<String> alreadyIn;

  bool get creating => conversationId == null;

  @override
  State<GroupPeopleScreen> createState() => _GroupPeopleScreenState();
}

class _GroupPeopleScreenState extends State<GroupPeopleScreen> {
  final _name = TextEditingController();
  final _username = TextEditingController();
  final _picked = <String, PingMeUser>{};
  final _found = <PingMeUser>[];
  bool _busy = false;
  bool _looking = false;

  ChatStore get store => widget.store;

  /// How many more people can be picked (the group includes you).
  int get _room => maxGroupMembers - (widget.creating ? 1 : widget.alreadyIn.length);

  List<PingMeUser> get _candidates {
    final seen = <String>{store.myId, ...widget.alreadyIn};
    final people = <PingMeUser>[];
    for (final user in [
      ..._found,
      for (final chat in store.conversations)
        if (chat.otherUser != null) chat.otherUser!,
    ]) {
      if (seen.add(user.id)) people.add(user);
    }
    return people;
  }

  @override
  void dispose() {
    _name.dispose();
    _username.dispose();
    super.dispose();
  }

  void _toggle(PingMeUser user) {
    HapticFeedback.selectionClick();
    setState(() {
      if (_picked.remove(user.id) == null) {
        if (_picked.length >= _room) {
          _snack('A group can have up to $maxGroupMembers people');
          return;
        }
        _picked[user.id] = user;
      }
    });
  }

  Future<void> _lookup() async {
    final username = _username.text.trim().replaceFirst('@', '');
    if (username.isEmpty || _looking) return;
    setState(() => _looking = true);
    try {
      final user = await store.api.lookupUser(username);
      if (!mounted) return;
      if (user.id == store.myId) {
        _snack("That's you");
      } else if (widget.alreadyIn.contains(user.id)) {
        _snack('${_nameOf(user)} is already in the group');
      } else {
        _username.clear();
        setState(() => _found.insert(0, user));
        if (!_picked.containsKey(user.id)) _toggle(user);
      }
    } catch (e) {
      _snack(_errorText(e, 'Nobody with the username @$username'));
    } finally {
      if (mounted) setState(() => _looking = false);
    }
  }

  Future<void> _done() async {
    if (_picked.isEmpty || _busy) return;
    final title = _name.text.trim();
    if (widget.creating && title.isEmpty) {
      _snack('Give the group a name');
      return;
    }
    setState(() => _busy = true);
    try {
      final ids = _picked.keys.toList();
      if (widget.creating) {
        final id = await store.createGroup(title, ids);
        if (mounted) Navigator.of(context).pop(id);
      } else {
        await store.addGroupMembers(widget.conversationId!, ids);
        if (mounted) Navigator.of(context).pop(widget.conversationId);
      }
    } catch (e) {
      _snack(_errorText(e, widget.creating ? 'Could not make the group' : 'Could not add them'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final candidates = _candidates;
    final count = _picked.length + (widget.creating ? 1 : widget.alreadyIn.length);

    return Scaffold(
      appBar: AppBar(title: Text(widget.creating ? 'New group' : 'Add people')),
      floatingActionButton: _picked.isEmpty
          ? null
          : FloatingActionButton.extended(
              onPressed: _busy ? null : _done,
              icon: _busy
                  ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2.5))
                  : Icon(widget.creating ? Icons.check_rounded : Icons.person_add_alt_1_rounded),
              label: Text(widget.creating ? 'Create group' : 'Add ${_picked.length}'),
            ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 96),
        children: [
          if (widget.creating)
            Padding(
              padding: const EdgeInsets.fromLTRB(Space.lg, Space.sm, Space.lg, 0),
              child: Row(
                children: [
                  const GroupAvatar(size: 52),
                  const SizedBox(width: Space.md),
                  Expanded(
                    child: TextField(
                      controller: _name,
                      autofocus: true,
                      maxLength: 60,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: const InputDecoration(hintText: 'Group name', counterText: ''),
                    ),
                  ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.lg, 0),
            child: Text(
              '$count of $maxGroupMembers people${widget.creating ? ', you included' : ''}',
              style: theme.textTheme.labelLarge?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          if (_picked.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(Space.lg, Space.sm, Space.lg, 0),
              child: Wrap(
                spacing: Space.sm,
                runSpacing: Space.xs,
                children: [
                  for (final user in _picked.values)
                    InputChip(
                      avatar: Avatar(name: _nameOf(user), size: 24, imageUrl: user.avatarUrl),
                      label: Text(_nameOf(user)),
                      onDeleted: () => _toggle(user),
                    ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.lg, Space.sm),
            child: TextField(
              controller: _username,
              autocorrect: false,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _lookup(),
              decoration: InputDecoration(
                hintText: 'Add by username',
                prefixIcon: const Icon(Icons.alternate_email_rounded),
                suffixIcon: _looking
                    ? const Padding(
                        padding: EdgeInsets.all(14),
                        child: SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                      )
                    : IconButton(
                        tooltip: 'Find',
                        icon: const Icon(Icons.arrow_forward_rounded),
                        onPressed: _lookup,
                      ),
              ),
            ),
          ),
          if (candidates.isEmpty)
            Padding(
              padding: const EdgeInsets.all(Space.xl),
              child: Text(
                'People you chat with show up here. You can also add someone by their username.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              ),
            )
          else ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(Space.lg, Space.sm, Space.lg, Space.xs),
              child: Text('Your chats', style: theme.textTheme.titleSmall),
            ),
            for (final user in candidates)
              CheckboxListTile(
                value: _picked.containsKey(user.id),
                onChanged: (_) => _toggle(user),
                secondary: Avatar(name: _nameOf(user), size: 44, imageUrl: user.avatarUrl),
                title: Text(_nameOf(user), maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text('@${user.username}', maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
          ],
        ],
      ),
    );
  }
}

/// Group name, members and admins. Admins rename, add, remove and make
/// others admin; everyone can leave.
class GroupInfoScreen extends StatefulWidget {
  const GroupInfoScreen({super.key, required this.store, required this.conversationId});

  final ChatStore store;
  final String conversationId;

  @override
  State<GroupInfoScreen> createState() => _GroupInfoScreenState();
}

class _GroupInfoScreenState extends State<GroupInfoScreen> {
  ChatStore get store => widget.store;
  String get id => widget.conversationId;

  @override
  void initState() {
    super.initState();
    store.loadGroup(id);
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _run(Future<void> Function() action, String failed) async {
    try {
      await action();
    } catch (e) {
      _snack(_errorText(e, failed));
    }
  }

  Future<void> _rename(String current) async {
    final controller = TextEditingController(text: current);
    final title = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Group name'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 60,
          textCapitalization: TextCapitalization.sentences,
          onSubmitted: (v) => Navigator.of(context).pop(v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(context).pop(controller.text), child: const Text('Save')),
        ],
      ),
    );
    controller.dispose();
    final name = title?.trim() ?? '';
    if (name.isEmpty || name == current) return;
    await _run(() => store.renameGroup(id, name), 'Could not rename the group');
  }

  Future<void> _add(GroupDetail group) async {
    if (group.members.length >= maxGroupMembers) {
      _snack('This group is full ($maxGroupMembers people)');
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => GroupPeopleScreen.add(
          store: store,
          conversationId: id,
          alreadyIn: {for (final m in group.members) m.user.id},
        ),
      ),
    );
  }

  Future<void> _memberActions(GroupMember member) async {
    final name = _nameOf(member.user);
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(title: Text(name, style: Theme.of(context).textTheme.titleMedium)),
            if (member.isAdmin)
              ListTile(
                leading: const Icon(Icons.remove_moderator_outlined),
                title: const Text('Remove as admin'),
                onTap: () => Navigator.of(context).pop('demote'),
              )
            else
              ListTile(
                leading: const Icon(Icons.add_moderator_outlined),
                title: const Text('Make admin'),
                onTap: () => Navigator.of(context).pop('promote'),
              ),
            ListTile(
              leading: Icon(Icons.person_remove_outlined, color: Theme.of(context).colorScheme.error),
              title: Text('Remove from group', style: TextStyle(color: Theme.of(context).colorScheme.error)),
              onTap: () => Navigator.of(context).pop('remove'),
            ),
          ],
        ),
      ),
    );
    switch (choice) {
      case 'promote':
        await _run(() => store.setGroupAdmin(id, member.user.id, admin: true), 'Could not make $name admin');
      case 'demote':
        await _run(() => store.setGroupAdmin(id, member.user.id, admin: false), 'Could not change $name');
      case 'remove':
        await _run(() => store.removeGroupMember(id, member.user.id), 'Could not remove $name');
    }
  }

  Future<void> _deleteForEveryone(String title) async {
    final navigator = Navigator.of(context);
    if (await confirmDeleteGroupForEveryone(context, store, id, title)) {
      navigator.popUntil((route) => route.isFirst);
    }
  }

  Future<void> _leave(String title) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Leave $title?'),
        content: const Text("You won't get its messages any more. An admin can add you back."),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('Leave')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await store.leaveGroup(id);
      if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
    } catch (e) {
      _snack(_errorText(e, 'Could not leave the group'));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        final group = store.groupOf(id);
        final chat = store.conversation(id);
        final title = group?.title ?? chat?.title ?? 'Group';
        final iAmAdmin = group?.isAdmin(store.myId) ?? false;

        return Scaffold(
          appBar: AppBar(title: const Text('Group info')),
          body: group == null
              ? const Center(child: CircularProgressIndicator(strokeWidth: 2.5))
              : ListView(
                  padding: const EdgeInsets.only(bottom: Space.xl),
                  children: [
                    const SizedBox(height: Space.lg),
                    const Center(child: GroupAvatar(size: 96)),
                    const SizedBox(height: Space.md),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Flexible(
                          child: Text(
                            title,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.headlineSmall,
                          ),
                        ),
                        if (iAmAdmin)
                          IconButton(
                            tooltip: 'Rename group',
                            icon: const Icon(Icons.edit_outlined, size: 20),
                            onPressed: () => _rename(title),
                          ),
                      ],
                    ),
                    Text(
                      '${group.members.length} of $maxGroupMembers people',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: Space.lg),
                    if (iAmAdmin && group.members.length < maxGroupMembers)
                      ListTile(
                        leading: CircleAvatar(
                          backgroundColor: scheme.primaryContainer,
                          child: Icon(Icons.person_add_alt_1_rounded, color: scheme.onPrimaryContainer),
                        ),
                        title: const Text('Add people'),
                        onTap: () => _add(group),
                      ),
                    for (final member in group.members)
                      ListTile(
                        leading: Avatar(name: _nameOf(member.user), size: 40, imageUrl: member.user.avatarUrl),
                        title: Text(
                          member.user.id == store.myId ? 'You' : _nameOf(member.user),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text('@${member.user.username}', maxLines: 1, overflow: TextOverflow.ellipsis),
                        trailing: member.isAdmin
                            ? Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: scheme.primaryContainer,
                                  borderRadius: BorderRadius.circular(Radii.pill),
                                ),
                                child: Text(
                                  'Admin',
                                  style: theme.textTheme.labelSmall?.copyWith(color: scheme.onPrimaryContainer),
                                ),
                              )
                            : null,
                        onTap: iAmAdmin && member.user.id != store.myId ? () => _memberActions(member) : null,
                      ),
                    const Divider(height: Space.xl),
                    ListTile(
                      leading: Icon(Icons.logout_rounded, color: scheme.error),
                      title: Text('Leave group', style: TextStyle(color: scheme.error)),
                      onTap: () => _leave(title),
                    ),
                    if (iAmAdmin)
                      ListTile(
                        leading: Icon(Icons.delete_forever_outlined, color: scheme.error),
                        title: Text('Delete group for everyone', style: TextStyle(color: scheme.error)),
                        onTap: () => _deleteForEveryone(title),
                      ),
                  ],
                ),
        );
      },
    );
  }
}
