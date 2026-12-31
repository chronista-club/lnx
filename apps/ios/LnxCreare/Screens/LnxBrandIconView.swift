import SwiftUI

/// Lnx Create ブランドマーク（透過ロックアップ用ベクター描画）。
/// AppIcon と同じローズリング＋非対称 5 本シグナルバーを座布団なしで描く。
struct LnxBrandIconView: View {
    var size: CGFloat = 64

    private static let bars: [(heightRatio: CGFloat, yOffsetRatio: CGFloat)] = [
        (0.23, 0.02),
        (0.41, 0.01),
        (0.53, 0.00),
        (0.36, 0.02),
        (0.47, 0.00),
    ]

    var body: some View {
        let ringWidth = max(2.0, size * 0.072)
        let barWidth = max(2.2, size * 0.074)
        let spacing = size * 0.052
        let blush = Color(red: 0.988, green: 0.922, blue: 0.949)

        ZStack {
            Circle()
                .strokeBorder(Color.accentColor, lineWidth: ringWidth)

            HStack(alignment: .center, spacing: spacing) {
                ForEach(Array(Self.bars.enumerated()), id: \.offset) { _, bar in
                    Capsule(style: .continuous)
                        .fill(blush)
                        .frame(width: barWidth, height: size * bar.heightRatio)
                        .offset(y: size * bar.yOffsetRatio)
                }
            }
        }
        .frame(width: size, height: size)
        .fixedSize()
        .accessibilityHidden(true)
    }
}
