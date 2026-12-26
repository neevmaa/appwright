import Foundation
import Testing
@testable import EditRunKit

@Suite struct NativeProjectArchiveTests {
    private let dir: URL
    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("NativeProjectArchiveTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    private func cleanUp() { try? FileManager.default.removeItem(at: dir) }
    private func project(_ zip: inout HostileZip, prefix: String) {
        zip.file(prefix + "NativeBuild.json", """
        {"schemaVersion":1,"appName":"Test","executableName":"Test","bundleIdentifier":"com.example.test","version":"1.0","buildNumber":"1","sdkVersion":"27.3","minimumOS":"17.0","swiftLanguageVersion":5,"swiftSources":["App.swift"],"nativeSources":["Answer.m"],"nativeObjects":["Answer.o"],"bridgingHeader":"Answer.h","headerSearchPaths":[],"staticLibraries":[],"xcframeworks":[],"systemFrameworks":["Foundation"],"weakSystemFrameworks":[],"systemLibraries":[],"resources":[{"source":"Models/model.bin","destination":"Models/model.bin"}],"infoPlist":"Info.plist"}
        """)
        zip.file(prefix + "App.swift", "import Foundation")
        zip.file(prefix + "Answer.m", "int answer(void) { return 42; }")
        zip.file(prefix + "Answer.h", "int answer(void);")
        zip.add(.init(name: prefix + "Answer.o", data: [1, 2, 3]))
        zip.add(.init(name: prefix + "Models/model.bin", data: Array(repeating: 42, count: 20_000), deflate: true))
        zip.file(prefix + "Info.plist", "<plist version=\"1.0\"><dict/></plist>")
    }
    @Test(arguments: ["", "Wrapper/"])
    func validNativeZipPreservesBridgeAndResources(prefix: String) throws {
        defer { cleanUp() }
        var zip = HostileZip(); project(&zip, prefix: prefix)
        let url = try zip.write(in: dir)
        let extracted = try NativeProjectArchive.withProject(zip: url, in: dir) { root in
            let plan = try NativeBuildPlan.read(root: root)
            #expect(plan.nativeSources.count == 1)
            #expect(plan.bridgingHeader?.lastPathComponent == "Answer.h")
            #expect(try Data(contentsOf: plan.objects[0]) == Data([1,2,3]))
            #expect(try Data(contentsOf: plan.resources[0].source) == Data(repeating: 42, count: 20_000))
            return root
        }
        #expect(!FileManager.default.fileExists(atPath: extracted.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["in.zip"])
    }
    @Test func ambiguousManifestRejected() throws {
        defer { cleanUp() }
        var zip = HostileZip(); project(&zip, prefix: "A/"); project(&zip, prefix: "B/")
        let url = try zip.write(in: dir)
        #expect(throws: NativeBuildError.self) { try NativeProjectArchive.withProject(zip: url, in: dir) { _ in } }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["in.zip"])
    }
    @Test func unsafePathRejectedBeforeExtraction() throws {
        defer { cleanUp() }
        var zip = HostileZip(); project(&zip, prefix: ""); zip.file("../escape")
        let url = try zip.write(in: dir)
        #expect(throws: ProjectZipError.unsafePath("../escape")) { try NativeProjectArchive.withProject(zip: url, in: dir) { _ in } }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["in.zip"])
    }
    @Test func oversizedEntryRejectedBeforeInflation() throws {
        defer { cleanUp() }
        var zip = HostileZip(); project(&zip, prefix: "")
        zip.add(.init(name: "extra.bin", data: [0], deflate: true, declaredSize: NativeBuildPlan.maxInputFileBytes + 1))
        let url = try zip.write(in: dir)
        #expect(throws: NativeBuildError.sizeLimit("ZIP: 2 GiB total, 512 MiB per file, 20,000 entries")) {
            try NativeProjectArchive.withProject(zip: url, in: dir) { _ in }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["in.zip"])
    }
}
