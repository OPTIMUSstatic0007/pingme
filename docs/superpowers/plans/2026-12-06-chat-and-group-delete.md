# Chat delete and group delete Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let a person delete a 1:1 chat or a group from their own list, and let a group admin delete a group for everyone.

**Architecture:** A per-person "cleared up to" row (`conversation_clears`) hides older 1:1 messages by extending the existing `not_hidden_for()` filter, so history, chat list and unread counts all respect it. Group "delete for me" reuses leave. Admin delete removes the conversation (cascade) and tells members over `/ws`. The app forgets the conversation locally and reacts to two new WS events.

**Tech Stack:** FastAPI + SQLAlchemy async + Alembic + Postgres (backend), Flutter/Dart (mobile).

**Spec:** `docs/superpowers/specs/2026-12-06-chat-and-group-delete-design.md`

## Global Constraints

- Branch `feat/chat-group-delete`, one PR into `develop`. Do not merge; the user merges.
- New migration revision `b3d5f7a9c1e2`, `down_revision = "a2c4e6f8b0d1"`.
- Delete for me never changes what the other person sees.
- No 1:1 "delete for both", no undo/archive, no local-mode (Wi-Fi/nearby) deletes.
- WS event names: `chat.cleared`, `chat.group_deleted`; payload `{"conversation_id": "<uuid>"}`, `"from": "server"`.
- Old apps must keep working: on admin delete, also send the existing `chat.group_updated`.
- UI copy (exact): "Delete chat", "Delete group", "Delete group for everyone"; confirm titles "Delete chat with {name}?", "Delete {title}?", "Delete {title} for everyone?".
- Backend tests: scratch uv venv with `TEST_DATABASE_URL` = `.env` DATABASE_URL with db `pingme_test`; lint with `uvx ruff check backend`. Two known local failures (TURN env, reconnect order) are pre-existing.

## Review Focus

1. A new message after a clear: the chat comes back with only the new message, on server list and in the app (`_onIncoming` already reloads unknown chats). Tests in Task 1 and Task 3.
2. Clearing twice moves the marker forward (upsert, not a duplicate-key error). Test in Task 1.
3. Someone outside the chat calls `DELETE /conversations/{id}` → 404; a non-admin calls `DELETE /groups/{id}` → 403 and nothing changes. Tests in Tasks 1 and 2.
4. Unsent outbox messages in a chat being deleted are dropped and not re-sent after reconnect. Test in Task 3.
5. A phone that was offline during an admin delete drops the group from its cache on the next chat list load. Test in Task 3.

---

### Task 1: Backend: clear a 1:1 chat for me

**Files:**
- Modify: `backend/app/models/conversation.py` (add `ConversationClear`), `backend/app/models/__init__.py` (export)
- Create: `backend/alembic/versions/b3d5f7a9c1e2_conversation_clears.py`
- Modify: `backend/app/repositories/message_repository.py` (`not_hidden_for`)
- Modify: `backend/app/repositories/conversation_repository.py` (`summaries_for_user`)
- Modify: `backend/app/services/chat_service.py` (`deliver_pending` 1:1 query)
- Create: `backend/app/services/chat_delete.py`
- Modify: `backend/app/api/conversations/router.py`
- Test: `backend/tests/test_chat_delete.py`

**Interfaces:**
- Produces: table `conversation_clears(user_id UUID FK users CASCADE, conversation_id UUID FK conversations CASCADE, cleared_at timestamptz not null)`, PK `(user_id, conversation_id)`.
- Produces: `async def clear_chat(user: UUID, conversation_id: UUID) -> None` in `chat_delete.py`; raises `ChatDeleteError(detail, status)` (404 when not in the chat).
- Produces: `DELETE /conversations/{conversation_id}` → 204.

- [ ] **Step 1: Write failing tests** in `tests/test_chat_delete.py` (reuse `new_user`, `online`, `send`, `history` from `tests/test_chat.py`, `chat_list` from `tests/test_groups.py`):
  - `test_clear_hides_my_copy_only`: alice+bob chat with 2 messages; alice `DELETE /conversations/{id}` → 204; `history(alice)` == []; alice's chat list has no row for the chat; bob's history still has 2 and his row is there.
  - `test_new_message_brings_chat_back_with_only_new_messages`: after the clear, bob sends "back"; alice's list has the row with `last_message.content == "back"` and `unread_count == 1`; `history(alice)` contents == ["back"].
  - `test_clearing_twice_moves_the_marker`: clear, bob sends "x", clear again → 204 and history empty.
  - `test_outsider_cannot_clear`: carol `DELETE` alice-bob chat → 404; unknown uuid → 404.
  - `test_clear_tells_my_other_phones`: alice online over ws; clear; ws receives `{"type": "chat.cleared", "payload": {"conversation_id": id}}`.
