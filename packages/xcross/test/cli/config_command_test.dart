// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:collection';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:cli_kit/host/linux/linux_host.dart';
import 'package:cli_kit/host/windows/windows_host.dart';
import 'package:cli_kit/shared/tui/tui.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xcross/src/composition/cli/runner.dart';
import 'package:xcross/src/host/shared/config/posix_config_host.dart';
import 'package:xcross/src/host/windows/config/windows_config_host.dart';
import 'package:xcross/src/shared/cli/basic/config_command.dart';
import 'package:xcross/src/shared/cli/basic/config_tui_controller.dart';
import 'package:xcross/src/shared/config/config.dart';
import 'package:xcross/src/shared/config/config_store.dart';

import 'runtime_fixture.dart';

void main() {
  late Directory temporary;
  late XcrossConfigStore store;

  setUp(() {
    temporary = Directory.systemTemp.createTempSync('xcross-config-command-');
    store = XcrossConfigStore(
      LinuxHost(),
      policy: const PosixConfigHost(),
      directory: temporary.path,
      environment: const {},
    );
  });
  tearDown(() => temporary.deleteSync(recursive: true));

  /// A store for the host the tests run on, so `config validate` is exercised
  /// on Windows too (the shared [store] uses Linux paths and policy).
  XcrossConfigStore nativeStore() => XcrossConfigStore(
    Platform.isWindows ? WindowsHost() : LinuxHost(),
    policy: Platform.isWindows
        ? const WindowsConfigHost()
        : const PosixConfigHost(),
    directory: temporary.path,
    environment: const {},
  );

  test('runner registers top-level config command', () {
    expect(
      XcrossCli.buildRunner(
        testApplication(),
        configTerminal: TestTerminal(),
      ).commands['config'],
      isA<ConfigCommand>(),
    );
  });

  test('runner omits configured top-level commands', () async {
    final runner = XcrossCli.buildRunner(
      testApplication(),
      configTerminal: TestTerminal(),
      excludedCommands: const ['setup', 'config'],
    );

    expect(runner.commands, isNot(contains('setup')));
    expect(runner.commands, isNot(contains('config')));
    expect(runner.commands, contains('auth'));
    await expectLater(
      runner.run(['setup']),
      throwsA(
        isA<UsageException>().having(
          (error) => error.message,
          'message',
          contains('Could not find a command named "setup"'),
        ),
      ),
    );
  });

  test(
    'controller switches tabs in both directions and clamps selection',
    () async {
      final controller = ConfigTuiController(
        XcrossConfig(),
        paths: store.host.paths,
      );
      await handle(controller, TuiKey.backTab);
      expect(controller.tab, ConfigTab.commands);
      await handle(controller, TuiKey.tab);
      await handle(controller, TuiKey.right);
      expect(controller.tab, ConfigTab.toolchains);
      await handle(controller, TuiKey.left);
      expect(controller.tab, ConfigTab.roots);
      await handle(controller, TuiKey.up);
      expect(controller.selection, controller.itemCount - 1);
      await handle(controller, TuiKey.down);
      expect(controller.selection, 0);
    },
  );

  test('controller edits fixed rows and adds and edits map entries', () async {
    final controller = ConfigTuiController(
      XcrossConfig(),
      paths: store.host.paths,
    );
    await handle(controller, TuiKey.enter, answers: ['/opt/darwin']);
    expect(controller.config.roots.darwinSdk, '/opt/darwin');

    controller.tab = ConfigTab.toolchains;
    controller.selection = 1;
    await handle(controller, TuiKey.enter, answers: ['/llvm/a, /llvm/b']);
    expect(controller.config.toolchains.llvm, ['/llvm/a', '/llvm/b']);

    controller.tab = ConfigTab.tools;
    controller.selection = 0;
    await handle(
      controller,
      TuiKey.enter,
      answers: ['Clang.EXE', '/bin/clang'],
    );
    expect(controller.config.tools, {'Clang.EXE': '/bin/clang'});
    controller.selection = 0;
    await handle(controller, TuiKey.enter, answers: ['/usr/bin/clang']);
    expect(controller.config.tools['Clang.EXE'], '/usr/bin/clang');

    controller.tab = ConfigTab.environment;
    controller.selection = 0;
    await handle(controller, TuiKey.enter, answers: ['PATH', '/one, /two']);
    expect(controller.config.environment['PATH'], ['/one', '/two']);

    controller.tab = ConfigTab.commands;
    controller.selection = 0;
    await handle(controller, TuiKey.enter, answers: ['setup']);
    expect(controller.config.excludedCommands, {'setup'});
  });

  test('controller preserves distinct POSIX tool names', () async {
    final controller = ConfigTuiController(
      XcrossConfig(tools: const {'clang': '/bin/clang'}),
      paths: LinuxHost().paths,
    )..tab = ConfigTab.tools;
    controller.selection = 1;
    await handle(
      controller,
      TuiKey.enter,
      answers: [' CLANG.EXE ', '/bin/other'],
    );
    expect(controller.config.tools, {
      'clang': '/bin/clang',
      'CLANG.EXE': '/bin/other',
    });
  });

  test(
    'controller uses selected Windows tool normalization on POSIX',
    () async {
      final controller = ConfigTuiController(
        XcrossConfig(),
        paths: WindowsHost().paths,
      )..tab = ConfigTab.tools;
      for (final suffix in ['.EXE', '.CMD', '.BAT', '.COM']) {
        controller.selection = controller.config.tools.length;
        await handle(
          controller,
          TuiKey.enter,
          answers: [' ClAnG$suffix ', r'C:\tools\clang.exe'],
        );
        expect(controller.config.tools, {'clang': r'C:\tools\clang.exe'});
      }
      controller.selection = 0;
      await handle(controller, TuiKey.enter, answers: ['']);
      expect(controller.config.tools, isEmpty);
    },
  );

  test('delete requires confirmation and ignores Add row', () async {
    final controller = ConfigTuiController(
      XcrossConfig(tools: const {'clang': '/bin/clang'}),
      paths: store.host.paths,
    )..tab = ConfigTab.tools;
    await handle(controller, TuiKey.delete, confirmations: [false]);
    expect(controller.config.tools, contains('clang'));
    await handle(controller, TuiKey.delete, confirmations: [true]);
    expect(controller.config.tools, isEmpty);
    expect(controller.dirty, isTrue);
    await handle(controller, TuiKey.delete, confirmations: [true]);
    expect(controller.config.tools, isEmpty);
  });

  test('save resets dirty state and discard restores saved state', () async {
    final controller = ConfigTuiController(
      XcrossConfig(),
      paths: store.host.paths,
    );
    XcrossConfig? saved;
    await handle(controller, TuiKey.enter, answers: ['/first']);
    expect(controller.dirty, isTrue);
    await handle(
      controller,
      TuiKey.save,
      save: (config) async {
        saved = config;
        return '/config.yaml';
      },
    );
    expect(controller.dirty, isFalse);
    expect(controller.status, 'Saved /config.yaml');
    expect(saved!.roots.darwinSdk, '/first');

    await handle(controller, TuiKey.enter, answers: ['/second']);
    await handle(controller, TuiKey.discard, confirmations: [false]);
    expect(controller.config.roots.darwinSdk, '/second');
    await handle(controller, TuiKey.discard, confirmations: [true]);
    expect(controller.config.roots.darwinSdk, '/first');
    expect(controller.dirty, isFalse);
  });

  test('quit confirms only when dirty and validate reports status', () async {
    final clean = ConfigTuiController(XcrossConfig(), paths: store.host.paths);
    expect(await handle(clean, TuiKey.quit), isTrue);
    await handle(clean, TuiKey.validate);
    expect(clean.status, 'Configuration is valid.');

    await handle(clean, TuiKey.enter, answers: ['/changed']);
    expect(await handle(clean, TuiKey.quit, confirmations: [false]), isFalse);
    expect(await handle(clean, TuiKey.quit, confirmations: [true]), isTrue);
  });

  test('controller reports expected config and file failures', () async {
    final controller = ConfigTuiController(
      XcrossConfig(),
      paths: store.host.paths,
    );
    await handle(
      controller,
      TuiKey.validate,
      validate: (_) => throw const XcrossConfigException('invalid value'),
    );
    expect(controller.status, contains('invalid value'));

    await handle(
      controller,
      TuiKey.save,
      save: (_) async => throw const FileSystemException('write failed'),
    );
    expect(controller.status, contains('write failed'));
  });

  test('controller does not hide unexpected programming errors', () async {
    final controller = ConfigTuiController(
      XcrossConfig(),
      paths: store.host.paths,
    );
    await expectLater(
      handle(
        controller,
        TuiKey.validate,
        validate: (_) => throw StateError('unexpected'),
      ),
      throwsStateError,
    );
  });

  test('render includes ANSI redraw, tabs, rows, actions, and selection', () {
    final controller =
        ConfigTuiController(
            XcrossConfig(
              tools: const {'clang': '/bin/clang'},
              environment: const {
                'PATH': ['/one', '/two'],
              },
            ),
            paths: store.host.paths,
          )
          ..tab = ConfigTab.tools
          ..selection = 1;
    final output = controller.render();
    final plain = output.replaceAll(RegExp(r'\x1b\[[0-9;]*[A-Za-z]'), '');
    expect(output, startsWith(AnsiTuiRenderer.clearScreen));
    expect(output, contains(AnsiTuiStyle.title));
    expect(output, contains(AnsiTuiStyle.selectedTab));
    expect(output, contains(AnsiTuiStyle.selectedRow));
    expect(output, contains(AnsiTuiStyle.actionBackgrounds.first));
    expect(plain, contains('xcross config'));
    expect(plain, contains('Tools'));
    expect(plain, contains('clang: /bin/clang'));
    expect(plain, contains('› + Add'));
    expect(plain, contains('Save'));
    expect(plain, contains('Validate'));
    expect(plain, contains('Discard'));
    expect(plain, contains('Quit'));
    expect(plain, contains('Tab/←/→ tabs'));
  });

  test('plain rendering emits one frame and incremental updates', () {
    final controller = ConfigTuiController(
      XcrossConfig(),
      paths: store.host.paths,
    );
    final frame = controller.render(ansi: false);
    final update = controller.renderPlainUpdate();

    expect(frame, contains('=== xcross config ==='));
    expect(update, '[Roots] > darwinSdk: <unset>');
    expect(update, isNot(contains('\x1b[')));
  });

  test(
    'interactive command restores terminal modes around prompts and exit',
    () async {
      final terminal = FakeTerminal(
        bytes: [13, 113],
        lines: ['/opt/flutter', 'y'],
      );
      final runner = CommandRunner<void>('xcross', 'test')
        ..addCommand(
          ConfigCommand(
            store: store,
            terminal: terminal,
            writeLine: (_) {},
            terminalEnvironment: const {},
          ),
        );
      await runner.run(['config']);
      expect(terminal.modeChanges, [
        'raw',
        'cooked',
        'raw',
        'cooked',
        'raw',
        'cooked',
      ]);
      expect(terminal.output.join(), contains('\x1b[2J\x1b[H'));
      expect(store.selectedFile(), isNull);
    },
  );

  test(
    testOn: '!windows',
    'show separates its header from exact YAML output',
    () async {
      final executable = File(p.join(temporary.path, 'tool'))
        ..writeAsStringSync('#!/bin/sh\n');
      Process.runSync('chmod', ['755', executable.path]);
      final showStore = XcrossConfigStore(
        LinuxHost(),
        policy: const PosixConfigHost(),
        directory: temporary.path,
        environment: const {},
      );
      final config = XcrossConfig(
        roots: XcrossConfigRoots(darwinSdk: temporary.path),
        tools: {'tool': executable.path},
      );
      await showStore.save(config);
      final output = StringBuffer();
      final runner = CommandRunner<void>('xcross', 'test')
        ..addCommand(
          ConfigCommand(
            store: showStore,
            terminal: FakeTerminal(interactive: false),
            writeLine: output.writeln,
          ),
        );

      await runner.run(['config', 'show']);
      expect(
        output.toString(),
        'Selected: ${showStore.selectedFile()!.path}\n${config.toYaml()}',
      );
      output.clear();
      await runner.run(['config', 'validate']);
      expect(output.toString(), 'Configuration is valid.\n');
    },
  );

  test('interactive command requires a TTY', () async {
    final runner = CommandRunner<void>('xcross', 'test')
      ..addCommand(
        ConfigCommand(
          store: store,
          terminal: FakeTerminal(interactive: false),
          writeLine: (_) {},
        ),
      );
    await expectLater(
      runner.run(['config']),
      throwsA(
        predicate((error) => error.toString().contains('requires a TTY')),
      ),
    );
  });

  test('validate rejects a missing configured tool', () async {
    final store = nativeStore();
    await store.save(
      XcrossConfig(tools: {'missing': p.join(temporary.path, 'missing')}),
    );
    final runner = CommandRunner<void>('xcross', 'test')
      ..addCommand(
        ConfigCommand(
          store: store,
          terminal: FakeTerminal(interactive: false),
          writeLine: (_) {},
        ),
      );
    await expectLater(
      runner.run(['config', 'validate']),
      throwsA(isA<XcrossConfigException>()),
    );
  });

  for (final (warnings, summary) in [
    (<String>[], 'Configuration is valid.'),
    (['a'], 'Configuration is valid, with 1 warning.'),
    (['a', 'b'], 'Configuration is valid, with 2 warnings.'),
  ]) {
    test('validate prints ${warnings.length} warning(s)', () async {
      final store = nativeStore();
      await store.save(XcrossConfig());
      final output = <String>[];
      final runner = CommandRunner<void>('xcross', 'test')
        ..addCommand(
          ConfigCommand(
            store: store,
            terminal: FakeTerminal(interactive: false),
            writeLine: output.add,
            validateWarnings: (_) async => warnings,
          ),
        );
      await runner.run(['config', 'validate']);
      expect(output, [for (final w in warnings) 'Warning: $w', summary]);
    });
  }

  test('validate routes warnings to writeWarning', () async {
    final store = nativeStore();
    await store.save(XcrossConfig());
    final output = <String>[];
    final warned = <String>[];
    final runner = CommandRunner<void>('xcross', 'test')
      ..addCommand(
        ConfigCommand(
          store: store,
          terminal: FakeTerminal(interactive: false),
          writeLine: output.add,
          validateWarnings: (_) async => ['shadowed'],
          writeWarning: warned.add,
        ),
      );
    await runner.run(['config', 'validate']);
    expect(warned, ['shadowed']);
    expect(output, ['Configuration is valid, with 1 warning.']);
  });

  test('validate errors throw before warnings are computed', () async {
    final store = nativeStore();
    await store.save(
      XcrossConfig(tools: {'missing': p.join(temporary.path, 'missing')}),
    );
    var called = false;
    final runner = CommandRunner<void>('xcross', 'test')
      ..addCommand(
        ConfigCommand(
          store: store,
          terminal: FakeTerminal(interactive: false),
          writeLine: (_) {},
          validateWarnings: (_) async {
            called = true;
            return const [];
          },
        ),
      );
    await expectLater(
      runner.run(['config', 'validate']),
      throwsA(isA<XcrossConfigException>()),
    );
    expect(called, isFalse);
  });
}

