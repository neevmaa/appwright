import Foundation

/// Explicit, versioned input for device-only AOT compilation. Unlike the editor importer, it does not
/// flatten sources, discard native dependencies, or hold a project archive in memory.
public struct NativeBuildManifest: Codable, Sendable {
    public struct Resource: Codable, Sendable {
        public let source: String
        public let destination: String
        public init(source: String, destination: String) { self.source = source; self.destination = destination }
    }
    public let schemaVersion: Int
    public let appName: String
    public let executableName: String
    public let bundleIdentifier: String
    public let version: String
    public let buildNumber: String
    public let sdkVersion: String
    public let minimumOS: String
    public let swiftLanguageVersion: Int
    public let swiftSources: [String]
    public let nativeSources: [String]
    public let nativeObjects: [String]
    public let bridgingHeader: String?
    public let headerSearchPaths: [String]
    public let staticLibraries: [String]
    public let xcframeworks: [String]
    public let systemFrameworks: [String]
    public let weakSystemFrameworks: [String]
    public let systemLibraries: [String]
    public let resources: [Resource]
    public let infoPlist: String
}

public enum NativeBuildError: Error, LocalizedError, Equatable {
    case invalid(String), missing(String), unsupported(String), sizeLimit(String), failed(String)
    public var errorDescription: String? {
        switch self {
        case .invalid(let s): return "Invalid native build project: \(s)"
        case .missing(let s): return "Missing required build input: \(s)"
        case .unsupported(let s): return "Unsupported native build input: \(s)"
        case .sizeLimit(let s): return "Native build size limit exceeded: \(s)"
        case .failed(let s): return s
        }
    }
}

public struct NativeBuildPlan: Sendable {
    public struct Framework: Sendable {
        public let directory: URL
        public let name: String
        public let binary: URL
    }
    public let manifest: NativeBuildManifest
    public let root: URL
    public let swiftSources: [URL]
    public let nativeSources: [URL]
    public let objects: [URL]
    public let bridgingHeader: URL?
    public let headerDirectories: [URL]
    public let libraries: [URL]
    public let frameworks: [Framework]
    public let resources: [(source: URL, destination: String)]
    public let infoPlist: URL

    public static let maxInputFileBytes = 512 * 1024 * 1024
    public static let maxInputBytes = 2 * 1024 * 1024 * 1024
    public static let maxEntries = 20_000
    public static let manifestName = "NativeBuild.json"

    public static func read(root: URL) throws -> NativeBuildPlan {
        let manifestURL = try confined(manifestName, under: root, directory: false)
        let size = try manifestURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 1_048_576 else { throw NativeBuildError.sizeLimit(manifestName) }
        let m = try JSONDecoder().decode(NativeBuildManifest.self, from: Data(contentsOf: manifestURL))
        return try validate(m, root: root)
    }

