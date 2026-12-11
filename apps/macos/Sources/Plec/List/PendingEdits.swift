import Foundation
import Observation
import PlecCore

@Observable
final class PendingEdits {
    private struct Entry {
        let listedRevision: String
        var savedRevision: String?
        var fields: [String: FieldValue?] = [:]
        var tags: [String]?
    }

    private var entries: [String: Entry] = [:]

    private func entry(for summary: ObjectSummary) -> Entry? {
        guard let entry = entries[summary.id], entry.listedRevision == summary.revision else {
            return nil
        }
        return entry
    }

    func value(of name: String, in summary: ObjectSummary) -> FieldValue? {
        if let pending = entry(for: summary)?.fields[name] {
            return pending
        }
        return summary.fields.value(named: name)
    }

    func tags(of summary: ObjectSummary) -> [String] {
        entry(for: summary)?.tags ?? summary.tags
    }

    func expectedRevision(for summary: ObjectSummary) -> String {
        entry(for: summary)?.savedRevision ?? summary.revision
    }

    func changes(_ edit: ObjectEdit, in summary: ObjectSummary) -> Bool {
        switch edit {
        case .field(let name, let value):
            value != self.value(of: name, in: summary)
        case .tags(let tags):
            tags != self.tags(of: summary)
        }
    }

    @discardableResult
    func perform(_ edit: ObjectEdit, on summary: ObjectSummary, using model: AppModel) async -> EditOutcome {
        guard changes(edit, in: summary) else {
            return .saved(revision: expectedRevision(for: summary))
        }
        let expected = expectedRevision(for: summary)
        let previous = entry(for: summary)
        var updated = previous ?? Entry(listedRevision: summary.revision)
        record(edit, in: &updated)
        entries[summary.id] = updated
        let outcome = await model.apply(edit, to: summary, expectedRevision: expected)
        guard var current = entries[summary.id], current.listedRevision == summary.revision else {
            return outcome
        }
        if case .saved(let revision) = outcome {
            current.savedRevision = revision
        } else {
            restore(edit, from: previous, in: &current)
        }
        entries[summary.id] = current
        return outcome
    }

    private func record(_ edit: ObjectEdit, in entry: inout Entry) {
        switch edit {
        case .field(let name, let value):
            entry.fields[name] = .some(value)
        case .tags(let tags):
            entry.tags = tags
        }
    }

    private func restore(_ edit: ObjectEdit, from previous: Entry?, in entry: inout Entry) {
        switch edit {
        case .field(let name, _):
            if let earlier = previous?.fields[name] {
                entry.fields[name] = .some(earlier)
            } else {
                entry.fields.removeValue(forKey: name)
            }
        case .tags:
            entry.tags = previous?.tags
        }
    }
}
