import PluraCore
import SwiftUI

struct ArxivImportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var reference = ""
    @State private var isImporting = false
    @State private var failure: String?
    @FocusState private var referenceIsFocused: Bool

    private var canImport: Bool {
        !isImporting && !reference.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                TypeGlyph(type: .paper, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Import from arXiv")
                        .font(.headline)
                    Text("Paste a link or an identifier. Title, authors, year and abstract are filled in for you.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            TextField("", text: $reference, prompt: Text(verbatim: "https://arxiv.org/abs/1706.03762"))
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .focused($referenceIsFocused)
                .onSubmit(startImport)
                .disabled(isImporting)
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if isImporting {
                    ProgressView()
                        .controlSize(.small)
                    Text("Asking arXiv…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Import", action: startImport)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canImport)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear {
            if let pasted = NSPasteboard.general.string(forType: .string),
                pasted.localizedCaseInsensitiveContains("arxiv"), pasted.count < 200
            {
                reference = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            referenceIsFocused = true
        }
    }

    private func startImport() {
        guard canImport, let client = model.client else {
            return
        }
        isImporting = true
        failure = nil
        let reference = reference
        Task {
            do {
                let outcome = try await client.perform { try $0.importArxiv(reference: reference) }
                model.selection = .objects(.paper)
                model.selectedObjectID = outcome.object.id
                dismiss()
            } catch {
                failure = describe(error)
            }
            isImporting = false
        }
    }
}
