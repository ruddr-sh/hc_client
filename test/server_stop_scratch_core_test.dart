@Tags(['hc'])
@Timeout(Duration(minutes: 2))
library;

import 'package:hc_client/hc_client.dart';
import 'package:hc_client/testing.dart';
import 'package:test/test.dart';

import 'support/records.dart';
import 'support/waits.dart';

/// Stops a real hc core of the test's own: `dart test -P hc`.
void main() {
  test('Given a terminal running `sleep 600`, followed by a gateway, '
      'when `hc server stop` stops hc, '
      'then the gateway holds it as lost.', () async {
    final core = await ScratchCore.start();
    addTearDown(core.stop);
    final gateway = HcGateway(socketPath: core.socketPath, filter: demo);
    addTearDown(gateway.stop);
    final resync = next<HcResync>(gateway);
    gateway.start();
    await resync;
    final terminal = await gateway.run(
      argv: ['sleep', '600'],
      cwd: core.home,
      labels: demo,
    );
    final ended = gateway.changes.firstWhere(
      (_) => gateway.terminals[terminal.address]?.live == false,
    );

    await core.hc(['server', 'stop']);
    await ended.timeout(const Duration(seconds: 30));

    final last = gateway.terminals[terminal.address]!;
    expect((last.reason, last.lost), ('server_stop', true));
  });
}
