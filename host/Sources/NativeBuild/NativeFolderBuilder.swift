import Foundation
import EditRunKit
import ToolchainKit

/// Pure device build path. No process spawning, JIT, guest launch, simulator, or signing credentials.
/// Compile Swift and C-family translation units in-process, or link supplied device objects.
struct NativeFolderBuilder: Sendable {
    let paths: BuildPaths
    init(paths: BuildPaths = .live()) { self.paths = paths }

    func build(root: URL, progress: @escaping @Sendable (String) -> Void) throws -> URL {
        guard BuildPaths.target == .ios else { throw NativeBuildError.unsupported("device-only build") }
        guard let result = ToolchainLock.withLock({ Result { try run(root: root, progress: progress) } }) else {
            throw NativeBuildError.failed("The compiler is busy. Try again after the current build.")
        }
        return try result.get()
    }

    private func run(root: URL, progress: @escaping @Sendable (String) -> Void) throws -> URL {
        let granted = root.startAccessingSecurityScopedResource()
        defer { if granted { root.stopAccessingSecurityScopedResource() } }
        progress("Checking project files…")
        let plan = try NativeBuildPlan.read(root: root)
        let m = plan.manifest
        // Source and prebuilt objects are mutually exclusive until the manifest records a per-object mapping.
        guard plan.nativeSources.isEmpty || plan.objects.isEmpty else {
            throw NativeBuildError.invalid("choose native source compilation or supplied device objects, not both")
        }
        guard paths.isSDKInstalled(version: m.sdkVersion) else {
            throw NativeBuildError.failed("Download the iOS \(m.sdkVersion) SDK in Settings > Signing & Runtime > iOS SDK first.")
        }
        guard otc_link_can_run_again() != 0 else { throw NativeBuildError.failed("Restart the compiler app to build again.") }
        let fm = FileManager.default
        let job = paths.caches.appendingPathComponent("NativeBuilds", isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: job, withIntermediateDirectories: true)
        let log = job.appendingPathComponent("build.log")
        _ = fm.createFile(atPath: log.path, contents: nil)
        let output = job.appendingPathComponent("executable")
        let swiftObject = job.appendingPathComponent("swift.o")
        let moduleCache = ModuleCachePath.url(caches: paths.caches, target: BuildPaths.target.rawValue, sdkVersion: m.sdkVersion)
        try fm.createDirectory(at: moduleCache, withIntermediateDirectories: true)
        let env = try paths.toolchain.environment(platform: .device, minOS: m.minimumOS, sdkVersion: m.sdkVersion,
                                                  projectSDK: m.sdkVersion, moduleCache: moduleCache,
                                                  compilerID: ToolchainInfo.swiftVersion)
        let frameworkParents = Array(Set(plan.frameworks.map { $0.directory.deletingLastPathComponent().path })).sorted()
        var nativeObjects = plan.objects.map(\.path)
        for (index, source) in plan.nativeSources.enumerated() {
            let object = job.appendingPathComponent("native-\(index).o")
            let args = try NativeClangArguments.make(source: source, output: object, triple: env.triple, sdk: env.sdk,
                                                       resourceDir: env.resourceDir, minOS: env.minOS, sdkVersion: env.sdkVersion,
                                                       moduleCache: env.moduleCachePath, includes: plan.headerDirectories.map(\.path),
                                                       frameworkParents: frameworkParents)
            progress("Compiling \(source.lastPathComponent)…")
            let compiled = Runner.stage("Native Clang", args: args, logURL: log, log: progress) { argc, argv, path in
                otc_clang_cc1(argc, argv, path)
            }
            guard compiled.exitCode == 0 else { throw failure("Native source \(source.lastPathComponent)", log: log) }
            nativeObjects.append(object.path)
        }
        var swift = ["-c"] + plan.swiftSources.map(\.path)
        swift += ["-target", env.triple, "-sdk", env.sdk, "-resource-dir", env.resourceDir,
                  "-module-name", m.executableName, "-O", "-swift-version", String(m.swiftLanguageVersion),
                  "-module-cache-path", env.moduleCachePath, "-diagnostic-style", "llvm", "-no-color-diagnostics", "-enable-cross-import-overlays"]
        if !plan.swiftSources.contains(where: { $0.lastPathComponent == "main.swift" }) { swift.append("-parse-as-library") }
        for include in plan.headerDirectories { swift += ["-I", include.path, "-Xcc", "-I\(include.path)"] }
        for parent in frameworkParents { swift += ["-F", parent, "-Xcc", "-F\(parent)"] }
        if let header = plan.bridgingHeader { swift += ["-import-objc-header", header.path] }
        swift += ["-in-process-plugin-server-path", env.pluginServerPath, "-plugin-path", env.pluginPath, "-o", swiftObject.path]
        progress("Compiling Swift for iPhone/iPad…")
        let compile = Runner.stage("Native Swift", args: swift, logURL: log, log: progress) { argc, argv, path in
            otc_frontend(argc, argv, path)
        }
        guard compile.exitCode == 0 else { throw failure("Swift compilation", log: log) }
        var link = BuildArgs.link(objects: [swiftObject.path] + nativeObjects + plan.libraries.map(\.path), output: output.path, env: env)
        var extra: [String] = []
        for parent in frameworkParents { extra += ["-F", parent] }
        for framework in plan.frameworks { extra += ["-framework", framework.name] }
        for name in m.systemFrameworks { extra += ["-framework", name] }
        for name in m.weakSystemFrameworks { extra += ["-weak_framework", name] }
        for name in m.systemLibraries { extra += ["-l\(name)"] }
        if !plan.frameworks.isEmpty { extra += ["-rpath", "@executable_path/Frameworks"] }
        link.insert(contentsOf: extra, at: link.count - 2)
        progress("Linking native libraries and device executable…")
        let linked = Runner.stage("Native link", args: link, logURL: log, log: progress) { argc, argv, path in
            otc_link(argc, argv, path)
        }
        guard linked.exitCode == 0 else { throw failure("Native linking", log: log) }
        progress("Packaging models, libraries and resources…")
        let app = job.appendingPathComponent(m.appName + ".app", isDirectory: true)
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        let executable = app.appendingPathComponent(m.executableName)
        try fm.copyItem(at: output, to: executable)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        for item in plan.resources {
            let dest = app.appendingPathComponent(item.destination)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: item.source, to: dest)
        }
        if !plan.frameworks.isEmpty {
            let dir = app.appendingPathComponent("Frameworks", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for framework in plan.frameworks {
                try fm.copyItem(at: framework.directory, to: dir.appendingPathComponent(framework.directory.lastPathComponent))
            }
        }
        guard (try plan.infoPlist.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 1_048_576,
              var plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: plan.infoPlist), format: nil) as? [String: Any] else {
            throw NativeBuildError.invalid("Info.plist")
        }
        // The manifest, not generated Xcode variable placeholders, supplies the final identity.
        plist["CFBundleExecutable"] = m.executableName; plist["CFBundleIdentifier"] = m.bundleIdentifier
        plist["CFBundleName"] = m.appName; plist["CFBundleDisplayName"] = m.appName
        plist["CFBundlePackageType"] = "APPL"; plist["CFBundleVersion"] = m.buildNumber
        plist["CFBundleShortVersionString"] = m.version; plist["MinimumOSVersion"] = m.minimumOS
        plist["CFBundleSupportedPlatforms"] = ["iPhoneOS"]; plist["LSRequiresIPhoneOS"] = true
        if plist["CFBundleDevelopmentRegion"] == nil || (plist["CFBundleDevelopmentRegion"] as? String)?.hasPrefix("$(") == true { plist["CFBundleDevelopmentRegion"] = "en" }
        if plist["UIDeviceFamily"] == nil { plist["UIDeviceFamily"] = [1, 2] }
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: app.appendingPathComponent("Info.plist"))
        // Use upstream's bounded streaming ZIP writer, with a larger dedicated limit; no whole-model Data allocation.
        let limits = ZipLimits(maxFileBytes: NativeBuildPlan.maxInputFileBytes, maxTotalBytes: NativeBuildPlan.maxInputBytes)
        let ipa = job.appendingPathComponent(m.appName + ".ipa")
        let entries = try BundleZipEntries.entries(of: app, under: "Payload/\(m.appName).app", limits: limits)
        progress("Exporting IPA (requires signing before installation)…")
        try ZipWriter.write(entries, to: ipa, limits: limits)
        // The independent .ipa is the deliverable. Keep only the build log and IPA, not duplicate 600 MB bundles.
        try? fm.removeItem(at: app); try? fm.removeItem(at: swiftObject); try? fm.removeItem(at: output)
        for object in nativeObjects where object.hasPrefix(job.path + "/") { try? fm.removeItem(atPath: object) }
        return ipa
    }

    private func failure(_ phase: String, log: URL) -> NativeBuildError {
        // Read only the tail of a potentially long compiler log for the UI.
        let tail: String = (try? FileHandle(forReadingFrom: log)).flatMap { handle in
            defer { try? handle.close() }
            guard let end = try? handle.seekToEnd() else { return nil }
            try? handle.seek(toOffset: end > 12000 ? end - 12000 : 0)
            guard let data = try? handle.readToEnd() else { return nil }
            return String(decoding: data, as: UTF8.self)
        } ?? "See build.log."
        return .failed("\(phase) failed.\n\(tail)")
    }
}
