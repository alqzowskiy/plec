import PluraCore
import SwiftUI

nonisolated enum BundledChangelog {
    static func resourceName(forLanguage language: String?) -> String {
        language?.hasPrefix("ru") == true ? "CHANGELOG.ru" : "CHANGELOG"
    }

    static func releases(
        language: String? = Bundle.main.preferredLocalizations.first
    ) -> [ChangelogRelease] {
        let name = resourceName(forLanguage: language)
        guard let file = Bundle.main.url(forResource: name, withExtension: "md"),
            let text = try? String(contentsOf: file, encoding: .utf8)
        else {
            return []
        }
        return releasedChangelog(text: text)
    }
}

struct WhatsNewView: View {
    @State private var releases: [ChangelogRelease] = []
    @State private var hasLoaded = false

    var body: some View {
        Group {
            if hasLoaded, releases.isEmpty {
                EmptyStateView(
                    symbol: "sparkles",
                    title: String(localized: "No release notes yet"),
                    message: String(localized: "Changes are listed here once a version has been released.")
                )
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        ForEach(releases, id: \.version) { release in
                            VStack(alignment: .leading, spacing: 12) {
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    Text("Version \(release.version)")
                                        .font(.title2.weight(.bold))
                                    if release.version == coreVersion() {
                                        Chip(
                                            text: String(localized: "Installed"),
                                            tint: .accentColor,
                                            isSelected: true
                                        )
                                    }
                                    Spacer()
                                    if let date = release.date {
                                        Text(verbatim: date)
                                            .font(.callout)
                                            .foregroundStyle(.tertiary)
                                            .monospacedDigit()
                                    }
                                }
                                ReleaseNotesView(sections: release.sections)
                            }
                            if release.version != releases.last?.version {
                                Divider()
                            }
                        }
                    }
                    .padding(28)
                }
            }
        }
        .frame(minWidth: 480, idealWidth: 540, minHeight: 420, idealHeight: 560)
        .background(.background)
        .task {
            releases = BundledChangelog.releases()
            hasLoaded = true
        }
    }
}
