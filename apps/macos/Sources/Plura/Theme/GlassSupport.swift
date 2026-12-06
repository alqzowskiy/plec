import SwiftUI

nonisolated enum GlassSupport {
    static let plainMaterialsVariable = "PLURA_PLAIN_MATERIALS"

    static var usesLiquidGlass: Bool {
        guard ProcessInfo.processInfo.environment[plainMaterialsVariable] != "1" else {
            return false
        }
        if #available(macOS 26.0, *) {
            return true
        }
        return false
    }
}

enum GlassBackdrop {
    case window
    case desktop
}

extension View {
    @ViewBuilder
    func glassSurface<S: Shape>(
        in shape: S,
        tint: Color? = nil,
        isInteractive: Bool = false,
        over backdrop: GlassBackdrop = .window
    ) -> some View {
        if #available(macOS 26.0, *), GlassSupport.usesLiquidGlass {
            glassEffect(Self.glass(tint: tint, isInteractive: isInteractive), in: shape)
        } else {
            background {
                ZStack {
                    switch backdrop {
                    case .window:
                        shape.fill(Palette.raised.opacity(0.93))
                    case .desktop:
                        shape.fill(.regularMaterial)
                    }
                    shape.stroke(Palette.lineStrong, lineWidth: 1)
                }
            }
        }
    }

    @available(macOS 26.0, *)
    private static func glass(tint: Color?, isInteractive: Bool) -> Glass {
        var glass = Glass.regular
        if let tint {
            glass = glass.tint(tint)
        }
        if isInteractive {
            glass = glass.interactive()
        }
        return glass
    }
}
