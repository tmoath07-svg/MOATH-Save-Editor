import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @State private var showingImporter = false
    @State private var showingExporter = false
    @State private var selectedFile: URL?
    @State private var fileData: Data?
    @State private var status = "Import a save file to inspect it locally."

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Image(systemName: "square.stack.3d.up")
                    .font(.system(size: 48))
                    .foregroundStyle(.tint)

                Text("MOATH Save Editor")
                    .font(.largeTitle.bold())

                Text("Local save-file workspace")
                    .font(.headline)
                    .foregroundStyle(.secondary)

                GroupBox("Selected file") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(selectedFile?.lastPathComponent ?? "No file selected")
                            .font(.body.weight(.medium))
                        if let fileData {
                            Text("\(fileData.count.formatted()) bytes")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Button {
                    showingImporter = true
                } label: {
                    Label("Import save file", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)

                Button {
                    showingExporter = true
                } label: {
                    Label("Export unchanged copy", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(fileData == nil)

                Spacer()

                Text("Editing and Xbox cloud sync are not enabled in this initial build.")
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
            .padding()
            .navigationTitle("Workspace")
            .fileImporter(
                isPresented: $showingImporter,
                allowedContentTypes: [.data, .item],
                allowsMultipleSelection: false,
                onCompletion: handleImport
            )
            .fileExporter(
                isPresented: $showingExporter,
                document: ExportedFile(data: fileData ?? Data()),
                contentType: .data,
                defaultFilename: exportFilename,
                onCompletion: handleExport
            )
        }
    }

    private var exportFilename: String {
        guard let selectedFile else { return "save-copy" }
        return selectedFile.deletingPathExtension().lastPathComponent + "-copy"
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { return }
            let didAccess = url.startAccessingSecurityScopedResource()
            defer {
                if didAccess { url.stopAccessingSecurityScopedResource() }
            }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            selectedFile = url
            fileData = data
            status = "File imported. Original bytes are kept unchanged."
        } catch {
            status = "Import failed: \(error.localizedDescription)"
        }
    }

    private func handleExport(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            status = "Exported copy: \(url.lastPathComponent)"
        case .failure(let error):
            status = "Export failed: \(error.localizedDescription)"
        }
    }
}

struct ExportedFile: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
