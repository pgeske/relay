import SwiftUI

/// Relay's Settings window (⌘,): color themes with live swatch previews and text size controls.
struct SettingsView: View {
    private let themeStore = ThemeStore.shared
    private let zoom = Zoom.shared

    var body: some View {
        let active = themeStore.current
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 11) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Theme")
                            .font(.headline)
                        Spacer()
                        Text(active.title)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    ForEach(ThemeGroup.allCases) { group in
                        ThemeGroupSection(group: group, selected: active) { chosen in
                            themeStore.current = chosen
                        }
                    }
                }

                Divider()
                    .opacity(0.6)

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Text Size")
                            .font(.headline)
                        Text("Also controlled with ⌘−, ⌘0, and ⌘+")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    HStack(spacing: 6) {
                        Button { zoom.zoomOut() } label: {
                            Image(systemName: "minus")
                                .frame(width: 14, height: 14)
                        }
                        .disabled(!zoom.canZoomOut)
                        .help("Zoom Out (⌘−)")

                        Text("\(Int((zoom.scale * 100).rounded()))%")
                            .font(.body.monospacedDigit())
                            .frame(minWidth: 44, alignment: .center)

                        Button { zoom.zoomIn() } label: {
                            Image(systemName: "plus")
                                .frame(width: 14, height: 14)
                        }
                        .disabled(!zoom.canZoomIn)
                        .help("Zoom In (⌘+)")

                        Button("Reset") { zoom.reset() }
                            .disabled(zoom.scale == 1)
                            .help("Actual Size (⌘0)")
                    }
                    .controlSize(.regular)
                }
            }
            .padding(18)
        }
        .background(active.isCustom ? active.canvasBackground : .clear, ignoresSafeAreaEdges: .all)
        .frame(width: 580, height: 670)
    }
}

private struct ThemeGroupSection: View {
    let group: ThemeGroup
    let selected: AppTheme
    let onSelect: (AppTheme) -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(group.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .kerning(0.5)

            LazyVGrid(columns: columns, alignment: .leading, spacing: 9) {
                ForEach(AppTheme.themes(in: group)) { theme in
                    ThemeTile(theme: theme, selected: theme == selected) {
                        onSelect(theme)
                    }
                }
            }
        }
    }
}

/// Clickable mini-board preview of one color theme.
private struct ThemeTile: View {
    let theme: AppTheme
    let selected: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        let active = ThemeStore.shared.current
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                ThemeSwatch(theme: theme)
                HStack(spacing: 5) {
                    Text(theme.shortTitle)
                        .font(.callout.weight(selected ? .semibold : .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 2)
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(active.accent)
                    }
                }
            }
            .padding(7)
            .background(active.cardBackground, in: .rect(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        selected ? active.accent : (hovering ? active.cardHoverBorder : active.cardBorder),
                        lineWidth: selected ? 2 : 1
                    )
            }
            .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(theme.title)
        .accessibilityLabel(theme.title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// Miniature sidebar + board + accent-dots preview for a theme tile.
private struct ThemeSwatch: View {
    let theme: AppTheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Group {
            if let palette = theme.palette {
                palettePreview(palette)
            } else {
                systemPreview
            }
        }
        .frame(height: 46)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(theme.palette.map { Color(hex: $0.border) } ?? Color.primary.opacity(0.14), lineWidth: 1)
        }
    }

    private func palettePreview(_ p: ThemePalette) -> some View {
        HStack(spacing: 0) {
            // Mini sidebar
            VStack(alignment: .leading, spacing: 4) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color(hex: p.accent))
                    .frame(width: 14, height: 3.5)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color(hex: p.mutedText).opacity(0.65))
                    .frame(width: 12, height: 3)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color(hex: p.mutedText).opacity(0.45))
                    .frame(width: 16, height: 3)
                Spacer(minLength: 0)
            }
            .padding(6)
            .frame(width: 28)
            .frame(maxHeight: .infinity)
            .background(Color(hex: p.sidebar))

            // Mini board canvas with a card and status dots
            VStack(alignment: .leading, spacing: 5) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(hex: p.text))
                    .frame(width: 42, height: 4)
                VStack(alignment: .leading, spacing: 4) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(Color(hex: p.subtext).opacity(0.85))
                        .frame(maxWidth: .infinity, maxHeight: 3)
                    HStack(spacing: 4) {
                        ForEach(Array([p.green, p.blue, p.orange, p.purple, p.red].enumerated()), id: \.offset) { _, hex in
                            Circle().fill(Color(hex: hex)).frame(width: 5, height: 5)
                        }
                        Spacer(minLength: 0)
                    }
                }
                .padding(5)
                .background(Color(hex: p.surface), in: .rect(cornerRadius: 4))
                .overlay {
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(Color(hex: p.border), lineWidth: 0.75)
                }
                Spacer(minLength: 0)
            }
            .padding(6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(hex: p.canvas))
        }
    }

    /// Split light/dark preview for System so it reads as automatic macOS appearance.
    private var systemPreview: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                RoundedRectangle(cornerRadius: 2).fill(Color(hex: 0x1D1D1F)).frame(width: 26, height: 4)
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(hex: 0xFFFFFF))
                    .overlay(alignment: .leading) {
                        HStack(spacing: 3) {
                            Circle().fill(Color(hex: 0x1A7F37)).frame(width: 5, height: 5)
                            Circle().fill(Color(hex: 0x0969DA)).frame(width: 5, height: 5)
                            Circle().fill(Color(hex: 0xBC4C00)).frame(width: 5, height: 5)
                        }
                        .padding(.leading, 5)
                    }
                    .frame(height: 18)
                Spacer(minLength: 0)
            }
            .padding(6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(hex: 0xECECEC))

            VStack(alignment: .leading, spacing: 5) {
                RoundedRectangle(cornerRadius: 2).fill(Color(hex: 0xF5F5F7)).frame(width: 26, height: 4)
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(hex: 0x2C2C2E))
                    .overlay(alignment: .leading) {
                        HStack(spacing: 3) {
                            Circle().fill(Color(hex: 0x3FB950)).frame(width: 5, height: 5)
                            Circle().fill(Color(hex: 0x58A6FF)).frame(width: 5, height: 5)
                            Circle().fill(Color(hex: 0xFF9F43)).frame(width: 5, height: 5)
                        }
                        .padding(.leading, 5)
                    }
                    .frame(height: 18)
                Spacer(minLength: 0)
            }
            .padding(6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(hex: 0x1E1E1E))
        }
    }
}
