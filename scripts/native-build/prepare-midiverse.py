#!/usr/bin/env python3
"""Prepare a device build folder from the user's existing Midiverse checkout.
The compiler repo never downloads or embeds the user's project. Reuse unchanged,
compiled icon assets from an authorized earlier IPA instead of requiring actool.
"""
import argparse
import json
import plistlib
import re
import shutil
import subprocess
import zipfile
from pathlib import Path, PurePosixPath


def copy_dir(src, dest):
    if not src.is_dir():
        raise ValueError(f"Missing required directory: {src}")
    if src.is_symlink() or any(p.is_symlink() for p in src.rglob('*')):
        raise ValueError(f"Refusing symlink in {src}")
    shutil.copytree(src, dest)


def read_compiled_assets(checkout, prior, prior_commit, destination):
    # Never silently reuse an old icon catalog when the current source changed.
    if not re.fullmatch(r"[0-9a-fA-F]{7,40}", prior_commit):
        raise ValueError("Provide the previous IPA source SHA")
    diff = subprocess.run(['git', '-C', str(checkout), 'diff', '--quiet', prior_commit, 'HEAD', '--', 'TAAW/Assets.xcassets'])
    if diff.returncode != 0:
        raise ValueError('Cannot prove previous IPA uses unchanged assets; supply its exact source commit and an updated asset build if needed.')
    if subprocess.check_output(['git', '-C', str(checkout), 'status', '--porcelain', '--untracked-files=all', '--', 'TAAW/Assets.xcassets']).strip():
        raise ValueError('Current asset catalog has local changes; cannot reuse prior compiled assets.')
    with zipfile.ZipFile(prior) as z:
        candidates = [n for n in z.namelist() if n.startswith('Payload/') and n.endswith('.app/Info.plist') and len(PurePosixPath(n).parts) == 3]
        if len(candidates) != 1:
            raise ValueError('Expected one app in previous IPA')
        info = candidates[0]; root = str(PurePosixPath(info).parent) + '/'
        if z.getinfo(info).file_size > 1024 * 1024:
            raise ValueError('Oversized prior Info.plist')
        prior_plist = plistlib.loads(z.read(info))
        if prior_plist.get('CFBundleIdentifier') != 'com.taawdesign.pianostudio':
            raise ValueError('Previous IPA does not match Midiverse bundle identity')
        names = []
        for n in z.namelist():
            if not n.startswith(root): continue
            name = n[len(root):]
            if '/' in name or not (name == 'Assets.car' or (name.startswith('AppIcon') and name.endswith('.png'))): continue
            if name in names or z.getinfo(n).file_size > 512 * 1024 * 1024:
                raise ValueError(f'Invalid compiled asset {name}')
            with z.open(n) as source, (destination / name).open('xb') as target:
                shutil.copyfileobj(source, target, 1024 * 1024)
            names.append(name)
        if 'Assets.car' not in names:
            raise ValueError('Previous IPA has no compiled Assets.car')
        metadata = {k: v for k, v in prior_plist.items() if k.startswith('CFBundleIcon')}
    return sorted(names), metadata


def make(checkout, prior, prior_commit, output):
    src = checkout / 'TAAW'
    if output.exists(): raise ValueError('Output folder already exists (choose another name)')
    if output.is_relative_to(checkout): raise ValueError('Choose an output folder outside the source repository')
    if not (src / 'NativeAssets/precision/piano_note_pedal.onnx').is_file():
        raise ValueError('Required precision model missing. Use the project’s existing fetch-build-assets.sh step first.')
    output.mkdir(parents=True)
    try:
        app_src = output / 'TAAW'; app_src.mkdir()
        swift_sources = sorted(src.glob('*.swift'))
        native_sources = sorted(src.glob('*.m')) + sorted(src.glob('*.mm')) + sorted(src.glob('*.c')) + sorted(src.glob('*.cpp'))
        headers = sorted(src.glob('*.h'))
        if not swift_sources or not native_sources: raise ValueError('Incomplete Midiverse source checkout')
        for p in swift_sources + native_sources + headers:
            if p.is_symlink(): raise ValueError(f'Refusing symlink: {p}')
            shutil.copy2(p, app_src / p.name)
        copy_dir(src / 'NativeAssets', app_src / 'NativeAssets')
        vendor = app_src / 'Vendor'; vendor.mkdir()
        copy_dir(src / 'Vendor/crispembed', vendor / 'crispembed')
        old_xcf = src / 'Vendor/onnxruntime.xcframework'; new_xcf = vendor / 'onnxruntime.xcframework'; new_xcf.mkdir()
        data = plistlib.loads((old_xcf / 'Info.plist').read_bytes())
        slices = [s for s in data['AvailableLibraries'] if s.get('SupportedPlatform') == 'ios' and not s.get('SupportedPlatformVariant') and 'arm64' in s.get('SupportedArchitectures', [])]
        if len(slices) != 1: raise ValueError('Missing unique arm64 iPhone ONNXRuntime slice')
        ident = slices[0]['LibraryIdentifier']
        if PurePosixPath(ident).name != ident or ident in ('.', '..'): raise ValueError('Unsafe slice path')
        copy_dir(old_xcf / ident, new_xcf / ident)
        data['AvailableLibraries'] = slices
        (new_xcf / 'Info.plist').write_bytes(plistlib.dumps(data))
        asset_folder = output / 'CompiledAssets'; asset_folder.mkdir()
        files, icons = read_compiled_assets(checkout, prior, prior_commit, asset_folder)
        info = plistlib.loads((src / 'Info.plist').read_bytes())
        info.update(icons)
        (app_src / 'Info.plist').write_bytes(plistlib.dumps(info))
        rel = lambda p: 'TAAW/' + p.name
        manifest = dict(schemaVersion=1, appName='Midiverse', executableName='TAAW', bundleIdentifier='com.taawdesign.pianostudio',
                        version=info['CFBundleShortVersionString'], buildNumber=info['CFBundleVersion'], sdkVersion='27.3', minimumOS='17.0', swiftLanguageVersion=5,
                        swiftSources=list(map(rel, swift_sources)), nativeSources=list(map(rel, native_sources)), nativeObjects=[],
                        bridgingHeader='TAAW/TAAW-Bridging-Header.h', headerSearchPaths=['TAAW', 'TAAW/Vendor/crispembed'],
                        staticLibraries=['TAAW/Vendor/crispembed/libcrispembed-static.a'], xcframeworks=['TAAW/Vendor/onnxruntime.xcframework'],
                        systemFrameworks=['CoreML','Accelerate','Metal','MetalKit','CoreGraphics','CoreText','ImageIO','PDFKit','Vision'],
                        weakSystemFrameworks=['MusicUnderstanding'], systemLibraries=['c++'],
                        resources=[dict(source='TAAW/NativeAssets',destination='NativeAssets')] + [dict(source='CompiledAssets/'+f,destination=f) for f in files], infoPlist='TAAW/Info.plist')
        (output/'NativeBuild.json').write_text(json.dumps(manifest, indent=2)+'\n')
    except Exception:
        shutil.rmtree(output)
        raise
    print(f'Prepared {output}; use the native-clang compiler build. No simulator files, Git history, or historical IPA retained.')


if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('checkout', type=Path); p.add_argument('prior_ipa', type=Path)
    p.add_argument('prior_source_commit', help='Exact source commit from prior IPA release notes; asset catalog must be unchanged')
    p.add_argument('output', type=Path)
    a = p.parse_args(); make(a.checkout.resolve(), a.prior_ipa.resolve(), a.prior_source_commit, a.output.resolve())
