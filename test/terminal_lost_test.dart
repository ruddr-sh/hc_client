import 'package:hc_client/hc_client.dart';
import 'package:test/test.dart';

import 'support/records.dart';

void main() {
  group('Given a terminal that hc lists as finished,', () {
    HcTerminal finishedFor(String reason) => HcTerminal.fromJson({
      ...demoRecord('t1'),
      'state': 'finished',
      'reason': reason,
    });

    test('when its reason is server_stop, hc having been stopped, '
        'then it is lost.', () {
      expect(finishedFor('server_stop').lost, isTrue);
    });

    test('when its reason is stopped_by_restart, '
        'then it is lost.', () {
      expect(finishedFor('stopped_by_restart').lost, isTrue);
    });

    test('when its reason is host_shutdown, '
        'then it is lost.', () {
      expect(finishedFor('host_shutdown').lost, isTrue);
    });

    test('when its reason is holder_lost, '
        'then it is lost.', () {
      expect(finishedFor('holder_lost').lost, isTrue);
    });

    test('when its reason is exited, '
        'then it is not lost.', () {
      expect(finishedFor('exited').lost, isFalse);
    });

    test('when its reason is killed, '
        'then it is not lost.', () {
      expect(finishedFor('killed').lost, isFalse);
    });
  });
}
