import EditRunKit
import SwiftUI
import UniformTypeIdentifiers

/// A separate device-build mode keeps Appwright's editable playgrounds and their small import limits unchanged.
struct NativeBuildSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var choosingArchive = false
    @State private var choosingFolder = false
    @State private var selection: Selection?
    @State private var busy = false
    @State private var status = "Choose a ZIP or folder containing NativeBuild.json."
    @State private var output: URL?
    @State private var error: String?

    private enum Selection: Sendable {
        case archive(URL), folder(URL)
        var url: URL {
            switch self { case .archive(let url), .folder(let url): return url }
        }
        func discardCopy() {
            if case .archive(let url) = self { PickedCopy.discard(url) }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Project") {
                    Button("Choose Project ZIP", systemImage: "doc.zipper") { choosingArchive = true }.disabled(busy)
                    Button("Choose Extracted Folder", systemImage: "folder") { choosingFolder = true }.disabled(busy)
                    if let selection { Text(selection.url.lastPathComponent).font(.footnote) }
                }
                Section("Device Build") {
                    Text("Compile locally with the installed iOS 27.3 SDK. Exports an IPA for your own signing. No simulator or remote Mac.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Compile IPA", systemImage: "hammer.fill") { build() }.disabled(selection == nil || busy)
                    if busy { ProgressView() }
                    Text(status).font(.caption).foregroundStyle(.secondary)
                    if let output { ShareLink(item: output) { Label("Save or Share IPA", systemImage: "square.and.arrow.up") } }
                    if let error { Text(error).font(.caption.monospaced()).foregroundStyle(.red).textSelection(.enabled) }
                }
                Section("Native Build Inputs") {
                    Text("Native project ZIPs and folders preserve paths, libraries, device XCFrameworks and large resources. The current toolchain requires precompiled native object files for Objective-C/C/C++. Asset catalogs must be converted to their compiled files.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Native Project")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { selection?.discardCopy(); selection = nil; dismiss() }.disabled(busy) } }
            // The copy picker is required on some re-signed installs, where open-in-place cannot select Files items.
            .copyingFileImporter(isPresented: $choosingArchive, allowedContentTypes: [.zip]) { result in
                switch result {
                case .success(let url): choose(.archive(url))
                case .failure(let issue): error = issue.localizedDescription
                }
            }
            .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let url): choose(.folder(url))
                case .failure(let issue): error = issue.localizedDescription
                }
            }
            // Explicit close frees the copied ZIP. Prevent accidental dismissal leaving a large copy behind.
            .interactiveDismissDisabled(busy || selection != nil)
        }
    }

    private func choose(_ new: Selection) {
        selection?.discardCopy()
        selection = new; output = nil; error = nil
        status = "Ready to validate project and compile."
    }

    private func build() {
        guard let selection else { return }
        busy = true; output = nil; error = nil
        status = "Starting on-device build…"
        Task {
            let builder = NativeFolderBuilder()
            do {
                output = try await Task.detached(priority: .userInitiated) {
                    let report: @Sendable (String) -> Void = { update in Task { @MainActor in status = update } }
                    switch selection {
                    case .archive(let zip):
                        report("Unpacking native project ZIP…")
                        return try NativeProjectArchive.withProject(zip: zip) { root in
                            try builder.build(root: root, progress: report)
                        }
                    case .folder(let root):
                        return try builder.build(root: root, progress: report)
                    }
                }.value
                status = "IPA ready. Sign with your normal signing app before installing."
            } catch {
                self.error = error.localizedDescription
                status = "Build stopped. The original project was not changed."
            }
            busy = false
        }
    }
}
