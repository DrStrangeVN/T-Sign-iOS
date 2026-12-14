// language: Swift, file: TSignTheme.swift, target: iOS 17+ / Swift 5.9
// Borderless Porcelain & Midnight Standard + Single System Pillar Accent (#06B6D4)

import SwiftUI

public enum TAppIOSThemeStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case light
    case midnight
    case oled
    case system

    public var id: String { rawValue }

    public func shortTitle(_ lang: AppLanguage) -> String {
        switch (self, lang) {
        case (.light, .vi): return "Sáng"
        case (.light, .en): return "Light"
        case (.midnight, .vi): return "Tối"
        case (.midnight, .en): return "Midnight"
        case (.oled, .vi): return "Đen"
        case (.oled, .en): return "OLED"
        case (.system, .vi): return "Hệ thống"
        case (.system, .en): return "Auto"
        }
    }

    public var iconName: String {
        switch self {
        case .light: return "sun.max.fill"
        case .midnight: return "moon.stars.fill"
        case .oled: return "moon.fill"
        case .system: return "iphone"
        }
    }

    public var preferredColorScheme: ColorScheme? {
        switch self {
        case .light: return .light
        case .midnight, .oled: return .dark
        case .system: return nil
        }
    }
}

public enum AppLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case vi
    case en

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .vi: return "Tiếng Việt"
        case .en: return "English"
        }
    }
}

public struct TAppIOSPalette: Sendable, Equatable {
    public let style: TAppIOSThemeStyle
    public let isDark: Bool
    public let reduceTransparency: Bool

    public let canvas: Color
    public let card: Color
    public let cardSecondary: Color
    public let selected: Color
    public let divider: Color
    public let primaryText: Color
    public let secondaryText: Color
    public let accent: Color
    public let chevronBg: Color
    public let chevronFg: Color
    public let editPillBg: Color

    public let success: Color = Color(tAppHex: 0x2FD16B)
    public let warning: Color = Color(tAppHex: 0xF59E0B)
    public let danger: Color = Color(tAppHex: 0xF15123)

    public init(
        style: TAppIOSThemeStyle,
        colorScheme: ColorScheme,
        reduceTransparency: Bool = false
    ) {
        self.style = style
        self.reduceTransparency = reduceTransparency

        let resolved: Variant = {
            switch style {
            case .light: return .light
            case .midnight: return .midnight
            case .oled: return .oled
            case .system: return colorScheme == .dark ? .midnight : .light
            }
        }()

        // Single T-App System Pillar Accent: Signal Cyan (#0891B2 Light / #06B6D4 Dark)
        let accentLight = Color(tAppHex: 0x0891B2)
        let accentDark = Color(tAppHex: 0x06B6D4)

        switch resolved {
        case .light:
            self.isDark = false
            self.canvas = Color(tAppHex: 0xF2F2F7)
            self.card = Color(tAppHex: 0xFFFFFF)
            self.cardSecondary = Color(tAppHex: 0xE9E9F0)
            self.selected = Color(tAppHex: 0xE0F7FA)
            self.divider = Color(tAppHex: 0x0F172A, alpha: 0.08)
            self.primaryText = Color(tAppHex: 0x111827)
            self.secondaryText = Color(tAppHex: 0x6B7280)
            self.accent = accentLight
            self.chevronBg = Color(tAppHex: 0xECEFF6)
            self.chevronFg = Color(tAppHex: 0x64748B)
            self.editPillBg = Color(tAppHex: 0xE6F7FA)

        case .midnight:
            self.isDark = true
            self.canvas = Color(tAppHex: 0x0E1017)
            self.card = Color(tAppHex: 0x191C26)
            self.cardSecondary = Color(tAppHex: 0x242836)
            self.selected = Color(tAppHex: 0x1A3340)
            self.divider = Color.white.opacity(0.07)
            self.primaryText = Color(tAppHex: 0xFFFFFF)
            self.secondaryText = Color(tAppHex: 0x949AB3)
            self.accent = accentDark
            self.chevronBg = Color(tAppHex: 0x2B2C3F)
            self.chevronFg = Color(tAppHex: 0x7A8099)
            self.editPillBg = Color(tAppHex: 0x19303C)

        case .oled:
            self.isDark = true
            self.canvas = Color(tAppHex: 0x000000)
            self.card = Color(tAppHex: 0x151519)
            self.cardSecondary = Color(tAppHex: 0x222228)
            self.selected = Color(tAppHex: 0x162C36)
            self.divider = Color.white.opacity(0.08)
            self.primaryText = Color(tAppHex: 0xFFFFFF)
            self.secondaryText = Color(tAppHex: 0x8E8E98)
            self.accent = accentDark
            self.chevronBg = Color(tAppHex: 0x25252C)
            self.chevronFg = Color(tAppHex: 0x8E8E98)
            self.editPillBg = Color(tAppHex: 0x152B33)
        }
    }

