// Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
// xcross: https://github.com/arxdeus/xcross
// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:io';

import 'package:cli_kit/shared/errors/errors.dart';
import 'package:cli_kit/shared/platform/platform_host.dart';
import 'package:cli_kit/shared/process/process.dart';
import 'package:meta/meta.dart';

/// Leaves Podfile evaluation, hooks and lockfile management to CocoaPods.
@internal
Future<bool> installPods<T extends PlatformHostInterface>({
  required ProcessRunner<T> runner,
  required String directory,
  Map<String, String> environment = const {},
}) async {
  final paths = runner.host.paths;
  final p = paths.context;
  final root = p.normalize(p.absolute(directory));
  bool exists(String path) => runner.host.fileSystem.file(path).existsSync();
  if (!exists(p.join(root, 'Podfile'))) return false;

  final command = await resolvePodCommand(
    runner,
    root,
    environment: environment,
  );
  final base = runner.host.environment.overlay(
    runner.effectiveEnvironment,
    environment,
  );
  String? env(String key) => runner.environmentValue(base, key);
  final fs = runner.host.fileSystem;
  final tmp = await fs
      .directory(paths.temporaryRoot)
      .createTemp('xcross-pod-install-');
  try {
    final lib = p.join(paths.temporaryRoot, p.basename(tmp.path));
    await fs.file(p.join(lib, '$_helperName.rb')).writeAsString(_helper);
    await runner.runTool(
      command.executable,
      [
        if (command.tool == 'bundle') ...['exec', 'pod'],
        'install',
      ],
      workingDirectory: root,
      environment: {
        // CocoaPods 1.16 deletes a locked download-cache file before closing
        // it, which fails on Windows. Project Pods and lockfiles still work.
        if (runner.host.fileSystem case OpenFileDeletionPolicy(
          canDeleteOpenFiles: false,
        ))
          'COCOAPODS_SKIP_CACHE': '1',
        ...environment,
        'RUBYLIB': runner.host.environment.joinPathList([lib, ?env('RUBYLIB')]),
        'RUBYOPT': ['-r$_helperName', ?env('RUBYOPT')].join(' '),
        // Archives made on macOS can hold AppleDouble files (._Name) that only
        // its own tar consumes. Elsewhere one lands beside the top folder, so
        // CocoaPods does not flatten the pod and then deletes all its files.
        // GNU tar reads the first variable and bsdtar the other.
        'TAR_OPTIONS': [?env('TAR_OPTIONS'), '--exclude=._*'].join(' '),
        'TAR_READER_OPTIONS': [
          ?env('TAR_READER_OPTIONS'),
          'tar:mac-ext',
        ].join(','),
      },
      label: 'pod install',
    );
  } on ProcessException catch (error) {
    throw CliError(
      'Could not launch ${command.tool} in $root: $error\n${command.hint}',
    );
  } finally {
    await tmp.delete(recursive: true);
  }
  final project = p.join(root, 'Pods', 'Pods.xcodeproj', 'project.pbxproj');
  if (!exists(project)) {
    throw CliError(
      'pod install succeeded but $project is missing. Check the Podfile project generation settings.',
    );
  }
  return true;
}

const _helperName = 'xcross_pod_install';

const _helper = r'''
require 'json'
require 'open3'

# CocoaPods expects GNU tar on Windows and passes --force-local to any tar.exe.
# The one from MSYS fails on symlinks listed before their target, which macOS
# frameworks have. Use the bsdtar that ships with Windows, without that flag.
if Gem.win_platform?
  module XcrossPodTar
    def popen3(*command, **options, &block)
      tar = File.join(ENV['SystemRoot'].to_s, 'System32', 'tar.exe')
      if command.last == '--force-local' && File.file?(tar)
        command = [tar, *command[1...-1]]
      end
      super(*command, **options, &block)
    end
  end
  Open3.singleton_class.prepend(XcrossPodTar)
end

# Installs without the tar options above cached tarball pods with no files.
# CocoaPods would keep serving those. rmdir only ever removes empty folders.
begin
  home = ENV['CP_HOME_DIR']
  cache = ENV['CP_CACHE_DIR'] ||
          (home ? File.join(home, 'cache') : File.join(Dir.home, 'Library/Caches/CocoaPods'))
  pods = File.join(File.expand_path(cache), 'Pods')
  Dir.glob('Release/*/*', base: pods).each do |slug|
    pod = File.join(pods, slug)
    next unless File.directory?(pod) && Dir.empty?(pod)
    spec = JSON.parse(File.read(File.join(pods, 'Specs', "#{slug}.podspec.json")))
    Dir.rmdir(pod) if spec['source'].to_h['http'].to_s.match?(/\.(tgz|tbz|txz|tar(\.\w+)?)$/)
  rescue SystemCallError, JSON::ParserError
    next
  end
rescue ArgumentError, SystemCallError
  # Dir.home fails without a home folder, and then there is no cache either.
end
''';

@internal
final class PodCommand {
  const PodCommand({
    required this.tool,
    required this.executable,
    required this.hint,
  });

  final String tool;
  final String executable;
  final String hint;
}

/// Select the same launcher for installation and read-only diagnostics.
@internal
Future<PodCommand> resolvePodCommand<T extends PlatformHostInterface>(
  ProcessRunner<T> runner,
  String root, {
  Map<String, String> environment = const {},
}) async {
  final p = runner.host.paths.context;
  bool exists(String path) => runner.host.fileSystem.file(path).existsSync();
  final env = runner.host.environment.overlay(
    runner.effectiveEnvironment,
    environment,
  );
  // Mobile projects often keep the Gemfile one level above ios/.
  final bundled =
      (runner.environmentValue(env, 'BUNDLE_GEMFILE') ?? '').isNotEmpty ||
      exists(p.join(root, 'Gemfile')) ||
      exists(p.join(p.dirname(root), 'Gemfile'));
  final tool = bundled ? 'bundle' : 'pod';
  final executable = await findRubyCommand(runner, tool, environment: env);
  final hint = bundled
      ? 'Install Ruby and Bundler, put bundle on PATH and run bundle install with CocoaPods in the Gemfile.'
      : 'Install Ruby and CocoaPods (gem install cocoapods) and put pod on PATH.';
  if (executable == null) throw CliError('$tool not found. $hint');

  return PodCommand(tool: tool, executable: executable, hint: hint);
}

/// RubyGems writes both an extensionless Ruby script and a batch launcher.
/// Windows cannot execute the script directly, even if it is first on PATH.
@internal
Future<String?> findRubyCommand<T extends PlatformHostInterface>(
  ProcessRunner<T> runner,
  String tool, {
  Map<String, String>? environment,
  bool useConfiguration = true,
}) => runner.which(
  tool,
  environment: environment,
  useConfiguration: useConfiguration,
  accept: (path) => runner.host.paths.executableName(path) == path,
);
