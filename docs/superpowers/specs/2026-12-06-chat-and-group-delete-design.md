# Chat delete and group delete

Date: 2026-12-06. Status: approved 2026-12-06.

## Why

People want to tidy their chat list: get rid of a 1:1 chat or a group they are
done with. Admins also want to shut down a group for everyone.

## Approaches (picked: 1 + 2)

1. **Delete for me only.** My copy goes; the other person keeps theirs.
   Picked.
2. **Admin deletes a group for everyone.** Group and messages are removed for
   all members. Picked, on top of 1.
3. Delete a 1:1 chat for both people. Dropped: it would let either person wipe
   the other's history, which goes further than "delete for everyone" (own
   messages, 1 hour).

## Behaviour

**Delete chat (1:1, for me).** Long-press a chat in the Chats list, or menu in
the chat screen, then "Delete chat" with a confirm. The chat leaves my list and
all its messages so far are gone on my side, on every phone I'm signed in on.
The other person sees no change. If either of us sends a new message later, the
chat comes back with only the new messages.

**Delete group (for me).** Same entry points, for any member. It leaves the
group (existing leave rules: if the last admin leaves, the earliest member
becomes admin; the last one out deletes the group) and wipes it from my list.
If I'm added back later I see only messages from after that.

**Delete group for everyone (admins).** In Group info, admins get "Delete group
for everyone" with a confirm naming the group. The group, its members and its
messages are deleted on the server. Every member's phone drops it at once if
online, or the next time it connects.

## How

Backend
- New table `conversation_clears (user_id, conversation_id, cleared_at)`, one
  row per person per chat (upsert). One migration.
- `DELETE /conversations/{id}` (body-less): 1:1 sets my `cleared_at = now`;
  group = leave (existing `remove_member`). No clear row for groups: a re-added
  member gets a fresh `joined_at`, and messages before `joined_at` are already
  hidden from them.
- `DELETE /groups/{id}`: admins only (403 otherwise); deletes the
  conversation (messages, members cascade).
- Everywhere messages are read for me (history, paging, chat list summary and
  unread count, pending delivery on connect), skip messages with
  `created_at <= cleared_at`. A 1:1 chat with nothing after `cleared_at` is left
  out of my chat list.
- WS events: `chat.cleared {conversation_id}` to my own sockets;
  `chat.group_deleted {conversation_id}` to every member. Old apps also get the
  existing `chat.group_updated`; their reload hits 404 and already forgets the
  group.

App
- `ChatStore.deleteChat(id)` / `deleteGroupForEveryone(id)`: call the API, then
  forget the conversation (list, messages, outbox, group detail) and write the
  local cache. Handle the two new WS events the same way.
- When the chat list loads from the server, cached groups the server no
  longer returns are dropped (covers phones that were offline).
- UI: long-press sheet on chat list rows, "Delete chat" in the chat screen menu,
  "Delete group for everyone" in Group info (admins only).

## Out of scope
- Deleting a 1:1 chat for both people.
- Undo / archive.
- Local-mode (offline Wi-Fi / nearby) copies: deletes only take effect through
  the server; offline peers keep what they have.

## Rollout
Branch `feat/chat-group-delete`, one PR to develop. Tests for the backend
endpoints and filtering, widget/store tests for the app, emulator check. After
merge: back up Moto, deploy backend, `alembic upgrade head`, restart, rebuild
the APK.
