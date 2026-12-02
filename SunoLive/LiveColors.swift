import SwiftUI

/// The first rows of Live's clip/track colour palette, so the app shows each track in the colour it
/// will have in Live.
enum LiveColors {
    private static let palette: [UInt32] = [
        0xFF94A6, 0xFFA529, 0xCC9927, 0xF7F47C, 0xBFFB00, 0x1AFF2F, 0x25FFA8, 0x5CFFE8, 0x8BC5FF, 0x5480E4,
        0x92A7FF, 0xD86CE4, 0xE553A0, 0xFFFFFF, 0xFF3636, 0xF66C03, 0x99724B, 0xFFF034, 0x87FF67, 0x3DC300,
        0x00BFAF, 0x19E9FF, 0x10A4EE, 0x007DC0, 0x886CE4, 0xB677C6, 0xFF39D4, 0xD0D0D0,
    ]

    static func color(_ index: Int) -> Color {
        guard palette.indices.contains(index) else { return .gray }
        let hex = palette[index]
        return Color(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// A small rounded swatch in a track's Live colour.
struct ColorSwatch: View {
    let index: Int

    var body: some View {
        RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(LiveColors.color(index))
            .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(.black.opacity(0.15)))
            .frame(width: 12, height: 12)
    }
}
