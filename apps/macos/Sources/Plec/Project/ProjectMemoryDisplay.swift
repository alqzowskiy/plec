import Foundation
import PlecCore

nonisolated enum ProjectMemoryDisplay {
    static let shortCommitLength = 7

    static func showsBadge(_ staleness: NoteStaleness) -> Bool {
        staleness.state == .stale
    }

    static func badgeHelp(_ staleness: NoteStaleness) -> String {
        switch staleness.reason {
        case .neverVerified:
            String(localized: "This note was never checked against its sources.")
        case .unknownCommit:
            String(localized: "The commit this note was checked at is no longer in the repository.")
        case .sourcesChanged where !staleness.changed.isEmpty:
            String(localized: "\(staleness.changed.count) files changed since the last check.")
        default:
            String(localized: "Its sources changed since it was last checked.")
        }
    }

    static func shortCommit(_ commit: String?) -> String? {
        guard let commit = commit?.trimmingCharacters(in: .whitespaces), !commit.isEmpty else {
            return nil
        }
        return String(commit.prefix(shortCommitLength))
    }
}

nonisolated struct SourcesSectionModel: Equatable {
    nonisolated struct Row: Identifiable, Equatable {
        nonisolated enum State: Equatable {
            case unchanged
            case changed
            case missing
            case unknown
        }

        let path: String
        let state: State
        let changedFiles: [String]

        var id: String {
            path
        }

        var isPattern: Bool {
            path.contains("*") || path.contains("?")
        }

        var symbolName: String {
            if isPattern {
                return "asterisk"
            }
            let name = path.split(separator: "/").last ?? ""
            return path.hasSuffix("/") || !name.contains(".") ? "folder" : "doc.text"
        }
    }

    let rows: [Row]
    let caption: String?
    let canMarkChecked: Bool
    let markHelp: String

    init(staleness: NoteStaleness, status: ProjectStatus?) {
        rows = staleness.sources.map { source in
            let state: Row.State
            if source.missing {
                state = .missing
            } else if !source.changed.isEmpty {
                state = .changed
            } else if staleness.state == .unknown {
                state = .unknown
            } else {
                state = .unchanged
            }
            let trimmed = source.path.hasSuffix("/") ? String(source.path.dropLast()) : source.path
            return Row(
                path: source.path,
                state: state,
                changedFiles: source.changed.filter { $0 != trimmed }
            )
        }
        caption = Self.caption(staleness: staleness, status: status)
        let unavailable = Self.unavailableReason(status)
        canMarkChecked = unavailable == nil
        markHelp = unavailable ?? String(localized: "Records the current commit as the one this note was checked against.")
    }

    private static func caption(staleness: NoteStaleness, status: ProjectStatus?) -> String? {
        guard let status, status.rootState == .ready else {
            return nil
        }
        guard status.isGit else {
            return String(localized: "Compared by modification time")
        }
        if let commit = ProjectMemoryDisplay.shortCommit(staleness.verified) {
            return String(localized: "Checked at \(commit)")
        }
        return String(localized: "Never checked")
    }

    static func unavailableReason(_ status: ProjectStatus?) -> String? {
        guard let status else {
            return String(localized: "Choose the code folder in Settings first.")
        }
        switch status.rootState {
        case .notSet:
            return String(localized: "Choose the code folder in Settings first.")
        case .missing, .notAFolder:
            return String(localized: "The code folder cannot be found.")
        case .ready:
            break
        }
        if !status.isGit {
            return status.gitAvailable
                ? String(localized: "The code folder is not a git repository, so there is no commit to mark.")
                : String(localized: "Git is not installed, so the current commit is unknown.")
        }
        if status.head == nil {
            return String(localized: "The repository has no commits yet.")
        }
        return nil
    }
}

nonisolated enum ProjectRootDisplay {
    nonisolated struct Banner: Equatable {
        let title: String
        let detail: String
    }

    static func banner(for status: ProjectStatus?) -> Banner? {
        guard let status else {
            return nil
        }
        let place = status.path ?? status.root ?? ""
        switch status.rootState {
        case .ready:
            return nil
        case .notSet:
            return Banner(
                title: String(localized: "Choose the code folder"),
                detail: String(localized: "This space keeps the memory of a code project. Choose its folder so Plec and your agents can tell which notes are out of date.")
            )
        case .missing:
            return Banner(
                title: String(localized: "The code folder is missing"),
                detail: String(localized: "Plec cannot find \(place). Choose the folder again if it moved, or connect the disk it is on.")
            )
        case .notAFolder:
            return Banner(
                title: String(localized: "The code folder is missing"),
                detail: String(localized: "There is a file at \(place), not a folder. Choose the folder of the project.")
            )
        }
    }

    static func stateText(_ status: ProjectStatus) -> String {
        switch status.rootState {
        case .notSet:
            return String(localized: "No code folder chosen")
        case .missing:
            return String(localized: "The folder cannot be found")
        case .notAFolder:
            return String(localized: "This is a file, not a folder")
        case .ready:
            break
        }
        guard status.isGit else {
            return status.gitAvailable
                ? String(localized: "Not a git repository. Notes are compared with the modification times of their sources.")
                : String(localized: "Git is not installed. Notes in a git repository cannot be checked.")
        }
        guard let commit = ProjectMemoryDisplay.shortCommit(status.head) else {
            return String(localized: "Git repository without commits")
        }
        if let branch = status.branch {
            return String(localized: "Git repository, branch \(branch) at \(commit)")
        }
        return String(localized: "Git repository at \(commit)")
    }

    static func staleText(_ status: ProjectStatus) -> String {
        String(localized: "Stale notes: \(Int(status.stale)) of \(Int(status.notes))")
    }
}
