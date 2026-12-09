import Foundation
import PDFKit

nonisolated struct FileFingerprint: Equatable, Sendable {
    let modified: Date?
    let size: Int?

    static func of(_ url: URL) -> FileFingerprint? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)) else {
            return nil
        }
        return FileFingerprint(
            modified: attributes[.modificationDate] as? Date,
            size: (attributes[.size] as? NSNumber)?.intValue
        )
    }
}

nonisolated enum PDFSaveError: LocalizedError, Equatable {
    case unreadableOutput

    var errorDescription: String? {
        switch self {
        case .unreadableOutput: ReaderStrings.Failures.unreadableOutput
        }
    }
}

nonisolated enum PDFFileSaver {
    typealias Replace = @Sendable (_ original: URL, _ replacement: URL) throws -> Void

    static let replaceInPlace: Replace = { original, replacement in
        _ = try FileManager.default.replaceItemAt(original, withItemAt: replacement)
    }

    static func temporaryURL(beside url: URL) -> URL {
        let name = ".\(url.deletingPathExtension().lastPathComponent).plec-\(UUID().uuidString).tmp"
        return url.deletingLastPathComponent().appending(path: name, directoryHint: .notDirectory)
    }

    static func save(
        _ data: Data,
        to url: URL,
        expectedPageCount: Int,
        backup: URL? = nil,
        replace: Replace = replaceInPlace
    ) throws {
        guard let check = PDFDocument(data: data), check.pageCount == expectedPageCount else {
            throw PDFSaveError.unreadableOutput
        }
        let temporary = temporaryURL(beside: url)
        do {
            try data.write(to: temporary, options: .withoutOverwriting)
            guard let written = PDFDocument(url: temporary), written.pageCount == expectedPageCount else {
                throw PDFSaveError.unreadableOutput
            }
            if let backup {
                try keepOriginal(of: url, at: backup)
            }
            try replace(url, temporary)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    static func keepOriginal(of url: URL, at backup: URL) throws {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: backup.path(percentEncoded: false)),
            manager.fileExists(atPath: url.path(percentEncoded: false))
        else {
            return
        }
        let folder = backup.deletingLastPathComponent()
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = folder.appending(
            path: ".\(backup.lastPathComponent).\(UUID().uuidString).tmp",
            directoryHint: .notDirectory
        )
        do {
            try manager.copyItem(at: url, to: staging)
            try manager.moveItem(at: staging, to: backup)
        } catch {
            try? manager.removeItem(at: staging)
            throw error
        }
    }
}

nonisolated enum ReaderFile {
    enum Outcome: Sendable {
        case missing
        case unreadable
        case loaded(Data, FileFingerprint?)
    }

    static func read(_ url: URL) async -> Outcome {
        await Task.detached(priority: .userInitiated) {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isFolder) else {
                return .missing
            }
            guard !isFolder.boolValue, let data = try? Data(contentsOf: url) else {
                return .unreadable
            }
            return .loaded(data, FileFingerprint.of(url))
        }.value
    }
}