    public var cardShadow: Color {
        isDark ? .clear : Color(tAppHex: 0x0F172A, alpha: 0.032)
    }

    public var controlShadow: Color {
        isDark ? Color.black.opacity(0.24) : Color(tAppHex: 0x0F172A, alpha: 0.06)
    }

    private enum Variant { case light, midnight, oled }
}

private struct TAppIOSPaletteKey: EnvironmentKey {
    static let defaultValue = TAppIOSPalette(style: .system, colorScheme: .light)
}

public extension EnvironmentValues {
    var tAppIOSPalette: TAppIOSPalette {
        get { self[TAppIOSPaletteKey.self] }
        set { self[TAppIOSPaletteKey.self] = newValue }
    }
}

public extension Color {
    init(tAppHex hex: UInt32, alpha: Double = 1.0) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0,
            opacity: alpha
        )
    }
}

public extension View {
    func tAppBorderlessCard(
        palette: TAppIOSPalette,
        cornerRadius: CGFloat = 18,
        fill: Color? = nil
    ) -> some View {
        self
            .background(fill ?? palette.card)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .shadow(
                color: palette.cardShadow,
                radius: palette.isDark ? 0 : 10,
                y: palette.isDark ? 0 : 3
            )
    }
}

public struct TAppIOSCircleToolbarButton: View {
    public let systemName: String
    public let palette: TAppIOSPalette
    public var size: CGFloat = 36
    public var tint: Color? = nil

    public init(systemName: String, palette: TAppIOSPalette, size: CGFloat = 36, tint: Color? = nil) {
        self.systemName = systemName
        self.palette = palette
        self.size = size
        self.tint = tint
    }

    public var body: some View {
        ZStack {
            Circle().fill(palette.card)
            Image(systemName: systemName)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(tint ?? palette.primaryText)
        }
        .frame(width: size, height: size)
        .shadow(color: palette.controlShadow, radius: 8, y: 2)
    }
}

public struct TAppIOSChevronCircle: View {
    public let palette: TAppIOSPalette
    public var rotated: Bool = false
    public var size: CGFloat = 22

    public init(palette: TAppIOSPalette, rotated: Bool = false, size: CGFloat = 22) {
        self.palette = palette
        self.rotated = rotated
        self.size = size
    }

    public var body: some View {
        ZStack {
            Circle().fill(palette.chevronBg)
            Image(systemName: "chevron.right")
                .font(.system(size: size * 0.44, weight: .bold))
                .foregroundStyle(palette.chevronFg)
                .rotationEffect(.degrees(rotated ? 90 : 0))
                .animation(.spring(response: 0.24, dampingFraction: 0.84), value: rotated)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

public struct TAppIOSStatusDot: View {
    public let active: Bool
    public var size: CGFloat = 9

    public init(active: Bool, size: CGFloat = 9) {
        self.active = active
        self.size = size
    }

    public var body: some View {
        Circle()
            .fill(active ? Color(tAppHex: 0x2FD16B) : Color(tAppHex: 0xCBD1DC).opacity(0.65))
            .frame(width: size, height: size)
    }
}

public struct TAppIOSIconTile: View {
    public let systemName: String
    public let color: Color
    public var size: CGFloat = 30
    public var cornerRadius: CGFloat = 8

    public init(systemName: String, color: Color, size: CGFloat = 28, cornerRadius: CGFloat = 7) {
        self.systemName = systemName
        self.color = color
        self.size = size
        self.cornerRadius = cornerRadius
    }

    public var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(color)
            Image(systemName: systemName)
                .font(.system(size: size * 0.50, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

public struct TAppIOSGroupedSection<Content: View>: View {
    public let title: String
    public let subtitle: String?
    public let palette: TAppIOSPalette
    public let toggle: Binding<Bool>?
    private let content: Content

    public init(
        title: String,
        subtitle: String? = nil,
        palette: TAppIOSPalette,
        toggle: Binding<Bool>? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.palette = palette
        self.toggle = toggle
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .center, spacing: 12) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if let toggle {
                        Toggle("", isOn: toggle)
                            .labelsHidden()
                            .tint(palette.accent)
                    }
                }
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 12)

            VStack(spacing: 0) {
                content
            }
            .tAppBorderlessCard(palette: palette, cornerRadius: 16)
        }
    }
}

public struct TAppIOSSettingsRow<Trailing: View>: View {
    public let icon: String
    public let iconColor: Color
    public let title: String
    public let subtitle: String?
    public let palette: TAppIOSPalette
    public let showDivider: Bool
    private let trailing: Trailing

    public init(
        icon: String,
        iconColor: Color,
        title: String,
        subtitle: String? = nil,
        palette: TAppIOSPalette,
        showDivider: Bool = true,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.icon = icon
        self.iconColor = iconColor
        self.title = title
        self.subtitle = subtitle
        self.palette = palette
        self.showDivider = showDivider
        self.trailing = trailing()
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                TAppIOSIconTile(systemName: icon, color: iconColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 15.5, weight: .medium))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(2)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                trailing
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())

            if showDivider {
                Rectangle()
                    .fill(palette.divider)
                    .frame(height: 0.5)
                    .padding(.leading, 54)
            }
        }
    }
}

