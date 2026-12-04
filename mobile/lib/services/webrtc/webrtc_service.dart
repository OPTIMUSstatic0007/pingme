import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:permission_handler/permission_handler.dart';

/// WebRTC service for voice calls.
///
/// Sprint 6.1 — Microphone initialization.
/// Sprint 6.2 — RTCPeerConnection foundation.
/// Sprint 6.3 — SDP Offer/Answer creation and negotiation.
/// Sprint 6.4 — ICE Candidate exchange and connectivity establishment.
/// Sprint 7.3 — Mute/unmute, speaker toggle, connection state callback.
///
/// Responsibilities:
///  - Request microphone permission
///  - Initialize a local audio-only [MediaStream]
///  - Create and configure an [RTCPeerConnection]
///  - Attach local audio tracks to the PeerConnection
///  - Create SDP offers and answers
///  - Set local/remote descriptions
///  - Exchange ICE candidates between peers
///  - Queue early ICE candidates and flush after remote description is set
///  - Log PeerConnection and ICE state changes
///
/// Does **not** implement (yet):
///  - Remote audio playback
///  - Video capture
class WebRTCService {
  // ---------------------------------------------------------------------------
  // Private state
  // ---------------------------------------------------------------------------

  /// The local audio stream obtained from the device microphone.
  MediaStream? _localStream;

  /// The WebRTC peer connection for audio calls.
  RTCPeerConnection? _peerConnection;

  // ---------------------------------------------------------------------------
  // Sprint 6.4 — ICE candidate state
  // ---------------------------------------------------------------------------

  /// ICE candidates received before [setRemoteDescription] completed.
  /// Flushed automatically once the remote description is set.
  final List<RTCIceCandidate> _pendingCandidates = [];

  /// Whether [setRemoteDescription] has been called successfully.
  /// Controls whether incoming candidates are queued or added immediately.
  bool _remoteDescriptionSet = false;

  // ---------------------------------------------------------------------------
  // Sprint 7.3 — Mute / Speaker state
  // ---------------------------------------------------------------------------

  /// Whether the local microphone is currently muted.
  /// Named `_localMuted` to leave room for a future remote-mute indicator.
  bool _localMuted = false;

  /// Whether the loudspeaker is currently active.
  /// Defaults to `false` (earpiece) since Sprint 7.2 routes to earpiece on
  /// connect.
  bool _isSpeakerOn = false;

  // ---------------------------------------------------------------------------
  // Callbacks
  // ---------------------------------------------------------------------------

  /// Callback invoked for every locally generated ICE candidate.
  /// The orchestration layer sets this to send candidates via signaling.
  void Function(RTCIceCandidate candidate)? onIceCandidate;

  /// Callback invoked when a remote track is received.
  /// The orchestration layer uses this for audio verification.
  void Function(RTCTrackEvent event)? onRemoteTrack;

  /// Callback invoked when the PeerConnection state changes.
  /// Sprint 7.3 — Used by the orchestration layer to detect the
  /// `connected` state and start the call timer.
  void Function(RTCPeerConnectionState state)? onPeerConnectionState;

  // ---------------------------------------------------------------------------
  // STUN configuration
  // ---------------------------------------------------------------------------

  /// ICE server configuration using Google's public STUN server.
  ///
  /// Both peers MUST use an identical configuration. The [iceServers] getter
  /// exposes this for verification by the orchestration layer.
  static const Map<String, dynamic> _iceServers = {
    'iceServers': [
      {
        'urls': ['stun:stun.l.google.com:19302'],
      },
    ],
  };

  /// Read-only access to the ICE server configuration.
  ///
  /// Used by the orchestration layer to verify that both peers share an
  /// identical PeerConnection configuration.
  static Map<String, dynamic> get iceServers => _iceServers;

  // ---------------------------------------------------------------------------
  // Public getters
  // ---------------------------------------------------------------------------

