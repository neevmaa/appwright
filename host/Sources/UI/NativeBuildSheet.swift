import SwiftUI
import UniformTypeIdentifiers

/// A separate device-build mode keeps Appwright's editable playgrounds and their small import limits unchanged.
struct NativeBuildSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var choosingFolder = false
    @State private var folder: URL?
    @State private var busy = false
    @State private var status = "Choose an extracted project folder containing NativeBuild.json."
    @State private var output: URL?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Project") {
                    Button("Choose Build Folder", systemImage: "folder") { choosingFolder = true }.disabled(busy)
                    if let folder { Text(folder.lastPathComponent).font(.footnote) }
                }
                Section("Device Build") {
                    Text("Compile locally with the installed iOS 27.3 SDK. Exports an IPA for your own signing. No simulator or remote Mac.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Compile IPA", systemImage: "hammer.fill") { build() }.disabled(folder == nil || busy)
                    if busy { ProgressView() }
                    Text(status).font(.caption).foregroundStyle(.secondary)
                    if let output { ShareLink(item: output) { Label("Save or Share IPA", systemImage: "square.and.arrow.up") } }
                    if let error { Text(error).font(.caption.monospaced()).foregroundStyle(.red).textSelection(.enabled) }
                }
                Section("Native Build Inputs") {
                    Text("Use a manifest to preserve paths, libraries, device XCFrameworks and large resources. The extended toolchain compiles Objective-C/C/C++ locally or accepts precompiled iPhone object files. Asset catalogs must be converted to their compiled files.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Native Project")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(busy) } }
            .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let selected): folder = selected; output = nil; status = "Ready to validate project."; error = nil
                case .failure(let issue): error = issue.localizedDescription
                }
            }
            .interactiveDismissDisabled(busy)
        }
    }
    private func build() {
        guard let folder else { return }
        busy = true; output = nil; error = nil
        status = "Starting on-device build…"
        Task {
            let builder = NativeFolderBuilder()
            do {
                output = try await Task.detached(priority: .userInitiated) {
                    try builder.build(root: folder) { update in Task { @MainActor in status = update } }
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
