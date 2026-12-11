import 'package:args/command_runner.dart';
import 'package:test/test.dart';
import 'package:xcross/src/composition/cli/compose_run_command.dart';
import 'package:xcross/src/composition/cli/flutter_run_command.dart';
import 'package:xcross/src/shared/errors/errors.dart';
import 'package:xcross/src/shared/models/pack_result.dart';

import '../device/test_log_output.dart';
import 'runtime_fixture.dart';

void main() {
  const pack = PackResult(outputPath: 'build/App.app', bundleId: 'app.test');

  test('Flutter run stops before building when precheck fails', () async {
    final events = <String>[];
    final application = testApplication();
    final runner = CommandRunner<void>('xcross', 'test')
      ..addCommand(
        FlutterRunCommand.withSeams(
          application.runtime,
          application.pymd,
          sockets: application.sockets,
          precheck: ({required mode, selector}) {
            events.add('precheck:$selector');
            return Future.error(
              XcrossError('[device.ios_unsupported] Phone runs iOS 16.'),
            );
          },
          pack: (_) async {
            events.add('build');
            return pack;
          },
          runDevice:
              ({
                required pack,
                required selector,
                required mode,
                required launchProfile,
              }) async {
                events.add('run');
              },
        ),
      );

    await expectLater(
      runner.run(['run', '-d', 'U1']),
      throwsA(isA<XcrossError>()),
    );
    expect(events, ['precheck:U1']);
  });

  test('Compose run does not build when precheck fails', () async {
    final events = <String>[];
    final runner = CommandRunner<void>('xcross', 'test')
      ..addCommand(
        ComposeRunCommand.withSeams(
          log: testLog(),
          files: testRuntime().host.fileSystem,
          projectRoot: '/test/project',
          precheck: ({required mode, selector}) {
            events.add('precheck');
            return Future.error(
              XcrossError('[device.ios_unsupported] Phone runs iOS 16.'),
            );
          },
          packOperation:
              ({
                required options,
                required requireRunnableApp,
                required targetPlatform,
              }) async {
                events.add('build');
                return pack;
              },
          runDevice:
              ({
                required pack,
                required selector,
                required mode,
                required launchProfile,
                onRestartRequested,
              }) async {
                events.add('run');
              },
        ),
      );

    await expectLater(runner.run(['run']), throwsA(isA<XcrossError>()));
    expect(events, ['precheck']);
  });
}