  /// Read-only access to the current local audio stream.
  ///
  /// Returns `null` if [initialize] has not been called yet or if it failed.
  MediaStream? get localStream => _localStream;

  /// Read-only access to the current peer connection.
  ///
  /// Returns `null` if [initializePeerConnection] has not been called yet.
  RTCPeerConnection? get peerConnection => _peerConnection;

  /// Read-only access to the local mute state.
  bool get localMuted => _localMuted;

  /// Read-only access to the current speaker route.
  bool get isSpeakerOn => _isSpeakerOn;

  // ---------------------------------------------------------------------------
  // Sprint 6.1 — Microphone initialization
  // ---------------------------------------------------------------------------

  /// Request microphone permission and store the resulting audio stream.
  ///
  /// Throws an exception if permission is denied or the device has no
  /// microphone available.
  Future<void> initialize() async {
    // 1. Request runtime microphone permission.
    final status = await Permission.microphone.request();

    if (status.isPermanentlyDenied) {
      print('[WebRTCService] Microphone permission permanently denied.');
      await openAppSettings();
      throw Exception('Microphone permission permanently denied');
    }

    if (!status.isGranted) {
      print('[WebRTCService] Microphone permission denied.');
      throw Exception('Microphone permission denied');
    }

    // 2. Permission granted — acquire the audio stream.
    try {
      final stream = await navigator.mediaDevices.getUserMedia({
        'audio': true,
        'video': false,
      });

      _localStream = stream;

      final audioTracks = stream.getAudioTracks();
      print(
        '[WebRTCService] Microphone initialized successfully '
        '— ${audioTracks.length} audio track(s): '
        '${audioTracks.map((t) => t.label).join(", ")}',
      );
    } catch (e) {
      print('[WebRTCService] Microphone initialization failed: $e');
      rethrow;
    }
  }

  // ---------------------------------------------------------------------------
  // Sprint 6.2 — PeerConnection initialization
  // ---------------------------------------------------------------------------

  /// Create an [RTCPeerConnection], attach local audio tracks, and register
  /// logging-only callbacks for state changes.
  ///
  /// Must be called **after** [initialize] so that [_localStream] is available.
  ///
  /// Throws if the local stream has not been initialized.
  Future<void> initializePeerConnection({Map<String, dynamic>? configuration}) async {
    if (_localStream == null) {
      throw StateError(
        '[WebRTCService] Cannot create PeerConnection — '
        'local stream not initialized. Call initialize() first.',
      );
    }

    try {
      // 1. Create the PeerConnection with STUN configuration.
      // Server-provided STUN/TURN when available, else the built-in STUN.
      _peerConnection = await createPeerConnection(configuration ?? _iceServers);
      print('[WebRTCService] PeerConnection created.');

      // 2. Add every audio track from the local stream.
      final audioTracks = _localStream!.getAudioTracks();
      for (final track in audioTracks) {
        await _peerConnection!.addTrack(track, _localStream!);
        print('[WebRTCService] Added audio track: ${track.label}');
      }

      // 3. Register logging-only callbacks.
      _registerCallbacks();

      print(
        '[WebRTCService] PeerConnection initialized — '
        '${audioTracks.length} audio track(s) attached.',
      );
    } catch (e) {
      print('[WebRTCService] PeerConnection initialization failed: $e');
      rethrow;
    }
  }

