/// Call invitation state machine for Sprint 7.1.
///
/// Tracks the lifecycle of a call invitation *before* WebRTC negotiation
/// begins. The existing SDP/ICE flow only starts after both sides reach
/// [inCall].
enum CallState {
  /// Default — no call invitation in progress.
  idle,

  /// Caller has sent a `call` message and is waiting for `accept` or `reject`.
  outgoing,

  /// Receiver has received a `call` message and is deciding whether to
  /// accept or reject.
  incoming,

  /// Both sides have agreed (`accept` exchanged). The existing WebRTC
  /// offer/answer/ICE flow is now in progress or completed.
  inCall,
}
