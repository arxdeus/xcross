#!/usr/bin/env bash
# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# SPDX-License-Identifier: AGPL-3.0-only
set -euo pipefail
shopt -s nullglob
case "$APP" in compose|flutter) ;; *) exit 2 ;; esac
test "$(/usr/bin/uname -m)" = arm64

# Keep all toolchain exports in this process, including the Dart installation.
root="$RUNNER_TEMP/scene-$APP"
logs="$root/evidence"
export TMPDIR="$root/tmp" PUB_CACHE="$root/pub" XCROSS_CACHE_DIR="$root/cache"
export XDG_CONFIG_HOME="$root/config" KONAN_DATA_DIR="$root/konan" GRADLE_USER_HOME="$root/gradle"
mkdir -p "$logs" "$TMPDIR"
rsync -a --exclude=.git "$GITHUB_WORKSPACE/" "$root/source/"
cd "$root/source"
export PATH="$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain/usr/bin:$PATH"
if [[ "$APP" == compose ]]; then
  # setup-dart writes the job-wide PATH, which would shadow Flutter's Dart.
  archive=dartsdk-macos-arm64-release.zip
  url=https://storage.googleapis.com/dart-archive/channels/stable/release/latest/sdk
  (
    cd "$root"
    curl -fsSL --retry 3 -O "$url/$archive.sha256sum"
    curl -fsSL --retry 3 -O "$url/$archive"
    shasum -a 256 -c "$archive.sha256sum"
    unzip -q "$archive"
  )
  JAVA_HOME="$(/usr/libexec/java_home -v 21 -a arm64)"
  export JAVA_HOME PATH="$root/dart-sdk/bin:$JAVA_HOME/bin:$PATH"
  "$JAVA_HOME/bin/java" -version
else
  git clone --depth 1 --branch "$FLUTTER_VERSION" \
    https://github.com/flutter/flutter.git "$root/flutter"
  export PATH="$root/flutter/bin:$PATH"
  flutter config --no-analytics
  flutter precache --ios
fi

dart pub get
(cd packages/xcross && dart run tool/build_xcross.dart)
bundles=(packages/xcross/build/cli/*/bundle)
test "${#bundles[@]}" -eq 1
cp -R "${bundles[0]}" "$root/xcross-bundle"
/usr/bin/xcrun lipo "$root/xcross-bundle/bin/xcross" -verify_arch arm64
export PATH="$root/xcross-bundle/bin:$PATH"
swift --version
setup_config="$root/xcross-setup-config.yaml"
printf "setup_managers: '%s'\n" "$PWD/setup/managers.yaml" > "$setup_config"
XCROSS_CONFIG="$setup_config" xcross setup --yes --manager brew
cat "$setup_config"
llvm_dirs="$(python3 .github/scripts/setup_llvm_dirs.py "$setup_config")"
while IFS= read -r dir; do export PATH="$dir:$PATH"; done <<< "$llvm_dirs"
xcross sdk install "$XCODE_APP" 2>&1 | tee "$logs/sdk-install.log"

if [[ "$APP" == compose ]]; then
  python3 .github/scripts/prepare_simulator_fixture.py compose \
    "$root/compose-simulator" --source examples/compose_app
  (
    cd "$root/compose-simulator"
    bash "$GITHUB_WORKSPACE/.github/scripts/prefetch_gradle_wrapper.sh"
    xcross --verbose compose setup 2>&1 | tee "$logs/compose-setup.log"
    xcross --verbose compose build --target-platform simulator 2>&1 | tee "$logs/build.log"
  )
  apps=("$root/compose-simulator/build/xcross-ios-simulator/"*.app)
  static=(--expect-scene-delegate XcrossSceneDelegate --no-main-storyboard --allow-missing-assets-car)
  smoke=(--ready-marker XCROSS_COMPOSE_READY)
else
  (
    cd examples/flutter_example/rust
    channel="$(sed -n 's/^channel = "\(.*\)"$/\1/p' rust-toolchain.toml)"
    test -n "$channel"
    rustup toolchain install "$channel" --profile minimal \
      --target aarch64-apple-ios-sim --target aarch64-apple-ios
    export PATH="$HOME/.cargo/bin:$PATH"
    cd ..
    xcross --verbose flutter build --target-platform simulator --debug 2>&1 | \
      tee "$logs/flutter-example-build.log"
  )
  apps=(examples/flutter_example/build/xcross-ios-simulator/*.app)
  static=(--expect-scene-delegate Runner.SceneDelegate --expect-scene-storyboard Main)
  smoke=(--observe-seconds 30 --grace-seconds 10 --ready-marker XCROSS_FLUTTER_EXAMPLE_READY)
fi
test "${#apps[@]}" -eq 1
python3 .github/scripts/ios_bundle_check.py "${apps[0]}" "${static[@]}"
python3 .github/scripts/simulator_smoke.py "${apps[0]}" \
  --output "$logs/$APP-ios27" "${smoke[@]}" --require-scene-lifecycle \
  --minimum-runtime 27.0 --boot-timeout 600
