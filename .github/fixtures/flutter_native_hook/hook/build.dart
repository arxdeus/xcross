import 'dart:ffi';

import 'package:hooks/hooks.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

Future<void> main(List<String> args) async {
  await build(args, (input, output) async {
    print('xcross-hook-host=${Abi.current()}');
    final builder = CBuilder.library(
      name: input.packageName,
      assetName: 'xcross_path_probe.dart',
      sources: ['src/windows_native_hook.c'],
    );
    await builder.run(input: input, output: output);
  });
}