    public static func validate(_ m: NativeBuildManifest, root: URL) throws -> NativeBuildPlan {
        guard m.schemaVersion == 1, safeComponent(m.appName), identifier(m.executableName),
              m.bundleIdentifier.split(separator: ".").count >= 2,
              m.bundleIdentifier.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }),
              versionParts(m.version) != nil, versionParts(m.buildNumber) != nil,
              [5, 6].contains(m.swiftLanguageVersion), !m.swiftSources.isEmpty,
              let sdk = versionParts(m.sdkVersion), let minimum = versionParts(m.minimumOS),
              m.sdkVersion == "27.3", minimum[0] >= 17, !sdk.lexicographicallyPrecedes(minimum) else {
            throw NativeBuildError.invalid("identity, SDK, deployment target or Swift version")
        }
        for name in m.systemFrameworks + m.weakSystemFrameworks + m.systemLibraries where !identifier(name) && name != "c++" {
            throw NativeBuildError.invalid("library/framework name: \(name)")
        }
        func inputs(_ paths: [String], suffixes: Set<String>, directory: Bool = false) throws -> [URL] {
            guard paths.count == Set(paths.map { $0.lowercased() }).count else { throw NativeBuildError.invalid("duplicate input") }
            return try paths.map { path in
                let url = try confined(path, under: root, directory: directory)
                guard suffixes.isEmpty || suffixes.contains(url.pathExtension.lowercased()) else { throw NativeBuildError.invalid(path) }
                return url
            }
        }
        let swift = try inputs(m.swiftSources, suffixes: ["swift"])
        let native = try inputs(m.nativeSources, suffixes: ["m", "mm", "c", "cc", "cpp", "cxx"])
        let objects = try inputs(m.nativeObjects, suffixes: ["o"])
        let libraries = try inputs(m.staticLibraries, suffixes: ["a"])
        let header = try m.bridgingHeader.map { try confined($0, under: root, directory: false) }
        let headers = try inputs(m.headerSearchPaths, suffixes: [], directory: true)
        let frameworks = try inputs(m.xcframeworks, suffixes: ["xcframework"], directory: true).map(selectDeviceFramework)
        guard frameworks.count == Set(frameworks.map { $0.name.lowercased() }).count else { throw NativeBuildError.invalid("duplicate framework") }
        let plist = try confined(m.infoPlist, under: root, directory: false)
        var destinations = Set<String>()
        let forbidden = Set(["info.plist", "frameworks", "_codesignature", "embedded.mobileprovision", m.executableName.lowercased()])
        let resources = try m.resources.map { item -> (URL, String) in
            let parts = try components(item.destination)
            let dest = parts.joined(separator: "/").lowercased()
            guard !forbidden.contains(parts[0].lowercased()), !destinations.contains(where: { dest == $0 || dest.hasPrefix($0 + "/") || $0.hasPrefix(dest + "/") }) else {
                throw NativeBuildError.invalid("overlapping or reserved resource destination \(item.destination)")
            }
            destinations.insert(dest)
            let source = try confined(item.source, under: root, directory: nil)
            if source.pathExtension == "xcassets" || source.pathExtension == "metal" || source.pathExtension == "storyboard" || source.pathExtension == "xib" {
                throw NativeBuildError.unsupported("\(item.source) must be compiled first")
            }
            return (source, item.destination)
        }
        // Refuse any symlinks, non-files, oversized files or tree bombs before invoking the compiler.
        var seen = Set<String>(), total = 0, count = 0
        for url in swift + native + objects + libraries + headers + frameworks.map(\.directory) + resources.map(\.0) + [plist] + (header.map { [$0] } ?? []) {
            try checkTree(url, seen: &seen, total: &total, count: &count)
        }
        return NativeBuildPlan(manifest: m, root: root, swiftSources: swift, nativeSources: native, objects: objects,
                               bridgingHeader: header, headerDirectories: headers, libraries: libraries,
                               frameworks: frameworks, resources: resources, infoPlist: plist)
    }

    private static func components(_ path: String) throws -> [String] {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, parts.count <= 32, parts.allSatisfy(safeComponent) else { throw NativeBuildError.invalid("unsafe path: \(path)") }
        return parts
    }
    private static func safeComponent(_ s: String) -> Bool {
        !s.isEmpty && s != "." && s != ".." && s.utf8.count <= 255 && !s.contains("/") && !s.contains("\\") && !s.contains("\0") && !s.hasPrefix("-") && !s.contains(":") && s.rangeOfCharacter(from: .controlCharacters) == nil
    }
    private static func identifier(_ s: String) -> Bool {
        guard let first = s.first, first.isASCII, first.isLetter || first == "_" else { return false }
        return s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }
    private static func versionParts(_ s: String) -> [Int]? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.count <= 5 && $0.allSatisfy(\.isNumber) }) else { return nil }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == parts.count else { return nil }
        return numbers + Array(repeating: 0, count: 3 - numbers.count)
    }
    private static func confined(_ path: String, under root: URL, directory: Bool?) throws -> URL {
        var result = root
        let parts = try components(path)
        for (index, part) in parts.enumerated() {
            result.appendPathComponent(part)
            guard let v = try? result.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey]) else { throw NativeBuildError.missing(path) }
            guard v.isSymbolicLink != true else { throw NativeBuildError.invalid("symbolic link: \(path)") }
            let expected = index < parts.count - 1 ? true : directory
            if expected == true && v.isDirectory != true { throw NativeBuildError.missing(path) }
            if expected == false && v.isRegularFile != true { throw NativeBuildError.missing(path) }
            if expected == nil && v.isDirectory != true && v.isRegularFile != true { throw NativeBuildError.invalid(path) }
        }
        return result
    }
    private static func checkTree(_ url: URL, seen: inout Set<String>, total: inout Int, count: inout Int) throws {
        guard seen.insert(url.standardizedFileURL.path).inserted else { return }
        count += 1; guard count <= maxEntries else { throw NativeBuildError.sizeLimit("file count") }
        let v = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard v.isSymbolicLink != true else { throw NativeBuildError.invalid("symbolic link: \(url.lastPathComponent)") }
        if v.isDirectory == true {
            for name in try FileManager.default.contentsOfDirectory(atPath: url.path).sorted() {
                guard safeComponent(name) else { throw NativeBuildError.invalid(name) }
                try checkTree(url.appendingPathComponent(name), seen: &seen, total: &total, count: &count)
            }
        } else if v.isRegularFile == true {
            let size = v.fileSize ?? 0
            guard size >= 0, size <= maxInputFileBytes, total <= maxInputBytes - size else { throw NativeBuildError.sizeLimit(url.lastPathComponent) }
            total += size
        } else { throw NativeBuildError.invalid("not a regular file: \(url.lastPathComponent)") }
    }
    private static func selectDeviceFramework(_ xcf: URL) throws -> Framework {
        let info = try confined("Info.plist", under: xcf, directory: false)
        guard (try info.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 1_048_576,
              let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: info), format: nil) as? [String: Any],
              let available = plist["AvailableLibraries"] as? [[String: Any]] else { throw NativeBuildError.invalid(xcf.lastPathComponent) }
        let slices = available.filter { $0["SupportedPlatform"] as? String == "ios" && $0["SupportedPlatformVariant"] == nil && ($0["SupportedArchitectures"] as? [String])?.contains("arm64") == true }
        guard slices.count == 1, let id = slices.first?["LibraryIdentifier"] as? String, let path = slices.first?["LibraryPath"] as? String else { throw NativeBuildError.unsupported("no unique iPhone arm64 slice: \(xcf.lastPathComponent)") }
        let dir = try confined("\(id)/\(path)", under: xcf, directory: true)
        guard dir.pathExtension == "framework" else { throw NativeBuildError.unsupported("only dynamic framework XCFrameworks; use staticLibraries for .a") }
        let name = dir.deletingPathExtension().lastPathComponent
        guard identifier(name) else { throw NativeBuildError.invalid(name) }
        return Framework(directory: dir, name: name, binary: try confined(name, under: dir, directory: false))
    }
}
