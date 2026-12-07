#!/bin/sh
# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

# End-to-end Home Screen icon check on the iOS Simulator.
#
# Builds a tiny UIKit app three ways with the same per-slot color-keyed
# legacy AppIcon (see xcross_bundle.dart):
#   A  actool Assets.car + actool loose icons + actool plist   (control)
#   B  xcross Assets.car + AppIconStager loose icons + plist   (xcross)
#   C  B without loose PNGs or CFBundleIconFiles (icon only from Assets.car)
# installs each on the given simulators, screenshots the Home Screen and
# reports which icon slot (by key color) is visible for each variant.
#
# usage: tool/coreui_verify/simulator_icon_check.sh <workdir> <sim-udid>...
# Run from packages/xcross. Shut-down simulators are booted and shut down
# again; prefer ones that are not in use (the app goes on the Home Screen).
set -eu
work=$1; shift
here=$(cd "$(dirname "$0")" && pwd)
tag=$(date +%H%M%S)
mkdir -p "$work"
rm -rf "$work/Fixture.xcassets"
dart run "$here/xcross_bundle.dart" fixture "$work/Fixture.xcassets"

sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
cat > "$work/main.m" <<'EOF'
#import <UIKit/UIKit.h>
// Scene lifecycle: iOS 27 traps apps that don't adopt it (TN3187). The
// app delegate also vends the configuration, mirroring the plist manifest.
// UIScene is iOS 13+, matching the build's deployment target.
@interface S : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@end
@implementation S
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)s options:(UISceneConnectionOptions *)o {
  if (![scene isKindOfClass:UIWindowScene.class]) return;
  self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
  self.window.rootViewController = [UIViewController new];
  [self.window makeKeyAndVisible];
}
@end
@interface D : UIResponder <UIApplicationDelegate>
@end
@implementation D
- (BOOL)application:(UIApplication *)a didFinishLaunchingWithOptions:(NSDictionary *)o {
  return YES;
}
- (UISceneConfiguration *)application:(UIApplication *)a configurationForConnectingSceneSession:(UISceneSession *)s options:(UISceneConnectionOptions *)o {
  if (![s.role isEqualToString:UIWindowSceneSessionRoleApplication]) return s.configuration;
  UISceneConfiguration *c = [[UISceneConfiguration alloc] initWithName:@"Default" sessionRole:s.role];
  c.sceneClass = UIWindowScene.class;
  c.delegateClass = S.class;
  return c;
}
@end
int main(int c, char **v) {
  @autoreleasepool { return UIApplicationMain(c, v, nil, NSStringFromClass(D.class)); }
}
EOF
xcrun clang -fobjc-arc -target arm64-apple-ios13.0-simulator -isysroot "$sdk" \
  -framework UIKit "$work/main.m" -o "$work/IconProbe"

# make_app <variant> <bundle id> ; fills $work/<variant>/IconProbe.app
make_app() {
  app="$work/$1/IconProbe.app"
  rm -rf "$work/$1"; mkdir -p "$app"
  cp "$work/IconProbe" "$app/"
  python3 - "$app/Info.plist" "$2" "$1" <<'EOF'
import plistlib, sys
path, bid, name = sys.argv[1:]
plistlib.dump({
  'CFBundleIdentifier': bid, 'CFBundleExecutable': 'IconProbe',
  'CFBundleName': name, 'CFBundleDisplayName': name,
  'CFBundlePackageType': 'APPL', 'CFBundleShortVersionString': '1.0',
  'CFBundleVersion': '1', 'MinimumOSVersion': '13.0',
  'UIDeviceFamily': [1, 2], 'CFBundleSupportedPlatforms': ['iPhoneSimulator'],
  'UILaunchScreen': {}, 'LSRequiresIPhoneOS': True,
  'UIApplicationSceneManifest': {
    'UIApplicationSupportsMultipleScenes': False,
    'UISceneConfigurations': {'UIWindowSceneSessionRoleApplication': [{
      'UISceneConfigurationName': 'Default',
      'UISceneClassName': 'UIWindowScene',
      'UISceneDelegateClassName': 'S',
    }]},
  },
}, open(path, 'wb'))
EOF
}

# merge_plist <Info.plist> <plist file with extra top-level keys>
merge_plist() {
  python3 - "$1" "$2" <<'EOF'
import plistlib, sys
info = plistlib.load(open(sys.argv[1], 'rb'))
src = open(sys.argv[2], 'rb').read()
if not src.lstrip().startswith(b'<?xml'):
  src = (b'<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>'
         + src + b'</dict></plist>')
info.update(plistlib.loads(src))
plistlib.dump(info, open(sys.argv[1], 'wb'))
EOF
}

# A: actool control
make_app A "dev.xcross.iconprobe.a$tag"
xcrun actool "$work/Fixture.xcassets" --compile "$work/A/IconProbe.app" \
  --platform iphonesimulator --minimum-deployment-target 13.0 \
  --app-icon AppIcon --target-device iphone --target-device ipad \
  --output-partial-info-plist "$work/A/partial.plist" >/dev/null
merge_plist "$work/A/IconProbe.app/Info.plist" "$work/A/partial.plist"

# B: xcross native pipeline
make_app B "dev.xcross.iconprobe.b$tag"
dart run "$here/xcross_bundle.dart" stage "$work/Fixture.xcassets" \
  "$work/B/IconProbe.app"
merge_plist "$work/B/IconProbe.app/Info.plist" "$work/B/icons.plist-fragment"

# C: xcross Assets.car only
make_app C "dev.xcross.iconprobe.c$tag"
cp "$work/B/IconProbe.app/Assets.car" "$work/C/IconProbe.app/"
printf '<key>CFBundleIcons</key><dict><key>CFBundlePrimaryIcon</key><dict><key>CFBundleIconName</key><string>AppIcon</string></dict></dict><key>CFBundleIcons~ipad</key><dict><key>CFBundlePrimaryIcon</key><dict><key>CFBundleIconName</key><string>AppIcon</string></dict></dict>' \
  > "$work/C/icons.plist-fragment"
merge_plist "$work/C/IconProbe.app/Info.plist" "$work/C/icons.plist-fragment"

for v in A B C; do codesign -f -s - "$work/$v/IconProbe.app" 2>/dev/null; done

status=0
for sim in "$@"; do
  booted_here=0
  if ! xcrun simctl list devices | grep "$sim" | grep -q Booted; then
    xcrun simctl boot "$sim"; booted_here=1
  fi
  xcrun simctl bootstatus "$sim" -b >/dev/null
  sleep 10
  for v in A B C; do
    base="$work/home-$sim-$v-before.png"
    xcrun simctl io "$sim" screenshot "$base" >/dev/null 2>&1
    xcrun simctl install "$sim" "$work/$v/IconProbe.app"
    sleep 5
    shot="$work/home-$sim-$v.png"
    xcrun simctl io "$sim" screenshot "$shot" >/dev/null 2>&1
    printf '%s %s: ' "$sim" "$v"
    # Drop build hook logs ("Running `clang ...`") printed by dart run.
    out=$(dart run "$here/xcross_bundle.dart" slots "$shot" "$work/slots.json" \
      "$base") || status=1
    echo "$out" | grep -v "^Running" | tail -1
    xcrun simctl uninstall "$sim" \
      "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' \
        "$work/$v/IconProbe.app/Info.plist")"
  done
  [ $booted_here = 1 ] && xcrun simctl shutdown "$sim"
done
exit $status
