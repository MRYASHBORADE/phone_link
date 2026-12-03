// Replaces the default counter test from `flutter create`, which would not
// compile against this app. Real tests: link_monitor_test.dart,
// protocol_test.dart, config_test.dart.
import 'package:flutter_test/flutter_test.dart';
import 'package:phone_link/core/labels.dart';
import 'package:phone_link/core/link_monitor.dart';

void main() {
  test('every state has a label', () {
    for (final s in LinkState.values) {
      expect(stateLabel(s), isNotEmpty);
    }
  });
}