public extension TAppIOSSettingsRow where Trailing == TAppIOSChevronCircle {
    init(
        icon: String,
        iconColor: Color,
        title: String,
        subtitle: String? = nil,
        palette: TAppIOSPalette,
        showDivider: Bool = true
    ) {
        self.init(
            icon: icon,
            iconColor: iconColor,
            title: title,
            subtitle: subtitle,
            palette: palette,
            showDivider: showDivider
        ) {
            TAppIOSChevronCircle(palette: palette)
        }
    }
}

public struct TAppIOSBentoShortcutCard<Glyph: View>: View {
    public let title: String
    public let subtitle: String?
    public let statusActive: Bool?
    public let palette: TAppIOSPalette
    private let glyph: Glyph

    public init(
        title: String,
        subtitle: String? = nil,
        statusActive: Bool? = nil,
        palette: TAppIOSPalette,
        @ViewBuilder glyph: () -> Glyph
    ) {
        self.title = title
        self.subtitle = subtitle
        self.statusActive = statusActive
        self.palette = palette
        self.glyph = glyph()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 12.5, weight: .regular).monospacedDigit())
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 4)
                if let active = statusActive {
                    TAppIOSStatusDot(active: active, size: 9)
                        .padding(.top, 4)
                }
            }

            Spacer(minLength: 8)

            HStack(alignment: .bottom) {
                TAppIOSChevronCircle(palette: palette, size: 22)
                Spacer(minLength: 4)
                glyph
                    .frame(width: 34, height: 34)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
        .tAppBorderlessCard(palette: palette, cornerRadius: 18)
    }
}

public struct TAppIOSThemeQuickStrip: View {
    @Binding public var selection: TAppIOSThemeStyle
    public let language: AppLanguage
    public let palette: TAppIOSPalette

    public init(selection: Binding<TAppIOSThemeStyle>, language: AppLanguage, palette: TAppIOSPalette) {
        self._selection = selection
        self.language = language
        self.palette = palette
    }

    public var body: some View {
        HStack(spacing: 5) {
            ForEach(TAppIOSThemeStyle.allCases) { style in
                let active = selection == style
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                        selection = style
                    }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: style.iconName)
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(style.shortTitle(language))
                            .font(.system(size: 11, weight: active ? .bold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .foregroundStyle(active ? .white : palette.secondaryText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(active ? palette.accent : palette.cardSecondary)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .tAppBorderlessCard(palette: palette, cornerRadius: 16)
    }
}

public struct TAppIOSBottomGlassSearchBar: View {
    @Binding public var text: String
    public var placeholder: String
    public let palette: TAppIOSPalette

    public init(text: Binding<String>, placeholder: String, palette: TAppIOSPalette) {
        self._text = text
        self.placeholder = placeholder
        self.palette = palette
    }

    public var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(palette.primaryText)

            TextField(placeholder, text: $text)
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(palette.primaryText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(palette.secondaryText)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 46)
        .background {
            Capsule()
                .fill(palette.card)
        }
        .shadow(
            color: palette.isDark ? Color.black.opacity(0.38) : Color(tAppHex: 0x0F172A, alpha: 0.10),
            radius: 14,
            y: 4
        )
    }
}

/// Bottom floating search wrapper with smooth canvas scrim to prevent scrolled rows from bleeding behind the search bar or tab bar.
public struct TAppIOSFloatingSearchContainer: View {
    @Binding public var text: String
    public var placeholder: String
    public let palette: TAppIOSPalette

    public init(text: Binding<String>, placeholder: String, palette: TAppIOSPalette) {
        self._text = text
        self.placeholder = placeholder
        self.palette = palette
    }

    public var body: some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [palette.canvas.opacity(0.0), palette.canvas.opacity(0.92), palette.canvas],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 18)
            .allowsHitTesting(false)

            TAppIOSBottomGlassSearchBar(text: $text, placeholder: placeholder, palette: palette)
                .padding(.horizontal, 18)
                .padding(.bottom, 10)
                .background(palette.canvas.opacity(0.96))
        }
    }
}

/// Solid Filled Vector Glyph Tile for Bento Cards (never thin hollow wireframe)
public struct BentoSolidVectorGlyph: View {
    public let systemName: String
    public let topColor: Color
    public let bottomColor: Color

    public init(systemName: String, topColor: Color, bottomColor: Color) {
        self.systemName = systemName
        self.topColor = topColor
        self.bottomColor = bottomColor
    }

    public var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [topColor, bottomColor],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white)
        }
        .frame(width: 34, height: 34)
    }
}

public enum L10n {
    public static func t(_ vi: String, _ en: String, lang: AppLanguage) -> String {
        lang == .vi ? vi : en
    }
}
