/// Call lifecycle state machine — Sprint 7.3.
///
/// Progression:
///   idle → calling → connecting → connected → idle
///   idle → incoming → connecting → connected → idle
///
/// Sprint 7.1 introduced idle / outgoing / incoming / inCall.
/// Sprint 7.3 renames `outgoing` → `calling` and splits `inCall` into
/// `connecting` (WebRTC negotiation) and `connected` (media flowing).
enum CallState {
  /// No call in progress. Default state.
  idle,

  /// Local user sent a call invitation. Waiting for accept/reject.
  calling,

  /// Remote user sent a call invitation. Waiting for local decision.
  incoming,

  /// Call accepted. WebRTC offer/answer/ICE negotiation in progress.
  /// Media is not yet flowing.
  connecting,

  /// PeerConnection is connected and media is flowing.
  /// Timer starts here. Mute and speaker controls are active.
  connected,
}
