import Foundation

/// Extracts a native project ZIP into an isolated temporary directory. Unlike the regular editor import,
/// this preserves the layout, precompiled native objects, library files and large resources.
public enum NativeProjectArchive {
    public static let limits = ImportLimits(
        maxCompressedBytes: NativeBuildPlan.maxInputBytes,
        maxEntries: NativeBuildPlan.maxEntries,
        maxExtractedBytes: NativeBuildPlan.maxInputBytes,
        maxEntryBytes: NativeBuildPlan.maxInputFileBytes,
        maxDirectoryBytes: 32 * 1024 * 1024
    )

    public static func withProject<T>(zip: URL, in temporaryDirectory: URL = FileManager.default.temporaryDirectory,
                                      _ body: (URL) throws -> T) throws -> T {
        let root = temporaryDirectory.appendingPathComponent("NativeProject-\(UUID().uuidString)", isDirectory: true)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        do {
            let dropped = try ProjectZipExtractor.extract(zip: zip, to: root, limits: limits)
            guard dropped.isEmpty else { throw NativeBuildError.invalid("ZIP contains unusable file names") }
        } catch let error as ProjectZipError {
            switch error {
            case .archiveTooLarge, .tooManyEntries, .extractedTooLarge:
                throw NativeBuildError.sizeLimit("ZIP: 2 GiB total, 512 MiB per file, 20,000 entries")
            default: throw error
            }
        }
        let children = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        let folders = try children.filter { url in
            let v = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            return v.isDirectory == true && v.isSymbolicLink != true
        }
        let candidates = ([root] + folders).filter { dir in
            let manifest = dir.appendingPathComponent(NativeBuildPlan.manifestName)
            return (try? manifest.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).map {
                $0.isRegularFile == true && $0.isSymbolicLink != true
            } ?? false
        }
        guard candidates.count == 1, let project = candidates.first else {
            throw NativeBuildError.invalid("ZIP must contain exactly one NativeBuild.json at its root or inside one project folder")
        }
        _ = try NativeBuildPlan.read(root: project)
        return try body(project)
    }
}
