import CouchlightCore
import SwiftUI

/// Small labels such as "4K" and "HDR".
struct QualityBadges: View {
    let quality: VideoQuality?

    var body: some View {
        HStack(spacing: 4) {
            ForEach(quality?.badges ?? [], id: \.self) { badge in
                Text(badge)
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .foregroundStyle(.white)
                    .background(.black.opacity(0.7), in: .rect(cornerRadius: 4))
            }
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}
