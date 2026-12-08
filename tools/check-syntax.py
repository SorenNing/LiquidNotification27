#!/usr/bin/env python3
"""Strict arm64/arm64e Objective-C++ syntax validation against iPhoneOS16.5 SDK."""
from pathlib import Path
import subprocess, tempfile

P = Path(__file__).resolve().parents[1]
CC = '/opt/theos/toolchain/linux/iphone/bin/clang++'
SDK = '/opt/theos/sdks/iPhoneOS16.5.sdk'


def main():
    files = (sorted((P / 'src').glob('*.mm')) +
             sorted((P / 'backboard').glob('*.mm')) +
             sorted((P / 'prefs').glob('*.mm')))
    with tempfile.TemporaryDirectory(prefix='ln-syntax-') as tmp:
        inc = Path(tmp) / 'LNTheseusMetallib.inc'
        inc.write_text('#include <stddef.h>\nstatic const size_t kLNTheseusMetallibSize=4;\nstatic const unsigned char kLNTheseusMetallibBytes[]={77,84,76,66};\n')
        for arch in ('arm64', 'arm64e'):
            for f in files:
                cmd = [
                    CC, '-target', f'{arch}-apple-ios16.5', '-isysroot', SDK,
                    '-fobjc-arc', '-fblocks', '-std=c++17', '-stdlib=libc++',
                    '-Wall', '-Wextra', '-Werror',
                    '-I', str(P / 'src'), '-I', str(P / 'backboard'), '-I', str(P / 'prefs'), '-I', tmp,
                    '-fsyntax-only', str(f),
                ]
                subprocess.run(cmd, check=True)
                print(f'SYNTAX OK: {arch} {f.relative_to(P)}')


if __name__ == '__main__':
    main()
