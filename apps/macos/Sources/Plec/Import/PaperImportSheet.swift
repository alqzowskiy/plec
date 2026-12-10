import PlecCore
import SwiftUI
import UniformTypeIdentifiers

nonisolated enum ImportInput: Equatable, Sendable {
    case reference(String)
    case bibtex(String)

    static func classify(_ text: String) -> ImportInput? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        return trimmed.hasPrefix("@") ? .bibtex(trimmed) : .reference(trimmed)
    }

    static func looksImportable(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count < 300, !trimmed.contains("\n") else {
            return false
        }
        let lowered = trimmed.lowercased()
        return lowered.contains("arxiv") || lowered.contains("doi.org/") || lowered.hasPrefix("doi:")
            || lowered.hasPrefix("10.")
    }
}

nonisolated struct BibtexOutcome: Equatable, Sendable {
    let created: Int
    let existing: Int
    let failures: [String]
    let firstCreatedID: String?
    let paperIDs: [String]

    init(_ result: BibtexImport) {
        created = result.created.count
        existing = result.existing.count
        paperIDs = (result.created + result.existing).map(\.id)
        failures = result.failed.map { failure in
            failure.key.isEmpty ? failure.message : "\(failure.key): \(failure.message)"
        }
        firstCreatedID = result.created.first?.id
    }

    var summary: String {
        var parts = [String(localized: "Imported: \(created)")]
        if existing > 0 {
            parts.append(String(localized: "Already here: \(existing)"))
        }
        if !failures.isEmpty {
            parts.append(String(localized: "Skipped: \(failures.count)"))
        }
        return parts.joined(separator: ". ")
    }
}

struct PaperImportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var reference = ""
    @State private var isImporting = false
    @State private var failure: String?
    @State private var bibtexOutcome: BibtexOutcome?
    @FocusState private var referenceIsFocused: Bool

    private var canImport: Bool {
        !isImporting && ImportInput.classify(reference) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                TypeGlyph(type: .paper, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Import Paper")
                        .font(.headline)
                    Text("Paste an arXiv link, an arXiv identifier or a DOI. Title, authors, year and abstract are filled in for you. A BibTeX file brings in a whole library at once.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            TextField("", text: $reference, prompt: Text(verbatim: "arxiv.org/abs/1706.03762  ·  10.1145/3635636.3656204"))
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
            if let bibtexOutcome {
                VStack(alignment: .leading, spacing: 4) {
                    Label(bibtexOutcome.summary, systemImage: "checkmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    ForEach(bibtexOutcome.failures.prefix(5), id: \.self) { line in
                        Text(verbatim: line)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
            }
            HStack {
                if isImporting {
                    ProgressView()
                        .controlSize(.small)
                    Text("Looking it up…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Button("BibTeX File…", action: chooseBibtexFile)
                }
                Spacer()
                Button(bibtexOutcome == nil ? String(localized: "Cancel") : String(localized: "Done"), role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Import", action: startImport)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canImport)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            if let pasted = NSPasteboard.general.string(forType: .string),
                ImportInput.looksImportable(pasted)
            {
                reference = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            referenceIsFocused = true
        }
    }

    private func startImport() {
        guard canImport, let input = ImportInput.classify(reference) else {
            return
        }
        switch input {
        case .reference(let reference):
            importReference(reference)
        case .bibtex(let text):
            importBibtex(text)
        }
    }

    private func importReference(_ reference: String) {
        guard let client = model.client else {
            return
        }
        isImporting = true
        failure = nil
        bibtexOutcome = nil
        Task {
            do {
                let outcome = try await client.perform { try $0.importReference(reference: reference) }
                model.selection = .objects(.paper)
                model.selectedObjectID = outcome.object.id
                model.fetchPDFs(of: [outcome.object.id])
                dismiss()
            } catch {
                failure = describe(error)
            }
            isImporting = false
        }
    }

    private func importBibtex(_ text: String) {
        guard let client = model.client else {
            return
        }
        isImporting = true
        failure = nil
        bibtexOutcome = nil
        Task {
            do {
                let result = try await client.perform { try $0.importBibtex(text: text) }
                let outcome = BibtexOutcome(result)
                bibtexOutcome = outcome
                model.fetchPDFs(of: outcome.paperIDs)
                reference = ""
                model.selection = .objects(.paper)
                if let created = outcome.firstCreatedID {
                    model.selectedObjectID = created
                }
            } catch {
                failure = describe(error)
            }
            isImporting = false
        }
    }

    private func chooseBibtexFile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "bib") ?? .plainText, .plainText]
        guard panel.runModal() == .OK, let file = panel.url else {
            return
        }
        guard let text = try? String(contentsOf: file, encoding: .utf8) else {
            failure = String(localized: "This file could not be read as text.")
            return
        }
        importBibtex(text)
    }
}