- [ ] **Step 2: Run** `pytest backend/tests/test_chat_delete.py -v` → FAIL (405 Method Not Allowed).
- [ ] **Step 3: Model + migration.** `ConversationClear` model as in Interfaces; migration creates/drops the table.
- [ ] **Step 4: Filter.** Extend `not_hidden_for(user_id)` to also exclude messages with `created_at <= cleared_at` of a `ConversationClear` row for `(user_id, Message.conversation_id)` (a second `~exists()` ANDed in). Update its docstring. In `summaries_for_user`, skip a direct chat when the user has a clear row for it and `last_messages` has nothing for it (load clear ids with one query). In `deliver_pending`, add `not_hidden_for(user)` to the 1:1 query.
- [ ] **Step 5: Service + route.** `clear_chat`: load conversation, 404 unless `is_member` (membership.py); direct chats upsert `cleared_at = utcnow()` (`postgresql.insert ... on_conflict_do_update`); groups are handled in Task 2 (raise nothing yet, branch left for Task 2). After commit, `manager.send_json(str(user), {"from": "server", "type": "chat.cleared", "payload": {"conversation_id": str(id)}})`. Route maps `ChatDeleteError` to `HTTPException`.
- [ ] **Step 6: Run** the new tests plus `pytest backend/tests -q` → new tests PASS, no new failures; `uvx ruff check backend` clean.
- [ ] **Step 7: Commit** `feat(backend): delete a 1:1 chat for me`.

### Task 2: Backend: delete group for me, and for everyone

**Files:**
- Modify: `backend/app/services/chat_delete.py`, `backend/app/services/group_service.py`, `backend/app/api/groups/router.py`
- Test: `backend/tests/test_chat_delete.py`

**Interfaces:**
- Consumes: `clear_chat` (Task 1), `group_service.remove_member`, `group_service._group_for`, `_need_admin`, `media_service.remove_file`.
- Produces: `async def delete_group(conversation_id: UUID, user: UUID) -> None` in `group_service.py`; `DELETE /groups/{conversation_id}` → 204.

- [ ] **Step 1: Write failing tests:**
  - `test_delete_group_for_me_leaves`: alice(admin)+bob+carol; bob `DELETE /conversations/{gid}` → 204; bob's list has no group; alice's group has 2 members.
  - `test_last_admin_deleting_for_me_hands_over_admin`: alice `DELETE /conversations/{gid}`; `GET /groups/{gid}` as bob shows bob (earliest joined) as admin.
  - `test_readded_member_sees_only_new_messages`: bob deletes for me; alice sends "before", re-adds bob, sends "after"; bob's history == ["after"].
  - `test_admin_deletes_group_for_everyone`: alice `DELETE /groups/{gid}` → 204; `GET /groups/{gid}` → 404 for all; no group in any list; bob's ws got `chat.group_deleted` and `chat.group_updated` with the gid.
  - `test_member_cannot_delete_group_for_everyone`: bob `DELETE /groups/{gid}` → 403; group still has 3 members.
  - `test_group_delete_removes_media_files`: upload a photo to the group (see `test_media.py` helpers), admin deletes, the file path no longer exists.
- [ ] **Step 2: Run** → FAIL.
- [ ] **Step 3: Implement.** `clear_chat` for a group calls `remove_member(conversation_id, user, user)` (no clear row, see spec). `delete_group`: `_group_for` + `_need_admin`; collect member ids; `remove_file` on each `MediaFile` of the conversation; delete the conversation; commit; send `chat.group_deleted` then `_notify(...)` (`chat.group_updated`) to all collected ids. Route maps `GroupError`.
- [ ] **Step 4: Run** full backend tests + ruff → PASS.
- [ ] **Step 5: Commit** `feat(backend): delete a group for me or for everyone`; add both endpoints and events to `docs/api.md` in the same commit.

### Task 3: App: store and API

**Files:**
- Modify: `mobile/lib/services/chat/chat_api.dart`, `mobile/lib/services/chat/chat_store.dart`
- Modify: `mobile/test/no_group_api.dart`, `mobile/test/group_chat_test.dart` (`GroupApi` fake)
- Test: `mobile/test/chat_delete_test.dart`

**Interfaces:**
- Produces on `ChatApi`: `Future<void> deleteChat(String conversationId)` (`DELETE /conversations/$id`), `Future<void> deleteGroup(String conversationId)` (`DELETE /groups/$id`). `NoGroupApi` implements `deleteGroup` as `throw UnimplementedError()`; fakes that need `deleteChat` implement it.
- Produces on `ChatStore`: `Future<void> deleteChat(String conversationId)` (works for 1:1 and groups), `Future<void> deleteGroupForEveryone(String conversationId)`.

