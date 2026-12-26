import importlib.util
import json
import plistlib
import subprocess
import tempfile
import unittest
import zipfile
from pathlib import Path

spec = importlib.util.spec_from_file_location('prepare', Path(__file__).with_name('prepare-midiverse.py'))
prepare = importlib.util.module_from_spec(spec); spec.loader.exec_module(prepare)

class PackageTests(unittest.TestCase):
    def test_device_resources_and_asset_identity(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp); checkout = root/'source'; checkout.mkdir(); src = checkout/'TAAW'
            def write(path, data=b'fixture'):
                p = src/path; p.parent.mkdir(parents=True, exist_ok=True); p.write_bytes(data)
            write('App.swift'); write('Bridge.m'); write('TAAW-Bridging-Header.h')
            write('NativeAssets/precision/piano_note_pedal.onnx'); write('Vendor/crispembed/libcrispembed-static.a')
            write('Assets.xcassets/AppIcon.appiconset/Contents.json', b'{}')
            write('Info.plist', plistlib.dumps({'CFBundleShortVersionString':'3.0.17','CFBundleVersion':'42'}))
            write('Vendor/onnxruntime.xcframework/ios-arm64/onnxruntime.framework/onnxruntime')
            write('Vendor/onnxruntime.xcframework/ios-arm64-simulator/onnxruntime.framework/onnxruntime')
            write('Vendor/onnxruntime.xcframework/Info.plist', plistlib.dumps({'AvailableLibraries':[
              {'LibraryIdentifier':'ios-arm64','LibraryPath':'onnxruntime.framework','SupportedPlatform':'ios','SupportedArchitectures':['arm64']},
              {'LibraryIdentifier':'ios-arm64-simulator','LibraryPath':'onnxruntime.framework','SupportedPlatform':'ios','SupportedPlatformVariant':'simulator','SupportedArchitectures':['arm64']}]}))
            subprocess.run(['git','init','-q',str(checkout)], check=True)
            subprocess.run(['git','-C',str(checkout),'add','.'], check=True)
            subprocess.run(['git','-C',str(checkout),'-c','user.name=Fixture','-c','user.email=fixture@example.invalid','commit','-qm','fixture'],check=True)
            sha = subprocess.check_output(['git','-C',str(checkout),'rev-parse','HEAD']).decode().strip()
            prior = root/'previous.ipa'
            with zipfile.ZipFile(prior,'w') as z:
                z.writestr('Payload/TAAW.app/Info.plist', plistlib.dumps({'CFBundleIdentifier':'com.taawdesign.pianostudio','CFBundleIcons':{'CFBundlePrimaryIcon':{'CFBundleIconFiles':['AppIcon']}}}))
                z.writestr('Payload/TAAW.app/Assets.car', b'asset catalog')
                z.writestr('Payload/TAAW.app/AppIcon.png', b'icon')
                z.writestr('Payload/TAAW.app/executable', b'not copied')
            output = root/'build'
            prepare.make(checkout, prior, sha, output)
            m = json.loads((output/'NativeBuild.json').read_text())
            self.assertEqual(m['nativeSources'],['TAAW/Bridge.m']); self.assertEqual(m['nativeObjects'],[])
            self.assertEqual(m['sdkVersion'],'27.3'); self.assertEqual(m['buildNumber'],'42')
            self.assertFalse((output/'TAAW/Vendor/onnxruntime.xcframework/ios-arm64-simulator').exists())
            self.assertFalse((output/'CompiledAssets/executable').exists())
            write('Assets.xcassets/AppIcon.appiconset/Contents.json', b'{"changed":true}')
            bad = root/'bad'
            with self.assertRaisesRegex(ValueError, 'local changes'): prepare.make(checkout,prior,sha,bad)
            self.assertFalse(bad.exists())

if __name__ == '__main__': unittest.main()
