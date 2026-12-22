#!/usr/bin/env python3
"""Inspect an existing Notification 27 .deb package."""
from pathlib import Path, PurePosixPath
import argparse, hashlib, io, json, platform, plistlib, struct, subprocess, tarfile, tempfile


def digest(raw):
    return hashlib.sha256(raw).hexdigest()


def require(ok, message):
    if not ok:
        raise ValueError(message)


def macho(raw, arch, expected_filetype=6):
    require(len(raw) >= 32, 'Truncated Mach-O')
    magic, cpu, subtype, filetype, count, size, flags, reserved = struct.unpack_from('<8I', raw)
    require(magic == 0xfeedfacf and cpu == 0x100000c and filetype == expected_filetype,
            f'Unexpected Mach-O header (filetype={filetype}, expected={expected_filetype})')
    require(subtype == {'rootless': 0, 'roothide': 0x80000002}[arch], 'Wrong genuine CPU subtype')
    require(32 + size <= len(raw), 'Load commands exceed file')
    pos = 32
    dependencies = []
    signature = False
    for _ in range(count):
        require(pos + 8 <= 32 + size, 'Truncated load command')
        cmd, cmdsize = struct.unpack_from('<II', raw, pos)
        require(cmdsize >= 8 and pos + cmdsize <= 32 + size, 'Invalid load command size')
        if cmd in (0xc, 0x80000018, 0x8000001f, 0x80000023):
            require(cmdsize >= 24, 'Short dylib command')
            offset = struct.unpack_from('<I', raw, pos + 8)[0]
            require(24 <= offset < cmdsize, 'Invalid dylib name offset')
            dependencies.append(raw[pos + offset:pos + cmdsize].split(b'\0')[0].decode())
        if cmd == 0x1d:
            require(cmdsize >= 16, 'Short signature command')
            off, length = struct.unpack_from('<II', raw, pos + 8)
            require(length > 0 and off + length <= len(raw), 'Invalid signature region')
            require(raw[off:off + 4] == b'\xfa\xde\x0c\xc0', 'Missing embedded signature superblob')
            signature = True
        pos += cmdsize
    require(pos == 32 + size, 'Load command size mismatch')
    require(signature, 'Missing LC_CODE_SIGNATURE')
    root = '@loader_path/.jbroot/usr/lib/libroothide.dylib'
    require((root in dependencies) == (arch == 'roothide'), 'RootHide dependency isolation failed')
    return {
        'cpuType': hex(cpu),
        'cpuSubtype': hex(subtype),
        'fileType': {6: 'MH_DYLIB', 8: 'MH_BUNDLE'}.get(filetype, str(filetype)),
        'embeddedSignature': True,
        'dependencies': dependencies,
    }


def ar_members(raw):
    require(raw.startswith(b'!<arch>\n'), 'Not Debian ar')
    pos = 8
    members = {}
    while pos < len(raw):
        require(pos + 60 <= len(raw), 'Truncated ar')
        header = raw[pos:pos + 60]
        require(header[58:60] == b'`\n', 'Bad ar header')
        name = header[:16].decode().strip().rstrip('/')
        length = int(header[48:58])
        require(name not in members and length >= 0, 'Duplicate or invalid ar member')
        pos += 60
        require(pos + length <= len(raw), 'Truncated ar content')
        members[name] = raw[pos:pos + length]
        pos += length + (length % 2)
    require(pos == len(raw), 'Invalid ar padding')
    return members


def unpack(raw):
    files = {}
    modes = {}
    with tarfile.open(fileobj=io.BytesIO(raw), mode='r:gz') as archive:
        for member in archive.getmembers():
            path = PurePosixPath(member.name)
            require(not path.is_absolute() and '..' not in path.parts, 'Unsafe archive path')
            require(member.uid == 0 and member.gid == 0, 'Non-root package ownership')
            require(member.isfile() or member.isdir(), 'Unexpected link/special member')
            if not member.isfile():
                continue
            key = str(path)
            require(key not in files, 'Duplicate archive path')
            files[key] = archive.extractfile(member).read()
            modes[key] = member.mode
    return files, modes