- [ ] **Step 1: Write failing tests** in `test/chat_delete_test.dart` (fake api recording calls, like `FakeChatApi` in `chat_store_test.dart`):
  - `deleteChat removes the chat, its messages and its outbox`: queue an unsent message (api send fails), `deleteChat`; `conversations` lacks it, `messagesFor(id)` empty, api saw `deleteChat(id)`; after `reconnect`/flush nothing is sent for it.
  - `deleteGroupForEveryone calls the group endpoint and forgets the group`.
  - `chat.cleared and chat.group_deleted events forget the conversation`: feed both through the realtime handler used by existing tests.
  - `a new message after a delete brings the chat back`: delete, then incoming `chat.message` for the id; fake api now returns the chat → it is listed with one message.
  - `loadConversations drops cached chats the server no longer returns`: restore a cache with a group, server returns none → messages and group detail for it are gone.
  - `the cache is saved after a delete`: `saveNow` snapshot has no entry for the id.
- [ ] **Step 2: Run** `flutter test test/chat_delete_test.dart` → FAIL (methods missing).
- [ ] **Step 3: Implement.** `ChatStore.deleteChat`: `await api.deleteChat(id)`, `_forgetConversation(id)`, `notifyListeners()`, `await saveNow()`. `deleteGroupForEveryone` same with `api.deleteGroup`. Add cases `'chat.cleared'` and `'chat.group_deleted'` → `_forgetConversation` in the realtime switch (save follows notify). In `loadConversations`, after fetching, call `_forgetConversation` for ids that were in the previous `_conversations` list and are absent from the new one.
- [ ] **Step 4: Run** `flutter test` and `flutter analyze` → PASS / no new issues.
- [ ] **Step 5: Commit** `feat(app): delete chats and groups in the store`.

### Task 4: App: screens

**Files:**
- Modify: `mobile/lib/screens/chat_list_screen.dart` (`_ChatTile` gets `onLongPress`), `mobile/lib/screens/chat_screen.dart` (app bar menu), `mobile/lib/screens/group_screens.dart` (Group info)
- Test: `mobile/test/chat_delete_screens_test.dart`

**Interfaces:**
- Consumes: `ChatStore.deleteChat`, `ChatStore.deleteGroupForEveryone`, `GroupDetail` admin check already used in `GroupInfoScreen`.

- [ ] **Step 1: Write failing widget tests:**
  - long-press a 1:1 row → bottom sheet with "Delete chat" → confirm dialog "Delete chat with Bob?" → tap "Delete" → row gone.
  - long-press a group row → "Delete group" → "Delete Trip?" → gone.
  - Group info as admin shows "Delete group for everyone"; as member it is absent; confirm "Delete Trip for everyone?" → screen pops to the list, group gone.
  - API error → a snackbar with the server message, row stays.
- [ ] **Step 2: Run** → FAIL.
- [ ] **Step 3: Implement.** Long-press sheet with one destructive `ListTile` (error color, `Icons.delete_outline_rounded`). Chat screen: add a `PopupMenuButton` item with the same label to the existing `actions`, which pops back to the list after delete. Group info: admin-only `ListTile` under "Leave group", same style. Dialog body: 1:1 "Messages are removed from your phones only. {name} keeps theirs."; group for me "You'll leave the group and it will be removed from your phones."; for everyone "The group and all its messages are removed for every member." Buttons "Cancel" / "Delete".
- [ ] **Step 4: Run** `flutter test` + `flutter analyze` → PASS.
- [ ] **Step 5: Commit** `feat(app): delete chat and group from the list, chat and group info`.

### Task 5: End-to-end check and PR

- [ ] **Step 1:** Run the backend locally against `pingme_test`, emulator build `--dart-define=SIGNALING_HOST=10.0.2.2`, sign in as alice_emu; bob_emu via `bob_peer.py`. Check: delete 1:1 chat → gone, bob's side unchanged (REST history), bob messages → chat returns with one message; group delete for me; admin delete for everyone with carol_emu online via script → `chat.group_deleted` received. Screenshots of the sheet and dialogs.
- [ ] **Step 2:** Push, open PR to `develop` with summary, test results, and the after-merge list (Moto backup, deploy `origin/develop` backend, `alembic upgrade head` to `b3d5f7a9c1e2`, restart, rebuild `Downloads\PingMe-release.apk`). Wait for CI green. Do not merge.
