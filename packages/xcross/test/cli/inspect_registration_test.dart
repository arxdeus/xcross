import 'package:test/test.dart';
import 'package:xcross/src/composition/cli/runner.dart';
import 'package:xcross/src/shared/cli/basic/inspect_command.dart';

import 'runtime_fixture.dart';

void main() {
  final runner = XcrossCli.buildRunner(
    testApplication(),
    configTerminal: TestTerminal(),
  );

  test('the top-level runner registers inspect', () {
    final inspect = runner.commands['inspect']!;
    expect(inspect, isA<InspectCommand>());
    expect(
      runner.argParser.parse(['inspect', 'devices']).command?.command?.name,
      'devices',
    );
    expect(
      runner.argParser.parse(['inspect', 'project']).command?.command?.name,
      'project',
    );
  });

  test('inspect --json owns stdout; the plain summary does not', () {
    expect(
      XcrossCli.ownsMachineStdout(['inspect', 'app.ipa', '--json'], runner),
      isTrue,
    );
    expect(
      XcrossCli.ownsMachineStdout(['inspect', 'app.ipa'], runner),
      isFalse,
    );
  });

  test('inspect devices --json owns stdout', () {
    expect(
      XcrossCli.ownsMachineStdout([
        'inspect',
        'devices',
        '--watch',
        '--json',
      ], runner),
      isTrue,
    );
    expect(
      XcrossCli.ownsMachineStdout(['inspect', 'devices', '--watch'], runner),
      isFalse,
    );
  });

  test('inspect project --json owns stdout', () {
    expect(
      XcrossCli.ownsMachineStdout(['inspect', 'project', '--json'], runner),
      isTrue,
    );
    expect(
      XcrossCli.ownsMachineStdout([
        '-v',
        'inspect',
        'project',
        '--json',
      ], runner),
      isTrue,
    );
    expect(
      XcrossCli.ownsMachineStdout(['inspect', 'project'], runner),
      isFalse,
    );
  });
}