  /// Register PeerConnection callbacks for state logging and ICE emission.
  void _registerCallbacks() {
    final pc = _peerConnection!;

    pc.onIceCandidate = (RTCIceCandidate candidate) {
      final raw = candidate.candidate;

      // A null or empty candidate string signals end-of-candidates.
      if (raw == null || raw.isEmpty) {
        print('[WebRTCService] onIceCandidate: end-of-candidates signal');
        return;
      }

      // Parse candidate attributes for structured logging.
      // ICE candidate format: "candidate:<foundation> <component> <protocol>
      //   <priority> <address> <port> typ <type> ..."
      String candidateType = 'unknown';
      String foundation = 'unknown';
      String protocol = 'unknown';
      String address = 'unknown';
      String port = 'unknown';

      final parts = raw.split(' ');
      if (parts.length >= 7) {
        // foundation is in parts[0] after "candidate:"
        foundation = parts[0].replaceFirst('candidate:', '');
        protocol = parts[2].toLowerCase();
        address = parts[4];
        port = parts[5];
        // "typ" is at parts[6], type value at parts[7]
        if (parts.length >= 8 && parts[6] == 'typ') {
          candidateType = parts[7];
        }
      }

      print(
        '[WebRTCService] Candidate generated: '
        'type=$candidateType foundation=$foundation protocol=$protocol '
        'address=$address port=$port '
        'sdpMid=${candidate.sdpMid} sdpMLineIndex=${candidate.sdpMLineIndex} '
        'len=${raw.length}',
      );

      // Notify the orchestration layer so it can send via signaling.
      onIceCandidate?.call(candidate);
    };

    pc.onTrack = (RTCTrackEvent event) {
      final track = event.track;
      print(
        '[WebRTCService] onTrack: '
        'kind=${track.kind}, id=${track.id}, '
        'enabled=${track.enabled}, muted=${track.muted}',
      );
      if (track.kind == 'audio') {
        print('[WebRTCService] Remote audio track received — '
            'enabled=${track.enabled}, muted=${track.muted}');
      }
      onRemoteTrack?.call(event);
    };

    pc.onConnectionState = (RTCPeerConnectionState state) {
      print('[WebRTCService] onConnectionState: $state');
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected ||
          state == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        _printIceDiagnostics('onConnectionState=$state');
      }
      // Sprint 7.3 — Notify the orchestration layer.
      onPeerConnectionState?.call(state);
    };

    pc.onIceConnectionState = (RTCIceConnectionState state) {
      print('[WebRTCService] onIceConnectionState: $state');
      if (state == RTCIceConnectionState.RTCIceConnectionStateConnected ||
          state == RTCIceConnectionState.RTCIceConnectionStateCompleted ||
          state == RTCIceConnectionState.RTCIceConnectionStateFailed ||
          state == RTCIceConnectionState.RTCIceConnectionStateDisconnected) {
        _printIceDiagnostics('onIceConnectionState=$state');
      }
    };

    pc.onIceGatheringState = (RTCIceGatheringState state) {
      print('[WebRTCService] onIceGatheringState: $state');
    };

