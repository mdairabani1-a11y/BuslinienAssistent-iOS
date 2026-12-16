import SwiftUI

/// German Public Transit (ÖPNV) design tokens matching Android's `Color.kt` & `TransitComponents.kt`.
enum TransitColor {
    static let navy = Color(red: 0.043, green: 0.071, blue: 0.125)          // #0B1220
    static let surfaceDark = Color(red: 0.059, green: 0.098, blue: 0.169)   // #0F192B
    static let cardDark = Color(red: 0.075, green: 0.118, blue: 0.196)      // #131E32
    static let borderDark = Color(red: 0.137, green: 0.196, blue: 0.302)    // #23324D
    static let bgLight = Color(red: 0.957, green: 0.969, blue: 0.984)       // #F4F7FB
    static let cardLight = Color.white
    static let borderLight = Color(red: 0.863, green: 0.894, blue: 0.941)   // #DCE4F0

    static let blue = Color(red: 0.102, green: 0.400, blue: 0.910)          // #1A66E8
    static let blueLight = Color(red: 0.231, green: 0.510, blue: 0.965)     // #3B82F6
    static let haltestelleGreen = Color(red: 0.000, green: 0.478, blue: 0.302) // #007A4D
    static let haltestelleYellow = Color(red: 1.000, green: 0.831, blue: 0.000) // #FFD400
    static let emerald = Color(red: 0.063, green: 0.725, blue: 0.506)       // #10B981
    static let amber = Color(red: 0.961, green: 0.620, blue: 0.043)         // #F59E0B
    static let red = Color(red: 0.937, green: 0.267, blue: 0.267)           // #EF4444
}

/// Authentic German `H` Haltestelle sign (yellow disk, dark green ring & bold H).
struct HaltestelleBadge: View {
    var size: CGFloat = 24

    var body: some View {
        ZStack {
            Circle()
                .fill(TransitColor.haltestelleYellow)
            Circle()
                .strokeBorder(TransitColor.haltestelleGreen, lineWidth: max(2, size * 0.13))
            Text("H")
                .font(.system(size: size * 0.54, weight: .black, design: .rounded))
                .foregroundStyle(TransitColor.haltestelleGreen)
        }
        .frame(width: size, height: size)
    }
}

/// German bus line plate pill with bold tabular numerals.
struct TransitLineBadge: View {
    let lineNumber: String
    var accentColor: Color = TransitColor.blue
    var compact: Bool = false

    var body: some View {
        Text(lineNumber)
            .font(.system(size: compact ? 12 : 14, weight: .black, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, compact ? 8 : 11)
            .padding(.vertical, compact ? 4 : 6)
            .background(
                RoundedRectangle(cornerRadius: compact ? 8 : 10, style: .continuous)
                    .fill(accentColor)
            )
    }
}

struct TransitStatusPill: View {
    let text: String
    let color: Color
    var icon: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .bold))
            }
            Text(text)
                .font(.system(size: 11.5, weight: .bold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
            Capsule()
                .fill(color.opacity(0.15))
                .overlay(Capsule().strokeBorder(color.opacity(0.35), lineWidth: 1))
        )
    }
}

struct TransitCard<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    var accentColor: Color? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 0) {
            if let accentColor {
                Rectangle()
                    .fill(accentColor)
                    .frame(width: 4)
            }
            VStack(alignment: .leading, spacing: 10) {
                content()
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(scheme == .dark ? TransitColor.cardDark : TransitColor.cardLight)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(scheme == .dark ? TransitColor.borderDark : TransitColor.borderLight, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(scheme == .dark ? 0.25 : 0.06), radius: 8, y: 3)
    }
}

struct TransitMetricTile: View {
    @Environment(\.colorScheme) private var scheme
    let label: String
    let value: String
    let icon: String
    var accentColor: Color = TransitColor.blue

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(accentColor)
            Text(value)
                .font(.system(size: 19, weight: .heavy, design: .rounded))
                .monospacedDigit()
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(scheme == .dark ? TransitColor.cardDark : TransitColor.cardLight)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(scheme == .dark ? TransitColor.borderDark : TransitColor.borderLight, lineWidth: 1)
        )
    }
}
