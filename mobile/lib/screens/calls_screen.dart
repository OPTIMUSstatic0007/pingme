import 'package:flutter/material.dart';

import '../services/auth/auth_service.dart';
import '../services/call/call_controller.dart';
import 'widgets/time_label.dart';

class CallRecord {
  CallRecord.fromJson(Map<String, dynamic> json)
      : otherId = json['other_user_id'] as String,
        otherName = json['other_username'] as String,
        incoming = json['direction'] == 'incoming',
        missed = json['missed'] as bool? ?? false,
        status = json['status'] as String,
        startedAt = DateTime.parse(json['started_at'] as String).toLocal(),
        seconds = json['duration_seconds'] as int?;

  final String otherId;
  final String otherName;
  final bool incoming;
  final bool missed;
  final String status;
  final DateTime startedAt;
  final int? seconds;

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
    return Scaffold(
      appBar: AppBar(title: const Text('Calls')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: records == null
            ? ListView(children: [
                const SizedBox(height: 120),
                Center(child: _error == null ? const CircularProgressIndicator() : Text(_error!)),
              ])
            : records.isEmpty
                ? ListView(children: const [
                    SizedBox(height: 120),
                    Center(child: Text('No calls yet')),
                  ])
                : ListView.separated(
                    itemCount: records.length,
                    separatorBuilder: (_, __) => const Divider(height: 1, indent: 72),
                    itemBuilder: (context, i) {
                      final r = records[i];
                      final color = r.missed ? Theme.of(context).colorScheme.error : null;
                      return ListTile(
                        leading: CircleAvatar(child: Text(r.otherName.characters.first.toUpperCase())),
                        title: Text(r.otherName, style: TextStyle(color: color)),
                        subtitle: Row(
                          children: [
                            Icon(
                              r.incoming ? Icons.call_received : Icons.call_made,
                              size: 16,
                              color: color,
                            ),
                            const SizedBox(width: 4),
                            Text(r.detail, style: TextStyle(color: color)),
                          ],
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(shortTime(r.startedAt), style: Theme.of(context).textTheme.bodySmall),
                            IconButton(
                              tooltip: 'Call ${r.otherName}',
                              icon: const Icon(Icons.call),
                              onPressed: () => widget.calls.start(CallPeer(id: r.otherId, name: r.otherName)),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
      ),
    );
  }
}
