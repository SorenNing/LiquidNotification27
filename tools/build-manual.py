#!/usr/bin/env python3
"""MANUAL ONLY. Requires explicit authorization.
Builds native rootless arm64 or RootHide arm64e dylibs (SpringBoard + backboardd) and .deb on macOS/Xcode.
"""
from pathlib import Path
import argparse, os, platform, shutil, subprocess

P = Path(__file__).resolve().parents[1]


def write_metallib_inc(metallib_path: Path, inc_path: Path):
    data = metallib_path.read_bytes()
    hex_bytes = ', '.join(f'0x{b:02x}' for b in data)
    content = (
        '#pragma once\n'
        '#include <stddef.h>\n'
        '#include <stdint.h>\n'
        f'static const uint8_t kGFTheseusMetallibBytes[] = {{ {hex_bytes} }};\n'
        f'static const size_t kGFTheseusMetallibSize = {len(data)}U;\n'
    )
    inc_path.write_text(content)


def main():
    a = argparse.ArgumentParser()
    a.add_argument('--authorization', required=True, choices=['I_HAVE_NEW_EXPLICIT_BUILD_PERMISSION'])
    a.add_argument('--scheme', required=True, choices=['rootless', 'roothide'])
    args = a.parse_args()
    if (os.environ.get('CI') or os.environ.get('GITHUB_ACTIONS')) and os.environ.get('GITHUB_EVENT_NAME') != 'workflow_dispatch':
        raise SystemExit('CI builds are manual workflow_dispatch only; push and PR refused')
    arch = 'arm64' if args.scheme == 'rootless' else 'arm64e'
    architecture = 'iphoneos-' + arch
    prefix = 'var/jb' if args.scheme == 'rootless' else ''
    if platform.system() != 'Darwin':
        raise SystemExit('macOS + full Xcode required; no Linux substitutes')
    out = P / ('build/manual-' + args.scheme)
    if out.exists():
        raise SystemExit('Refuse overwriting existing output; archive it manually first')
    out.mkdir(parents=True)

    def run(cmd):
        subprocess.run([str(x) for x in cmd], cwd=P, check=True)

    sdk = subprocess.check_output(['xcrun', '--sdk', 'iphoneos', '--show-sdk-path'], text=True).strip()
    tool = lambda n: ['xcrun', '--sdk', 'iphoneos', n]
    target = ['-target', arch + '-apple-ios17.0', '-isysroot', sdk]

    stage = out / 'stage'
    dylibs = stage / prefix / 'Library/MobileSubstrate/DynamicLibraries'
    dylibs.mkdir(parents=True)

    # 1. Compile Metal shader and embed as C byte array
    air = out / 'LN.air'
    metallib = out / 'LN.metallib'
    inc = out / 'LNTheseusMetallib.inc'
    run(tool('metal') + ['-target', 'air64-apple-ios15.0', '-isysroot', sdk, '-std=ios-metal2.4',
                         '-c', P / 'backboard/LN.metal', '-o', air])
    run(tool('metallib') + [air, '-o', metallib])
    write_metallib_inc(metallib, inc)

    cxx_flags = ['-O2', '-fPIC', '-fblocks', '-fobjc-arc', '-std=c++17', '-Wall', '-Wextra', '-Werror']
    link_flags = ['-dynamiclib', '-lc++', '-Wl,-undefined,error', '-Wl,-twolevel_namespace']
    if args.scheme == 'roothide':
        link_flags += ['-L' + str(P / 'packaging/stubs'), '-Wl,-needed-lroothide']

    # 2. Build SpringBoard frontend (LiquidNotification.dylib)
    sb_obj = out / 'LNNotification.o'
    run(tool('clang++') + target + cxx_flags + ['-c', P / 'src/LNNotification.mm', '-o', sb_obj])
    sb_dest = dylibs / 'LiquidNotification.dylib'
    run(tool('clang++') + target + link_flags + [
        '-Wl,-install_name,@rpath/LiquidNotification.dylib',
        '-framework', 'Foundation', '-framework', 'UIKit', '-framework', 'QuartzCore', '-framework', 'CoreGraphics',
        sb_obj, '-o', sb_dest,
    ])
    run(['codesign', '--force', '--sign', '-', '--timestamp=none', sb_dest])
    run(['codesign', '--verify', '--strict', sb_dest])
    shutil.copyfile(P / 'src/Filter.plist', dylibs / 'LiquidNotification.plist')

    # 3. Build backboardd Metal backend (LiquidNotificationBackboard.dylib)
    bb_srcs = [
        P / 'backboard/LNBackboardRegister.mm',
        P / 'backboard/GFBackboardResolver.mm',
        P / 'backboard/GFBackboardRender.mm',
        P / 'backboard/GFTheseusClearRenderer.mm',
    ]
    bb_objs = []
    for src in bb_srcs:
        obj = out / (src.stem + '.o')
        run(tool('clang++') + target + cxx_flags + ['-I' + str(out), '-c', src, '-o', obj])
        bb_objs.append(obj)
    bb_dest = dylibs / 'LiquidNotificationBackboard.dylib'
    run(tool('clang++') + target + link_flags + [
        '-Wl,-install_name,@rpath/LiquidNotificationBackboard.dylib',
        '-framework', 'Foundation', '-framework', 'CoreFoundation',
        '-framework', 'Metal', '-framework', 'QuartzCore', '-framework', 'CoreGraphics',
        *bb_objs, '-o', bb_dest,
    ])
    run(['codesign', '--force', '--sign', '-', '--timestamp=none', bb_dest])
    run(['codesign', '--verify', '--strict', bb_dest])
    shutil.copyfile(P / 'backboard/Filter.plist', dylibs / 'LiquidNotificationBackboard.plist')

    # 3.5. Build PreferenceBundle (LiquidNotificationPrefs.bundle)
    prefs = P / 'Prefs'
    bundle = stage / prefix / 'Library/PreferenceBundles/LiquidNotificationPrefs.bundle'
    loader = stage / prefix / 'Library/PreferenceLoader/Preferences'
    bundle.mkdir(parents=True)
    loader.mkdir(parents=True)
    prefs_exec = bundle / 'LiquidNotificationPrefs'
    prefs_link = ['-L' + str(P / 'packaging/stubs'), '-Wl,-needed-lroothide'] if args.scheme == 'roothide' else []
    run(tool('clang') + target + [
        '-O2', '-fblocks', '-fobjc-arc', '-std=c99', '-Wall', '-Wextra', '-Werror', '-bundle',
        '-F' + str(prefs / 'Stubs'), '-framework', 'Preferences', '-framework', 'UIKit',
        '-framework', 'Foundation', '-framework', 'CoreFoundation', '-framework', 'CoreGraphics',
        prefs / 'LNPrefsController.m', '-o', prefs_exec,
    ] + prefs_link)
    run(['codesign', '--force', '--sign', '-', '--timestamp=none', prefs_exec])
    run(['codesign', '--verify', '--strict', prefs_exec])
    for resource in ('Info.plist', 'Root.plist'):
        shutil.copyfile(prefs / 'Resources' / resource, bundle / resource)
    shutil.copyfile(prefs / 'entry.plist', loader / 'LiquidNotification.plist')

    # 4. Package .deb
    metadata = stage / 'DEBIAN'
    metadata.mkdir()
    control = (P / 'control').read_text().replace('Architecture: iphoneos-arm64\n', 'Architecture: ' + architecture + '\n')
    if args.scheme == 'roothide':
        control = control.replace(', preferenceloader\n', ', preferenceloader, roothide (>= 0.0.1)\n')
        docs = stage / prefix / 'usr/share/doc/com.ning.liquidnotification'
        docs.mkdir(parents=True)
        shutil.copyfile(P / 'packaging/include/roothide/LICENSE', docs / 'RootHide-LICENSE')

    total = sum(f.stat().st_size for f in stage.rglob('*') if f.is_file() and metadata not in f.parents)
    (metadata / 'control').write_text(control + 'Installed-Size: ' + str(max(1, (total + 1023) // 1024)) + '\n')
    version = dict(line.split(': ', 1) for line in control.splitlines() if ': ' in line)['Version']
    deb = out / ('com.ning.liquidnotification_' + version + '_' + architecture + '.deb')
    import mkdeb
    mkdeb.build(stage, deb, int(os.environ.get('SOURCE_DATE_EPOCH', '0')))
    run(['python3', P / 'tools/verify-package.py', '--scheme', args.scheme, '--deb', deb])
    print('Native local package built and verified.')


if __name__ == '__main__':
    main()