    pc.onSignalingState = (RTCSignalingState state) {
      print('[WebRTCService] onSignalingState: $state');
    };
  }

  // ---------------------------------------------------------------------------
  // Sprint 6.3 — SDP Offer / Answer
  // ---------------------------------------------------------------------------

  /// Create an SDP offer and set it as the local description.
  ///
  /// Returns the offer as a map: `{ "sdp": "...", "type": "offer" }`.
  ///
  /// Must be called after [initializePeerConnection].
  Future<Map<String, dynamic>> createOffer() async {
    _ensurePeerConnection('createOffer');

    final offer = await _peerConnection!.createOffer();
    await _peerConnection!.setLocalDescription(offer);

    final signalingState = _peerConnection!.signalingState;
    print('[WebRTCService] Offer created.');
    print('[WebRTCService] Local description set (offer).');
    print('[WebRTCService] signalingState: $signalingState');

    return {
      'sdp': offer.sdp,
      'type': offer.type,
    };
  }

  /// Create an SDP answer and set it as the local description.
  ///
  /// Must be called after [setRemoteDescription] has been called with an offer.
  ///
  /// Returns the answer as a map: `{ "sdp": "...", "type": "answer" }`.
  Future<Map<String, dynamic>> createAnswer() async {
    _ensurePeerConnection('createAnswer');

    final answer = await _peerConnection!.createAnswer();
    await _peerConnection!.setLocalDescription(answer);

    final signalingState = _peerConnection!.signalingState;
    print('[WebRTCService] Answer created.');
    print('[WebRTCService] Local description set (answer).');
    print('[WebRTCService] signalingState: $signalingState');

    return {
      'sdp': answer.sdp,
      'type': answer.type,
    };
  }

  /// Set the remote SDP description received from the signaling server.
  ///
  /// [description] should contain `{ "sdp": "...", "type": "offer"|"answer" }`.
  ///
  /// After setting the remote description, any ICE candidates that arrived
  /// early (before this call) are flushed from the pending queue.
  Future<void> setRemoteDescription(Map<String, dynamic> description) async {
    _ensurePeerConnection('setRemoteDescription');

    final sdp = RTCSessionDescription(
      description['sdp'] as String,
      description['type'] as String,
    );

    await _peerConnection!.setRemoteDescription(sdp);

    final signalingState = _peerConnection!.signalingState;
    print('[WebRTCService] Remote description set (${description['type']}).');
    print('[WebRTCService] signalingState: $signalingState');

    // Sprint 6.4 — flip the flag and flush any queued candidates.
    _remoteDescriptionSet = true;
    await _flushPendingCandidates();
  }

  /// Close the PeerConnection without disposing the local stream.
  ///
  /// Used to end a call while keeping the service reusable.
  /// Resets all Sprint 6.4 ICE state so the service can be reused.
  Future<void> close() async {
    if (_peerConnection != null) {
      await _peerConnection!.close();
      _peerConnection = null;
      _remoteDescriptionSet = false;
      _pendingCandidates.clear();
      print('[WebRTCService] PeerConnection closed. ICE state reset.');
    }
  }

  // ---------------------------------------------------------------------------
  // Sprint 7.2 — Call termination & audio routing
  // ---------------------------------------------------------------------------

  /// End the current call: close PeerConnection, reset audio route, and clear
  /// orchestration callbacks.
  ///
  /// The local microphone stream ([_localStream]) is **preserved** so a new
  /// PeerConnection can be created without re-requesting permission.
  ///
  /// This is the single cleanup entry-point. All end-of-call paths (local
  /// hang-up, remote hang-up, future timeout/busy/failure) should use this.
  Future<void> endCall() async {
    print('[WebRTCService] endCall() — starting cleanup…');

    // 1. Close PeerConnection + flush ICE state (existing method).
    await close();

    // 2. Reset audio route to earpiece (application default for next call).
    await _setAudioRouteToDefault();

    // 3. Reset Sprint 7.3 local state.
    _localMuted = false;
    _isSpeakerOn = false;

    // 4. Clear orchestration callbacks to avoid stale references.
    onIceCandidate = null;
    onRemoteTrack = null;
    onPeerConnectionState = null;

    print('[WebRTCService] endCall() complete. Ready for re-initialization.');
  }

  /// Route audio output to the phone earpiece.
  ///
  /// Called when a call connects (remote audio track received). Isolated
  /// behind a helper so the implementation can be swapped (e.g. to
  /// `flutter_incall_manager`) without touching the call lifecycle.
  Future<void> setAudioRouteToEarpiece() async {
    try {
      await Helper.setSpeakerphoneOn(false);
      print('[WebRTCService] Audio routed to earpiece.');
    } catch (e) {
      print('[WebRTCService] Earpiece routing failed: $e');
    }
  }

  /// Restore the application's default audio route (earpiece).
  ///
  /// Called during [endCall] cleanup so the next call starts on the earpiece
  /// regardless of whether the speaker was enabled during the previous call.
  /// Sprint 7.3: changed from `setSpeakerphoneOn(true)` to `false` (earpiece)
  /// to match the app's default routing established in Sprint 7.2.
  Future<void> _setAudioRouteToDefault() async {
    try {
      await Helper.setSpeakerphoneOn(false);
      print('[WebRTCService] Audio route reset to earpiece (default).');
    } catch (e) {
      print('[WebRTCService] Audio route reset failed: $e');
    }
  }

  // ---------------------------------------------------------------------------
  // Sprint 7.3 — Mute / Speaker controls
  // ---------------------------------------------------------------------------

  /// Toggle the local microphone mute state.
  ///
  /// Sets `track.enabled = false` on every audio track in the local stream.
  /// This stops sending audio packets to the remote peer without
  /// disconnecting or renegotiating the PeerConnection.
  ///
  /// Returns the new mute state (`true` = muted, `false` = unmuted).
  bool toggleMute() {
    if (_localStream == null) {
      print('[WebRTCService] toggleMute: No local stream — ignoring.');
      return _localMuted;
    }

    _localMuted = !_localMuted;
    final enabled = !_localMuted; // enabled is the inverse of muted

    for (final track in _localStream!.getAudioTracks()) {
      track.enabled = enabled;
      print('[WebRTCService] Audio track "${track.label}" '
          'enabled=$enabled (muted=$_localMuted)');
    }

    return _localMuted;
  }

  /// Toggle between earpiece and loudspeaker.
  ///
  /// Uses [Helper.setSpeakerphoneOn] from flutter_webrtc.
  /// No PeerConnection recreation needed.
  ///
  /// Returns the new speaker state (`true` = loudspeaker, `false` = earpiece).
  Future<bool> toggleSpeaker() async {
    _isSpeakerOn = !_isSpeakerOn;

    try {
      await Helper.setSpeakerphoneOn(_isSpeakerOn);
      print('[WebRTCService] Speaker toggled: speakerOn=$_isSpeakerOn');
    } catch (e) {
      // Revert on failure.
      _isSpeakerOn = !_isSpeakerOn;
      print('[WebRTCService] Speaker toggle failed: $e');
    }

    return _isSpeakerOn;
  }

  // ---------------------------------------------------------------------------
  // Sprint 6.4 — ICE Candidate Exchange
  // ---------------------------------------------------------------------------

  /// Add a remote ICE candidate received from the signaling server.
  ///
  /// If the remote description has already been set, the candidate is added
  /// to the PeerConnection immediately. Otherwise it is queued in
  /// [_pendingCandidates] and will be flushed automatically when
  /// [setRemoteDescription] completes.
  Future<void> addIceCandidate(RTCIceCandidate candidate) async {
    _ensurePeerConnection('addIceCandidate');

    if (!_remoteDescriptionSet) {
      _pendingCandidates.add(candidate);
      print(
        '[WebRTCService] Candidate queued (remote description not yet set). '
        'queueSize=${_pendingCandidates.length} '
        'sdpMid=${candidate.sdpMid} sdpMLineIndex=${candidate.sdpMLineIndex}',
      );
      return;
    }

    await _addCandidateInternal(candidate);
  }

  /// Drain the pending candidate queue and add each to the PeerConnection.
  ///
  /// Called synchronously after [setRemoteDescription] succeeds.
  Future<void> _flushPendingCandidates() async {
    if (_pendingCandidates.isEmpty) {
      print('[WebRTCService] No pending ICE candidates to flush.');
      return;
    }

    print(
      '[WebRTCService] Flushing ${_pendingCandidates.length} '
      'pending ICE candidate(s)…',
    );

    // Drain into a local copy so any concurrent adds during the async loop
    // don't cause a concurrent-modification issue.
    final candidates = List<RTCIceCandidate>.from(_pendingCandidates);
    _pendingCandidates.clear();

    for (final candidate in candidates) {
      await _addCandidateInternal(candidate);
    }

    print('[WebRTCService] Pending ICE candidate flush complete.');
  }

  /// Low-level helper that calls [addCandidate] on the PeerConnection and
  /// logs the result.
  Future<void> _addCandidateInternal(RTCIceCandidate candidate) async {
    try {
      await _peerConnection!.addCandidate(candidate);
      print(
        '[WebRTCService] Candidate added successfully: '
        'sdpMid=${candidate.sdpMid} '
        'sdpMLineIndex=${candidate.sdpMLineIndex} '
        'candidate=${candidate.candidate}',
      );
    } catch (e, stackTrace) {
      print(
        '[WebRTCService] Candidate rejected: '
        'sdpMid=${candidate.sdpMid} '
        'sdpMLineIndex=${candidate.sdpMLineIndex} '
        'candidate=${candidate.candidate} '
        'error=$e',
      );
      print('[WebRTCService] addCandidate stack trace: $stackTrace');
    }
  }

  /// Guard to ensure PeerConnection exists before SDP operations.
  void _ensurePeerConnection(String caller) {
    if (_peerConnection == null) {
      throw StateError(
        '[WebRTCService] Cannot call $caller — '
        'PeerConnection not initialized. Call initializePeerConnection() first.',
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Diagnostics — getStats() instrumentation
  // ---------------------------------------------------------------------------

  /// Collect and print comprehensive ICE diagnostics via getStats().
  ///
  /// Called automatically on significant ICE state transitions
  /// (connected, completed, failed, disconnected) and can also be
  /// invoked manually from the orchestration layer.
  Future<void> printDiagnostics({String trigger = 'manual'}) async {
    await _printIceDiagnostics(trigger);
  }

  /// Internal diagnostics printer. Calls getStats() and dumps every
  /// candidate-pair, local-candidate, remote-candidate, and transport report.
  Future<void> _printIceDiagnostics(String trigger) async {
    if (_peerConnection == null) {
      print('[ICE-DIAG][$trigger] PeerConnection is null — cannot collect stats.');
      return;
    }

    print('[ICE-DIAG][$trigger] ========== ICE DIAGNOSTICS START ==========');
    print('[ICE-DIAG][$trigger] signalingState: ${_peerConnection!.signalingState}');
    print('[ICE-DIAG][$trigger] iceConnectionState: ${_peerConnection!.iceConnectionState}');
    print('[ICE-DIAG][$trigger] iceGatheringState: ${_peerConnection!.iceGatheringState}');
    print('[ICE-DIAG][$trigger] connectionState: ${_peerConnection!.connectionState}');

    try {
      final stats = await _peerConnection!.getStats();

      // Collect all reports by type for cross-referencing.
      // getStats() returns List<StatsReport>, where each StatsReport has
      // .id, .type, .timestamp, and .values (Map<dynamic, dynamic>).
      final candidatePairs = <String, Map<String, dynamic>>{};
      final localCandidates = <String, Map<String, dynamic>>{};
      final remoteCandidates = <String, Map<String, dynamic>>{};
      final transports = <String, Map<String, dynamic>>{};

      for (final report in stats) {
        final values = Map<String, dynamic>.from(report.values);
        switch (report.type) {
          case 'candidate-pair':
            candidatePairs[report.id] = values;
            break;
          case 'local-candidate':
            localCandidates[report.id] = values;
            break;
          case 'remote-candidate':
            remoteCandidates[report.id] = values;
            break;
          case 'transport':
            transports[report.id] = values;
            break;
        }
      }

      // --- Local Candidates ---
      print('[ICE-DIAG][$trigger] --- LOCAL CANDIDATES (${localCandidates.length}) ---');
      for (final entry in localCandidates.entries) {
        final v = entry.value;
        print(
          '[ICE-DIAG][$trigger]   id=${entry.key} '
          'type=${v['candidateType']} protocol=${v['protocol']} '
          'address=${v['address'] ?? v['ip']} port=${v['port']} '
          'priority=${v['priority']} networkType=${v['networkType']}',
        );
      }

      // --- Remote Candidates ---
      print('[ICE-DIAG][$trigger] --- REMOTE CANDIDATES (${remoteCandidates.length}) ---');
      for (final entry in remoteCandidates.entries) {
        final v = entry.value;
        print(
          '[ICE-DIAG][$trigger]   id=${entry.key} '
          'type=${v['candidateType']} protocol=${v['protocol']} '
          'address=${v['address'] ?? v['ip']} port=${v['port']} '
          'priority=${v['priority']}',
        );
      }

      // --- Candidate Pairs ---
      print('[ICE-DIAG][$trigger] --- CANDIDATE PAIRS (${candidatePairs.length}) ---');
      for (final entry in candidatePairs.entries) {
        final v = entry.value;
        final localId = v['localCandidateId'] as String?;
        final remoteId = v['remoteCandidateId'] as String?;
        final localInfo = localCandidates[localId];
        final remoteInfo = remoteCandidates[remoteId];

        print(
          '[ICE-DIAG][$trigger]   pair=${entry.key} '
          'state=${v['state']} nominated=${v['nominated']} '
          'writable=${v['writable']} readable=${v['readable']}',
        );
        print(
          '[ICE-DIAG][$trigger]     local: ${localInfo?['candidateType']} '
          '${localInfo?['protocol']} ${localInfo?['address'] ?? localInfo?['ip']}:${localInfo?['port']}',
        );
        print(
          '[ICE-DIAG][$trigger]     remote: ${remoteInfo?['candidateType']} '
          '${remoteInfo?['protocol']} ${remoteInfo?['address'] ?? remoteInfo?['ip']}:${remoteInfo?['port']}',
        );
        print(
          '[ICE-DIAG][$trigger]     bytesSent=${v['bytesSent']} '
          'bytesReceived=${v['bytesReceived']} '
          'packetsSent=${v['packetsSent']} '
          'packetsReceived=${v['packetsReceived']}',
        );
        print(
          '[ICE-DIAG][$trigger]     currentRoundTripTime=${v['currentRoundTripTime']} '
          'totalRoundTripTime=${v['totalRoundTripTime']} '
          'requestsSent=${v['requestsSent']} '
          'requestsReceived=${v['requestsReceived']} '
          'responsesSent=${v['responsesSent']} '
          'responsesReceived=${v['responsesReceived']} '
          'consentRequestsSent=${v['consentRequestsSent']}',
        );
      }

      // --- Transports ---
      print('[ICE-DIAG][$trigger] --- TRANSPORTS (${transports.length}) ---');
      for (final entry in transports.entries) {
        final v = entry.value;
        print(
          '[ICE-DIAG][$trigger]   id=${entry.key} '
          'dtlsState=${v['dtlsState']} '
          'selectedCandidatePairId=${v['selectedCandidatePairId']} '
          'localCertificateId=${v['localCertificateId']}',
        );
      }

      // --- Receivers (audio verification) ---
      // receivers is a Future<List<RTCRtpReceiver>>, must await.
      final receiverList = await _peerConnection!.receivers;
      print('[ICE-DIAG][$trigger] --- RECEIVERS (${receiverList.length}) ---');
      for (final receiver in receiverList) {
        final track = receiver.track;
        print(
          '[ICE-DIAG][$trigger]   receiverId=${receiver.receiverId} '
          'kind=${track?.kind} enabled=${track?.enabled} '
          'muted=${track?.muted} id=${track?.id}',
        );
      }

      print('[ICE-DIAG][$trigger] ========== ICE DIAGNOSTICS END ==========');
    } catch (e, stackTrace) {
      print('[ICE-DIAG][$trigger] getStats() failed: $e');
      print('[ICE-DIAG][$trigger] stack trace: $stackTrace');
    }
  }

  // ---------------------------------------------------------------------------
  // Resource cleanup
  // ---------------------------------------------------------------------------

  /// Close the PeerConnection and release the local media stream.
  ///
  /// Safe to call even if [initialize] or [initializePeerConnection] was
  /// never called.
  Future<void> dispose() async {
    // 1. Close PeerConnection first.
    await close();

    // 2. Stop tracks and dispose local stream.
    if (_localStream != null) {
      for (final track in _localStream!.getTracks()) {
        await track.stop();
      }
      await _localStream!.dispose();
      _localStream = null;
      print('[WebRTCService] Local stream disposed.');
    }
  }
}
