import Foundation

/// Produce only a bounded cc1 object-emission invocation. No arbitrary Xcode script or flags are accepted.
public enum NativeClangArguments {
    public static func make(source: URL, output: URL, triple: String, sdk: String,
                            resourceDir: String, minOS: String, sdkVersion: String,
                            moduleCache: String, includes: [String], frameworkParents: [String]) throws -> [String] {
        let language: String
        switch source.pathExtension.lowercased() {
        case "c": language = "c"
        case "m": language = "objective-c"
        case "cc", "cpp", "cxx": language = "c++"
        case "mm": language = "objective-c++"
        default: throw NativeBuildError.unsupported(source.lastPathComponent)
        }
        guard triple.hasPrefix("arm64-apple-ios"), !triple.contains("simulator"), sdkVersion == "27.3" else {
            throw NativeBuildError.invalid("Clang device target")
        }
        let clangResource = resourceDir + "/clang"
        var result = ["-triple", triple, "-emit-obj", "-x", language,
                      "-target-sdk-version=\(sdkVersion)", "-isysroot", sdk, "-resource-dir", clangResource,
                      "-internal-isystem", clangResource + "/include", "-internal-externc-isystem", sdk + "/usr/include",
                      "-internal-iframework", sdk + "/System/Library/Frameworks", "-O2", "-fblocks", "-fmodules",
                      "-fimplicit-module-maps", "-fmodules-cache-path=\(moduleCache)"]
        if language == "objective-c" || language == "objective-c++" {
            result += ["-fobjc-runtime=ios-\(minOS)", "-fobjc-arc"]
        }
        if language == "c++" || language == "objective-c++" {
            result += ["-std=c++17", "-fcxx-exceptions", "-fexceptions", "-internal-isystem", sdk + "/usr/include/c++/v1"]
        }
        for include in includes { result += ["-I", include] }
        for folder in frameworkParents { result += ["-F", folder] }
        return result + ["-o", output.path, source.path]
    }
}
