#if os(macOS)
import AppKit
#endif
import SwiftUI

func gearPhaseColor(_ tone: GearPhaseTone) -> Color {
    switch tone {
    case .active: return .green
    case .waiting: return .yellow
    case .releasing: return .orange
    case .error: return .red
    case .off: return Color.secondary.opacity(0.5)
    }
}

struct GearAppLabel: View {
    var name: String

    var body: some View {
        HStack(spacing: 5) {
            #if os(macOS)
            if let icon = AppIcons.shared.icon(for: name),
               !["なし", "—", "この画面", "？"].contains(name)
            {
                Image(nsImage: icon).resizable().frame(width: 15, height: 15)
            }
            #endif
            Text(name)
                .lineLimit(1)
        }
    }
}