@internal
Future<bool> handle(
  ConfigTuiController controller,
  TuiKey key, {
  List<String> answers = const [],
  List<bool> confirmations = const [],
  Future<String> Function(XcrossConfig config)? save,
  void Function(XcrossConfig config)? validate,
}) {
  final answerQueue = Queue<String>.of(answers);
  final confirmationQueue = Queue<bool>.of(confirmations);
  return controller.handle(
    key,
    prompt: (_) => answerQueue.isEmpty ? null : answerQueue.removeFirst(),
    confirm: (_) =>
        confirmationQueue.isNotEmpty && confirmationQueue.removeFirst(),
    save: save ?? (_) async => '/config.yaml',
    validate: validate ?? (_) {},
  );
}

@internal
final class FakeTerminal implements TuiTerminal {
  FakeTerminal({
    this.interactive = true,
    List<int> bytes = const [],
    List<String> lines = const [],
  }) : _bytes = Queue<int>.of(bytes),
       _lines = Queue<String>.of(lines);

  final bool interactive;
  final Queue<int> _bytes;
  final Queue<String> _lines;
  final output = <String>[];
  final modeChanges = <String>[];

  @override
  bool get isInteractive => interactive;

  @override
  void enterRaw() => modeChanges.add('raw');

  @override
  void leaveRaw() => modeChanges.add('cooked');

  @override
  int readByte() => _bytes.removeFirst();

  @override
  String? readLine() => _lines.isEmpty ? null : _lines.removeFirst();

  @override
  void write(String value) => output.add(value);
}
