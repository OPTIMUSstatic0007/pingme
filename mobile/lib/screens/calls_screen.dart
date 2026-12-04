import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/auth/auth_service.dart';
import '../services/call/call_controller.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'widgets/time_label.dart';
import '../ui/people.dart';

class CallRecord {
  CallRecord.fromJson(Map<String, dynamic> json)
      : otherId = json['other_user_id'] as String,
        otherName = json['other_username'] as String,
        incoming = json['direction'] == 'incoming',
        missed = json['missed'] as bool? ?? false,
        status = json['status'] as String,
        startedAt = DateTime.parse(json['started_at'] as String).toLocal(),
        seconds = json['duration_seconds'] as int?,
        video = json['is_video'] as bool? ?? false;

  final String otherId;
  final String otherName;
  final bool incoming;
  final bool missed;
  final String status;
  final DateTime startedAt;
  final int? seconds;
  final bool video;

  String get detail {
    if (missed) return 'Missed';
    if (seconds != null) {
      final m = seconds! ~/ 60;
      final s = seconds! % 60;
      return '${incoming ? 'Incoming' : 'Outgoing'} · ${m > 0 ? '${m}m ' : ''}${s}s';
    }
    return switch (status) {
      'busy' => 'Busy',
      'unavailable' => 'Not reachable',
      'rejected' => incoming ? 'Declined' : 'Declined by them',
      'cancelled' => 'Cancelled',
      'missed' => 'No answer',
      _ => incoming ? 'Incoming' : 'Outgoing',
    };
  }
}

/// Recent calls; tap one to call back.
class CallsScreen extends StatefulWidget {
  const CallsScreen({super.key, required this.auth, required this.calls});

  final AuthService auth;
  final CallController calls;

  @override
  State<CallsScreen> createState() => _CallsScreenState();
}

class _CallsScreenState extends State<CallsScreen> {
  List<CallRecord>? _records;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final rows = await widget.auth.authorizedGet('/calls/history') as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _records = rows.map((r) => CallRecord.fromJson(r as Map<String, dynamic>)).toList();
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not load calls');
    }
  }

  @override
  Widget build(BuildContext context) {
    final records = _records;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 64,
        title: Text('Calls', style: theme.textTheme.headlineMedium),
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: records == null
            ? ListView(children: [
                const SizedBox(height: 120),
                Center(
                  child: _error == null
                      ? const CircularProgressIndicator(strokeWidth: 2.5)
                      : EmptyState(
                          icon: Icons.cloud_off_rounded,
                          title: 'Could not load calls',
                          message: 'Pull down to try again.',
                        ),
                ),
              ])
            : records.isEmpty
                ? ListView(children: const [
                    SizedBox(height: 80),
                    EmptyState(
                      icon: Icons.call_outlined,
                      title: 'No calls yet',
                      message: 'Open a chat and tap the phone icon to call someone.',
                    ),
                  ])
                : ListView.builder(
                    padding: const EdgeInsets.only(bottom: Space.xl),
                    itemCount: records.length,
                    itemBuilder: (context, i) => _CallTile(
                      record: records[i],
                      onCall: () {
                        HapticFeedback.selectionClick();
                        widget.calls.start(
                          CallPeer(id: records[i].otherId, name: records[i].otherName),
                          video: records[i].video,
                        );
                      },
                    ),
                  ),
      ),
    );
  }
}

class _CallTile extends StatelessWidget {
  const _CallTile({required this.record, required this.onCall});

  final CallRecord record;
  final VoidCallback onCall;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final r = record;
    final accent = r.missed ? scheme.error : scheme.onSurfaceVariant;
    return InkWell(
      onTap: onCall,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: 10),
        child: Row(
          children: [
            Avatar(name: r.otherName, size: 48, imageUrl: People.instance.byId(r.otherId)?.avatarUrl),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    r.otherName,
                    style: theme.textTheme.titleMedium?.copyWith(color: r.missed ? scheme.error : null),
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      Icon(
                        r.missed
                            ? Icons.call_missed_rounded
                            : r.incoming
                                ? Icons.call_received_rounded
                                : Icons.call_made_rounded,
                        size: 16,
                        color: r.missed ? scheme.error : (r.seconds != null ? Brand.green : accent),
                      ),
                      if (r.video) ...[
                        const SizedBox(width: 4),
                        Icon(Icons.videocam_outlined, size: 16, color: accent),
                      ],
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          '${r.detail} · ${shortTime(r.startedAt)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(color: accent),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            IconButton.filledTonal(
              tooltip: '${r.video ? 'Video call' : 'Call'} ${r.otherName}',
              icon: Icon(r.video ? Icons.videocam_rounded : Icons.call_rounded),
              onPressed: onCall,
            ),
          ],
        ),
      ),
    );
  }
}