def verify(deb, scheme):
    raw = deb.read_bytes()
    members = ar_members(raw)
    require(set(members) == {'debian-binary', 'control.tar.gz', 'data.tar.gz'}, 'Unexpected deb members')
    require(members['debian-binary'] == b'2.0\n', 'Not Debian 2.0')
    controls, _ = unpack(members['control.tar.gz'])
    files, modes = unpack(members['data.tar.gz'])
    require(set(controls) == {'control', 'md5sums'}, 'Unexpected maintainer scripts or metadata')
    control = dict(line.split(': ', 1) for line in controls['control'].decode().splitlines() if line)
    require(control.get('Architecture') == ('iphoneos-arm64' if scheme == 'rootless' else 'iphoneos-arm64e'), 'Wrong architecture')
    require(control.get('Name') == 'Notification 27' and control.get('Package') == 'com.ning.liquidnotification', 'Wrong package identity')
    require(control.get('Author') == 'Ning' and control.get('Maintainer') == 'Ning', 'Wrong authorship')
    require(control.get('Version') == '0.1.28', 'Wrong version')
    require(control.get('Conflicts') == 'com.ning.notificationplatterglass', 'Missing conflict guard')
    depends = 'mobilesubstrate, firmware (>= 17.0), preferenceloader' + (', roothide (>= 0.0.1)' if scheme == 'roothide' else '')
    require(control.get('Depends') == depends and int(control.get('Installed-Size', '0')) > 0, 'Wrong dependencies or size')
    prefix = 'var/jb/' if scheme == 'rootless' else ''
    sb_base = prefix + 'Library/MobileSubstrate/DynamicLibraries/LiquidNotification'
    bb_base = prefix + 'Library/MobileSubstrate/DynamicLibraries/LiquidNotificationBackboard'
    prefs_dir = prefix + 'Library/PreferenceBundles/LiquidNotificationPrefs.bundle/'
    prefs_exec = prefs_dir + 'LiquidNotificationPrefs'
    prefs_entry = prefix + 'Library/PreferenceLoader/Preferences/LiquidNotification.plist'
    docs = prefix + 'usr/share/doc/com.ning.liquidnotification/'
    sb_path = sb_base + '.dylib'
    bb_path = bb_base + '.dylib'
    expected = {
        sb_path, sb_base + '.plist', bb_path, bb_base + '.plist',
        prefs_exec, prefs_dir + 'Info.plist', prefs_dir + 'Root.plist', prefs_entry,
    }
    if scheme == 'roothide':
        expected.add(docs + 'RootHide-LICENSE')
    require(set(files) == expected, 'Unexpected package payload')
    md5 = dict((k, v) for v, k in (line.split('  ', 1) for line in controls['md5sums'].decode().splitlines()))
    require(md5 == {k: hashlib.md5(v).hexdigest() for k, v in files.items()}, 'Payload hash mismatch')
    require(plistlib.loads(files[sb_base + '.plist']) == {'Filter': {'Bundles': ['com.apple.springboard']}}, 'Wrong SpringBoard process filter')
    require(plistlib.loads(files[bb_base + '.plist']) == {'Filter': {'Bundles': ['com.apple.backboardd']}}, 'Wrong backboardd process filter')

    sb_bin = files[sb_path]
    bb_bin = files[bb_path]
    for path, binary, markers in (
        (sb_path, sb_bin, (
            b'configureStackDimmingForTransform:',
            b'NCNotificationListStackBackgroundDimmingView',
            b'NCNotificationListStackDimmingOverlayView',
            b'disablesOccludedBackdropBlurs',
            b'CSQuickActionsButton',
            b'com.ning.liquidnotification.geometry.v1.',
        )),
        (bb_path, bb_bin, (
            b'glassQuarterDown4x4',
            b'glassQuarterBlurH',
            b'glassQuarterBlurV',
            b'glassRenderFragment',
            b'com.ning.liquidnotification.theseus.',
        )),
    ):
        require(modes[path] & 0o111, f'{path} not executable')
        for marker in markers:
            require(marker in binary, f'Missing marker {marker!r} in {path}')
        require(b'com.ning.glassfolder' not in binary, f'Namespace collision in {path}')

    require(platform.system() == 'Darwin', 'Strict codesign verification requires macOS')
    bins = []
    for path, binary, ftype in ((sb_path, sb_bin, 6), (bb_path, bb_bin, 6), (prefs_exec, files[prefs_exec], 8)):
        info = macho(binary, scheme, expected_filetype=ftype)
        with tempfile.TemporaryDirectory(prefix='ln-verify-') as temp:
            target = Path(temp) / Path(path).name
            target.write_bytes(binary)
            result = subprocess.run(['codesign', '--verify', '--strict', '--verbose=4', str(target)], capture_output=True, text=True)
            require(result.returncode == 0, 'codesign strict verification failed: ' + result.stderr)
        info.update({'path': path, 'sha256': digest(binary), 'codesignStrictPassed': True})
        bins.append(info)

    report = {
        'scheme': scheme,
        'deb': deb.name,
        'debSHA256': digest(raw),
        'package': control['Package'],
        'version': control['Version'],
        'binaries': bins,
    }
    deb.with_name(deb.stem + '-verification.json').write_text(json.dumps(report, indent=2) + '\n')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--scheme', required=True, choices=['rootless', 'roothide'])
    parser.add_argument('--deb', required=True, type=Path)
    args = parser.parse_args()
    verify(args.deb, args.scheme)
