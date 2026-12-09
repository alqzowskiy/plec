import SwiftUI

nonisolated enum MemberColor {
    static let palette = [
        "#5B8DEF", "#4FB286", "#E0A84F", "#9B7BEA", "#E07A8F", "#4BB3C2", "#D98A4E", "#8C9BB5",
    ]

    static func hex(for userID: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in userID.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return palette[Int(hash % UInt64(palette.count))]
    }

    static func components(of hex: String) -> (red: Double, green: Double, blue: Double)? {
        let digits = hex.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "#", with: "")
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else {
            return nil
        }
        return (
            Double((value >> 16) & 0xFF) / 255,
            Double((value >> 8) & 0xFF) / 255,
            Double(value & 0xFF) / 255
        )
    }

    static func color(hex: String?, userID: String) -> Color {
        let parsed = hex.flatMap(components(of:)) ?? components(of: Self.hex(for: userID))
        guard let parsed else {
            return .gray
        }
        return Color(.sRGB, red: parsed.red, green: parsed.green, blue: parsed.blue)
    }

    static func initials(of name: String) -> String {
        let words = name.split(whereSeparator: { $0.isWhitespace || $0 == "." || $0 == "@" })
        let letters = words.prefix(2).compactMap(\.first).map { String($0).uppercased() }
        return letters.isEmpty ? "?" : letters.joined()
    }
}

struct MemberAvatar: View {
    let name: String
    let color: Color
    var size: CGFloat = 24
    var isDimmed = false

    var body: some View {
        Text(verbatim: MemberColor.initials(of: name))
            .font(.system(size: size * 0.4, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color, in: Circle())
            .opacity(isDimmed ? 0.4 : 1)
            .accessibilityLabel(Text(verbatim: name))
    }
}
