# Copyright (c) 2026 Artemis Kushner <hello@arxdeus.dev>
# xcross: https://github.com/arxdeus/xcross
# SPDX-License-Identifier: AGPL-3.0-only

"""Check the installed SDK before publishing it to the fork-readable cache."""

import os
from pathlib import Path
import stat

# Mirror sdk_install_constants.dart and the xcross-generated metadata.
TOOLCHAIN = 'Developer/Toolchains/XcodeDefault.xctoolchain'
PLATFORMS = ('Developer/Platforms/iPhoneOS.platform',
             'Developer/Platforms/iPhoneSimulator.platform')
FILES = {
    'info.json', 'swift-sdk.json', 'toolset.json', 'xcross-host-toolchain.json',
    'version.plist', 'Developer/Runtimes/XcodeDefault.xctoolchain/usr/bin/layouts-arm64.yaml',
    *(f'{base}/Info.plist' for base in (*PLATFORMS, TOOLCHAIN)),
}
TREES = {
    *(f'{platform}/Developer/{tree}' for platform in PLATFORMS
      for tree in ('SDKs', 'Library/Frameworks', 'Library/PrivateFrameworks', 'usr/lib')),
    *(f'{TOOLCHAIN}/usr/{tree}' for tree in ('include', 'lib/swift', 'lib/swift_static',
                                            'lib/clang')),
    *(f'{TOOLCHAIN}/usr/lib/swift-{version}/{platform}' for version in ('5.5', '6.2')
      for platform in ('iphoneos', 'iphonesimulator')),
}
PARENTS = {parent.as_posix() for path in FILES | TREES for parent in Path(path).parents}


def validate(bundle):
    entry = bundle.lstat()
    if (bundle.name != 'xcross-darwin.artifactbundle' or not stat.S_ISDIR(entry.st_mode)
            or getattr(entry, 'st_file_attributes', 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT):
        raise ValueError('Invalid SDK bundle root')
    root = bundle.resolve(strict=True)

    def visit(directory, inside_tree=False):
        for path in directory.iterdir():
            name = path.name.lower()
            if name in {'.ssh', '.git', '.netrc', '_netrc', '.curlrc', '_curlrc', '.env',
                        '.aws', '.npmrc', '.git-credentials', 'token', 'token.txt', 'secrets.json',
                        'credentials', 'credentials.json', 'cookies.txt', 'id_rsa', 'id_ed25519'} or name.endswith(
                    ('.p12', '.p8', '.pfx', '.pem', '.key', '.keychain', '.keychain-db',
                     '.mobileprovision', '.provisionprofile', '.xip')):
                raise ValueError('Unexpected sensitive file in SDK')
            rel = path.relative_to(root).as_posix() if not inside_tree else None
            entry = path.lstat()
            if stat.S_ISLNK(entry.st_mode):
                target = path.readlink()
                if not inside_tree or target.anchor or not path.resolve().is_relative_to(root):
                    raise ValueError('Unsafe SDK link')
            elif getattr(entry, 'st_file_attributes', 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT:
                raise ValueError('Unexpected SDK reparse point')
            elif stat.S_ISDIR(entry.st_mode):
                if not inside_tree and rel not in TREES | PARENTS:
                    raise ValueError('Unexpected SDK directory')
                visit(path, inside_tree or rel in TREES)
            elif not stat.S_ISREG(entry.st_mode) or not (inside_tree or rel in FILES):
                raise ValueError('Unexpected SDK file')

    visit(root)


if __name__ == '__main__':
    validate(Path(os.environ['XCROSS_DARWIN_BUNDLE']))
