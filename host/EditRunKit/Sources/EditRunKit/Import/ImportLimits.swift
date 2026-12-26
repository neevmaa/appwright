import Foundation

/// Bounds on an imported archive. The extracted cap is enforced on the bytes actually inflated, not on the sizes an
/// archive declares.
public struct ImportLimits: Equatable, Sendable {
    public let maxCompressedBytes: Int
    public let maxEntries: Int
    public let maxExtractedBytes: Int
    public let maxEntryBytes: Int?
    public let maxDirectoryBytes: Int?

    public init(maxCompressedBytes: Int, maxEntries: Int, maxExtractedBytes: Int,
                maxEntryBytes: Int? = nil, maxDirectoryBytes: Int? = nil) {
        self.maxCompressedBytes = maxCompressedBytes
        self.maxEntries = maxEntries
        self.maxExtractedBytes = maxExtractedBytes
        self.maxEntryBytes = maxEntryBytes
        self.maxDirectoryBytes = maxDirectoryBytes
    }

    public static let standard = ImportLimits(maxCompressedBytes: 25 << 20, maxEntries: 10_000, maxExtractedBytes: 150 << 20)
}
