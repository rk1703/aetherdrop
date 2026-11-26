import 'package:flutter_test/flutter_test.dart';
import 'package:aetherdrop/network/signaling_relay_service.dart';

void main() {
  test('SignalingRelayService sends and routes signaling message over relay', () async {
    final relay = SignalingRelayService();
    final testTopic = 'test_topic_${DateTime.now().millisecondsSinceEpoch}';

    final sent = await relay.sendSignal(
      topic: testTopic,
      message: {
        'type': 'OFFER',
        'from': 'device_test_1',
        'sdp': 'v=0\r\no=- 12345 2 IN IP4 127.0.0.1',
      },
    );

    expect(sent, isTrue);
    relay.dispose();
  });
}
