import Foundation

@main struct ManifestTests {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        func file(_ path: String, _ bytes: Data = Data("x".utf8)) throws {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: url)
        }
        try file("Sources/App.swift")
        try file("Sources/Bridge.m")
        try file("Sources/Bridge.h")
        try file("Build/Bridge.o")
        try file("Vendor/libStatic.a")
        try file("Resources/NativeAssets/model.onnx")
        let model = root.appendingPathComponent("Resources/NativeAssets/model.onnx")
        let handle = try FileHandle(forWritingTo: model); try handle.truncate(atOffset: 160 * 1024 * 1024); try handle.close()
        try file("Info.plist", PropertyListSerialization.data(fromPropertyList: ["CFBundleName": "Example"], format: .xml, options: 0))
        try file("Vendor/Tiny.xcframework/ios-arm64/Tiny.framework/Tiny")
        try file("Vendor/Tiny.xcframework/ios-arm64-simulator/Tiny.framework/Tiny")
        let slice: [[String: Any]] = [
            ["LibraryIdentifier": "ios-arm64-simulator", "LibraryPath": "Tiny.framework", "SupportedPlatform": "ios", "SupportedPlatformVariant": "simulator", "SupportedArchitectures": ["arm64"]],
            ["LibraryIdentifier": "ios-arm64", "LibraryPath": "Tiny.framework", "SupportedPlatform": "ios", "SupportedArchitectures": ["arm64"]]
        ]
        try file("Vendor/Tiny.xcframework/Info.plist", PropertyListSerialization.data(fromPropertyList: ["AvailableLibraries": slice], format: .xml, options: 0))
        var json: [String: Any] = [
            "schemaVersion": 1, "appName": "Example", "executableName": "Example", "bundleIdentifier": "com.example.native",
            "version": "1.0", "buildNumber": "1", "sdkVersion": "27.3", "minimumOS": "17.0", "swiftLanguageVersion": 5,
            "swiftSources": ["Sources/App.swift"], "nativeSources": ["Sources/Bridge.m"], "nativeObjects": ["Build/Bridge.o"],
            "bridgingHeader": "Sources/Bridge.h", "headerSearchPaths": ["Sources"], "staticLibraries": ["Vendor/libStatic.a"],
            "xcframeworks": ["Vendor/Tiny.xcframework"], "systemFrameworks": ["CoreML"], "weakSystemFrameworks": [],
            "systemLibraries": ["c++"], "resources": [["source": "Resources/NativeAssets", "destination": "NativeAssets"]], "infoPlist": "Info.plist"
        ]
        func plan(_ values: [String: Any]) throws -> NativeBuildPlan {
            try file("NativeBuild.json", JSONSerialization.data(withJSONObject: values))
            return try NativeBuildPlan.read(root: root)
        }
        func fails(_ values: [String: Any]) throws {
            do { _ = try plan(values); fatalError("unexpectedly accepted unsafe manifest") }
            catch { print("rejected: \(error.localizedDescription)") }
        }
        let good = try plan(json)
        precondition(good.frameworks.count == 1 && good.frameworks[0].binary.path.contains("/ios-arm64/"))
        precondition(good.swiftSources.count == 1 && good.objects.count == 1 && good.resources[0].destination == "NativeAssets")
        let clang = try NativeClangArguments.make(source: good.nativeSources[0], output: root.appendingPathComponent("Bridge.o"), triple: "arm64-apple-ios17.0", sdk: "/sdk", resourceDir: "/resources", minOS: "17.0", sdkVersion: "27.3", moduleCache: "/cache", includes: ["/include"], frameworkParents: ["/frameworks"])
        precondition(clang.contains("-emit-obj") && clang.contains("objective-c") && clang.contains("-fobjc-arc") && clang.contains("arm64-apple-ios17.0"))
        precondition(!clang.contains("-load") && !clang.contains("-fplugin"))
        let original = json
        json["sdkVersion"] = "26.5"; try fails(json); json = original
        json["minimumOS"] = "28.0"; try fails(json); json = original
        json["swiftSources"] = ["../outside.swift"]; try fails(json); json = original
        json["resources"] = [["source": "Resources/NativeAssets", "destination": "Info.plist"]]; try fails(json); json = original
        json["resources"] = [["source": "Resources/NativeAssets", "destination": "NativeAssets"], ["source": "Resources/NativeAssets/model.onnx", "destination": "NativeAssets/model.onnx"]]; try fails(json); json = original
        json["systemFrameworks"] = ["../../evil"]; try fails(json); json = original
        try fm.createSymbolicLink(at: root.appendingPathComponent("Sources/Link.swift"), withDestinationURL: root.appendingPathComponent("Sources/App.swift"))
        json["swiftSources"] = ["Sources/Link.swift"]; try fails(json); json = original
        try fm.removeItem(at: root.appendingPathComponent("Sources/Link.swift"))
        json["nativeObjects"] = ["Build/Missing.o"]; try fails(json); json = original
        print("Native build manifest tests passed (including 160 MiB asset and device-only XCFramework selection).")
    }
}
