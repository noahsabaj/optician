import SwiftUI

/// A test picture small enough to read at a glance. When the signal's range is not the one the monitor expects,
/// everything below 16 turns black and everything above 235 white, so three or four squares of a strip vanish. When
/// color detail is lost, the letters' edges smear, which pure colors show best.
struct EyeChart: View {
    private static let letters: [(letter: String, ink: Color, paper: Color)] = [
        ("E", red, blue), ("F", blue, red), ("P", red, .black), ("T", blue, .black),
        ("O", green, red), ("Z", red, green), ("L", .black, red), ("D", .black, blue)
    ]
    private static let red = Color(.sRGB, red: 1, green: 0, blue: 0)
    private static let green = Color(.sRGB, red: 0, green: 1, blue: 0)
    private static let blue = Color(.sRGB, red: 0, green: 0, blue: 1)

    var body: some View {
        VStack(spacing: 6) {
            strip(paper: 0) { 6 + $0 * 4 }
            strip(paper: 255) { 249 - $0 * 4 }
            HStack(spacing: 0) {
                ForEach(Self.letters.indices, id: \.self) { index in
                    let item = Self.letters[index]
                    Text(verbatim: item.letter)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(item.ink)
                        .frame(maxWidth: .infinity, minHeight: 22)
                        .background(item.paper)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            Text("Nearly all the squares should be visible, and the letters should have clean edges.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Eye Chart"))
    }

    /// Eight squares, each a little further from the paper's black or white.
    private func strip(paper: Int, _ level: @escaping (Int) -> Int) -> some View {
        HStack(spacing: 8) {
            ForEach(0..<8, id: \.self) { index in
                Color(.sRGB, white: Double(level(index)) / 255).frame(maxWidth: .infinity, minHeight: 14)
            }
        }
        .padding(5)
        .background(Color(.sRGB, white: Double(paper) / 255))
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}
