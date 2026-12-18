import SwiftUI
import UniformTypeIdentifiers

/// Move the history recorded in Pathtraq into Wherebook (PathtraqImport.swift)
struct PathtraqImportView: View {
    @State private var isImporting = false
    @State private var isWorking = false
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                Button("ファイルを選ぶ") {
                    isImporting = true
                }
                .disabled(isWorking)
                if isWorking {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("読み込んでいます…")
                            .foregroundStyle(.secondary)
                    }
                }
                if let message {
                    Text(message)
                        .font(.lineSeed(.footnote))
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("Pathtraq から書き出した track archive（.jsonl.zip）を選ぶと、いまの記録にない分だけが足されます。")
            }
        }
        .navigationTitle("Pathtraq から移行")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.zip, .data]) { result in
            Task { await importArchive(result) }
        }
    }

    private func importArchive(_ result: Result<URL, Error>) async {
        isWorking = true
        message = nil
        defer { isWorking = false }
        do {
            let url = try result.get()
            // The procedure for reading a file outside the app that was chosen in "Files"
            let isScoped = url.startAccessingSecurityScopedResource()
            defer {
                if isScoped {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            // Reject files that are too large before reading (so the app does not run out of memory and crash)
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= PathtraqArchive.maxFileSize else { throw PathtraqArchive.ImportError.tooLarge }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let (added, skipped) = try await LocationStore.shared.importPathtraq(fileData: data)
            if added > 0 {
                // The history lands in months the automatic backup no longer re-sends: send every month again next time
                CloudBackupService.markIncomplete()
            }
            message = String(localized: "読み込みました（点 \(added)件を追加）。")
                + (skipped > 0 ? String(localized: "値がおかしい記録 \(skipped)件は読み込みませんでした。") : "")
        } catch {
            message = String(localized: "読み込めませんでした: \(error.localizedDescription)")
        }
    }
}
