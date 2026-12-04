import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'package:pingme/services/call/call_media.dart';

StatsReport report(String id, String type, Map<String, dynamic> values) => StatsReport(id, type, 0, values);

List<StatsReport> call({required String local, required String remote, bool viaTransport = true}) => [
      report('L1', 'local-candidate', {'candidateType': local}),
      report('R1', 'remote-candidate', {'candidateType': remote}),
      report('L2', 'local-candidate', {'candidateType': 'relay'}),
      report('R2', 'remote-candidate', {'candidateType': 'relay'}),
      // A pair that was tried but isn't the one in use.
      report('P2', 'candidate-pair', {'localCandidateId': 'L2', 'remoteCandidateId': 'R2', 'state': 'failed'}),
      report('P1', 'candidate-pair', {
        'localCandidateId': 'L1',
        'remoteCandidateId': 'R1',
        'state': 'succeeded',
        'nominated': !viaTransport,
      }),
      if (viaTransport) report('T1', 'transport', {'selectedCandidatePairId': 'P1'}),
    ];

void main() {
  test('a direct connection is not relayed', () {
    expect(usesRelay(call(local: 'host', remote: 'srflx')), isFalse);
    expect(usesRelay(call(local: 'srflx', remote: 'prflx')), isFalse);
  });

  test('relayed when either side goes through TURN', () {
    expect(usesRelay(call(local: 'relay', remote: 'srflx')), isTrue);
    expect(usesRelay(call(local: 'host', remote: 'relay')), isTrue);
  });

  test('older WebRTC without a transport report: uses the nominated pair', () {
    expect(usesRelay(call(local: 'relay', remote: 'host', viaTransport: false)), isTrue);
    expect(usesRelay(call(local: 'host', remote: 'host', viaTransport: false)), isFalse);
  });

  test('nothing connected yet: not relayed', () {
    expect(usesRelay([report('L1', 'local-candidate', {'candidateType': 'relay'})]), isFalse);
  });
}
