import SwiftUI

/// Compact Now Playing: the artwork in the slot left of the notch, a still glyph in the slot on the
/// right. Nothing here moves or ticks (spec: nothing animates in compact), and it redraws only when
/// the title, the art or the play state changes (`CompactTrack` leaves the position out). On a pill (no notch) the title fills the middle.
struct NowPlayingCompactView: View {
    static let artSide: CGFloat = 22
    static let artRadius: CGFloat = 5

    let track: CompactTrack
    let layout: IslandLayout

    var body: some View {
        let side = IslandLayout.compactSide
        HStack(spacing: 0) {
            ArtworkView(image: track.artwork, side: Self.artSide, radius: Self.artRadius)
                .frame(width: side, height: layout.base.height)
            middle
                .frame(width: layout.base.width, height: layout.base.height)
            Image(systemName: "waveform")   // SF Symbols 1 (macOS 11): no macOS 13 fallback needed
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white.opacity(track.isPlaying ? 0.85 : 0.4))
                .frame(width: side, height: layout.base.height)
                .accessibilityLabel(track.isPlaying ? "Playing" : "Paused")
        }
        .frame(width: layout.size(for: .compact).width, height: layout.base.height)
    }

    @ViewBuilder private var middle: some View {
        if layout.isPill {
            Text(track.title)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.white.opacity(0.85))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 6)
        } else {
            Color.clear   // the notch itself
        }
    }
}

/// The album art, or a quiet note symbol when there's none (the Spotify and Music fallback has no
/// art). Corners are rounded; the image is already scaled down by `ArtworkCache`.
struct ArtworkView: View {
    let image: NSImage?
    let side: CGFloat
    let radius: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Color.white.opacity(0.12)
                    Image(systemName: "music.note")
                        .font(.system(size: side * 0.45, weight: .semibold))
                        .foregroundColor(.white.opacity(0.55))
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .accessibilityLabel("Artwork")
    }
}
