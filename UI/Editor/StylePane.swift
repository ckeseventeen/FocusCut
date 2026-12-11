import SwiftUI

/// 样式面板（ui.md §1「剪辑台」右栏）。
///
/// 改动实时反映到预览：壁纸、内边距、圆角、人像模式、套壳开关。
/// 排布方向由 `DesignTokens.styleAxis` 决定：方案 A / B 竖排，方案 C 横排。
struct StylePane: View {

    @Environment(\.designTokens) private var tokens
    @State private var model: EditorModel
    private let onExport: () -> Void

    init(model: EditorModel, onExport: @escaping () -> Void) {
        _model = State(initialValue: model)
        self.onExport = onExport
    }

    var body: some View {
        VStack(alignment: .leading, spacing: tokens.spacing.m) {
            SectionLabel(text: "样式")

            switch tokens.styleAxis {
            case .vertical:
                VStack(alignment: .leading, spacing: tokens.spacing.m) {
                    wallpaperGroup
                    geometryGroup
                    portraitGroup
                }
            case .horizontal:
                HStack(alignment: .top, spacing: tokens.spacing.l) {
                    wallpaperGroup
                    geometryGroup
                    portraitGroup
                }
            }

            Spacer(minLength: 0)

            PrimaryButton(title: "导出", systemImage: "square.and.arrow.up", action: onExport)
        }
        .padding(tokens.spacing.panelPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(tokens.palette.cardBackground)
    }

    // MARK: - 分组

    private var wallpaperGroup: some View {
        VStack(alignment: .leading, spacing: tokens.spacing.xs) {
            SectionLabel(text: "壁纸")
            HStack(spacing: tokens.spacing.xs) {
                ForEach(WallpaperOption.allCases) { option in
                    Button {
                        self.model.updateStyle { style in style.wallpaper = option.rawValue }
                    } label: {
                        WallpaperView(name: option.rawValue)
                            .frame(width: tokens.spacing.xl, height: tokens.spacing.l)
                            .clipShape(RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous)
                                    .stroke(
                                        self.model.style.wallpaper == option.rawValue
                                            ? tokens.palette.accent : tokens.palette.border,
                                        lineWidth: self.model.style.wallpaper == option.rawValue ? 2 : 1
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                    .help(option.title)
                }
            }
        }
    }

    private var geometryGroup: some View {
        VStack(alignment: .leading, spacing: tokens.spacing.xs) {
            sliderRow(
                title: "内边距",
                valueText: "\(self.model.style.paddingPx)px",
                value: Binding(
                    get: { Double(self.model.style.paddingPx) },
                    set: { newValue in self.model.updateStyle { style in style.paddingPx = Int(newValue) } }
                ),
                range: 0...120
            )
            sliderRow(
                title: "圆角",
                valueText: "\(self.model.style.cornerRadiusPx)px",
                value: Binding(
                    get: { Double(self.model.style.cornerRadiusPx) },
                    set: { newValue in self.model.updateStyle { style in style.cornerRadiusPx = Int(newValue) } }
                ),
                range: 0...40
            )
        }
    }

    private var portraitGroup: some View {
        VStack(alignment: .leading, spacing: tokens.spacing.xs) {
            SectionLabel(text: "人像")
            HStack(spacing: tokens.spacing.xxs) {
                ForEach(PortraitModeOption.allCases) { option in
                    Button {
                        self.model.updateStyle { style in style.portraitMode = option.rawValue }
                    } label: {
                        Text(option.title)
                            .font(.system(size: tokens.type.caption))
                            .foregroundStyle(
                                self.model.style.portraitMode == option.rawValue
                                    ? tokens.palette.onAccent : tokens.palette.textPrimary
                            )
                            .padding(.horizontal, tokens.spacing.xs)
                            .padding(.vertical, tokens.spacing.xxs)
                            .background(
                                self.model.style.portraitMode == option.rawValue
                                    ? tokens.palette.accent : tokens.palette.textWeak.opacity(0.12)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }

            SwitchControl(
                title: "iOS 套壳",
                isOn: Binding(
                    get: { self.model.style.iosBezelEnabled },
                    set: { newValue in self.model.updateStyle { style in style.iosBezelEnabled = newValue } }
                )
            )
        }
    }

    private func sliderRow(
        title: String, valueText: String, value: Binding<Double>, range: ClosedRange<Double>
    ) -> some View {
        VStack(alignment: .leading, spacing: tokens.spacing.xxs) {
            HStack {
                Text(title)
                    .font(.system(size: tokens.type.caption))
                    .foregroundStyle(tokens.palette.textSecondary)
                Spacer(minLength: 0)
                Text(valueText)
                    .font(.system(size: tokens.type.caption, design: .monospaced))
                    .foregroundStyle(tokens.palette.textSecondary)
            }
            Slider(value: value, in: range, step: 4)
                .controlSize(.small)
                .tint(tokens.palette.accent)
        }
    }
}
