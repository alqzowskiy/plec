import AppKit
import SwiftUI

nonisolated enum FieldDates {
    static func date(from text: String?, calendar: Calendar = .current) -> Date? {
        guard let iso = text.flatMap(FieldInput.isoDate) else {
            return nil
        }
        let parts = iso.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else {
            return nil
        }
        var components = DateComponents()
        components.year = parts[0]
        components.month = parts[1]
        components.day = parts[2]
        components.hour = 12
        return calendar.date(from: components)
    }

    static func string(from date: Date, calendar: Calendar = .current) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year ?? 1970, components.month ?? 1, components.day ?? 1)
    }
}

nonisolated enum WebLink {
    private static let schemes: Set<String> = ["http", "https", "mailto", "ftp"]

    static func url(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else {
            return nil
        }
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), schemes.contains(scheme) {
            return url
        }
        guard trimmed.contains("."), !trimmed.hasPrefix("."), !trimmed.contains(":") else {
            return nil
        }
        return URL(string: "https://" + trimmed)
    }
}

struct EmptyValueHint: View {
    var body: some View {
        Text("Empty")
            .foregroundStyle(Palette.textTertiary.opacity(0.6))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct NumberValueField: View {
    let label: String
    let value: Double?
    let onCommit: (Double?) -> Void
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    private var shown: String {
        value.map(FieldInput.formatted) ?? ""
    }

    var body: some View {
        TextField(label, text: $draft, prompt: Text(verbatim: ""))
            .textFieldStyle(.plain)
            .labelsHidden()
            .monospacedDigit()
            .focused($isFocused)
            .overlay(alignment: .leading) {
                if draft.isEmpty {
                    EmptyValueHint()
                }
            }
            .onAppear {
                draft = shown
            }
            .onChange(of: value) {
                if !isFocused {
                    draft = shown
                }
            }
            .onSubmit(commit)
            .onChange(of: isFocused) { _, focused in
                if !focused {
                    commit()
                }
            }
    }

    private func commit() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            if value != nil {
                onCommit(nil)
            }
            return
        }
        guard let parsed = Double(trimmed.replacingOccurrences(of: ",", with: ".")), parsed.isFinite else {
            NSSound.beep()
            draft = shown
            return
        }
        if parsed != value {
            onCommit(parsed)
        }
        draft = FieldInput.formatted(parsed)
    }
}

struct DateValueField: View {
    let label: String
    let value: String?
    let onCommit: (String?) -> Void

    var body: some View {
        HStack(spacing: 6) {
            if let date = FieldDates.date(from: value) {
                DatePicker(
                    label,
                    selection: Binding(
                        get: { date },
                        set: { onCommit(FieldDates.string(from: $0)) }
                    ),
                    displayedComponents: .date
                )
                .datePickerStyle(.compact)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                Button {
                    onCommit(nil)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Palette.textTertiary)
                .help("Clear Date")
                .accessibilityLabel("Clear Date")
            } else {
                Button {
                    onCommit(FieldDates.string(from: .now))
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "calendar")
                            .font(.system(size: 11, weight: .medium))
                        Text("Set date")
                    }
                    .foregroundStyle(Palette.textTertiary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Set \(label)"))
            }
        }
    }
}

struct URLValueField: View {
    let label: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            ValueField(label: label, text: $text)
            if let url = WebLink.url(from: text) {
                Link(destination: url) {
                    Image(systemName: "arrow.up.right.square")
                }
                .help("Open Link")
                .accessibilityLabel("Open Link")
            }
        }
    }
}
