import SwiftUI

/// 右侧样式栏可视化组件：壁纸预览卡片网格、人像外形卡片、屏幕 6 位点定位器、大小快捷档位。
struct WallpaperSwatchGrid: View {

    @Environment(\.designTokens) private var tokens
    let currentWallpaper: String
    let isCustomWallpaper: Bool
    let onSelect: (String) -> Void
    let onImportCustom: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(WallpaperOption.allCases) { option in
                let selected = currentWallpaper == option.rawValue
                Button {
                    onSelect(option.rawValue)
                } label: {
                    VStack(spacing: 4) {
                        WallpaperView(name: option.rawValue)
                            .frame(height: 36)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .stroke(
                                        selected ? tokens.palette.accent : tokens.palette.border,
                                        lineWidth: selected ? 2.2 : 0.75
                                    )
                            )
                        Text(option.shortTitle)
                            .font(.system(size: 11, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? tokens.palette.accent : tokens.palette.textSecondary)
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
            }

            Button(action: onImportCustom) {
                VStack(spacing: 4) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(tokens.palette.controlBackground)
                        Image(systemName: isCustomWallpaper ? "checkmark.circle.fill" : "photo.badge.plus")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(isCustomWallpaper ? tokens.palette.accent : tokens.palette.textSecondary)
                    }
                    .frame(height: 36)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(
                                isCustomWallpaper ? tokens.palette.accent : tokens.palette.border,
                                lineWidth: isCustomWallpaper ? 2.2 : 0.75
                            )
                    )
                    Text(isCustomWallpaper ? "已自定义" : "选图片")
                        .font(.system(size: 11, weight: isCustomWallpaper ? .semibold : .regular))
                        .foregroundStyle(isCustomWallpaper ? tokens.palette.accent : tokens.palette.textSecondary)
                        .lineLimit(1)
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 2)
    }
}

struct PortraitShapePickerRow: View {

    @Environment(\.designTokens) private var tokens
    let selection: String
    let isDisabled: Bool
    let onSelect: (String) -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(PortraitShapeOption.allCases) { shape in
                let isSelected = selection == shape.rawValue
                Button {
                    onSelect(shape.rawValue)
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: shape.systemImage)
                            .font(.system(size: 16, weight: .semibold))
                        Text(shape.title)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .foregroundStyle(isSelected ? Color.white : tokens.palette.textPrimary)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isSelected ? tokens.palette.accent : tokens.palette.controlBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(isSelected ? tokens.palette.accent : tokens.palette.border, lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .disabled(isDisabled)
            }
        }
        .opacity(isDisabled ? 0.45 : 1)
    }
}

struct PortraitPositionMatrix: View {

    @Environment(\.designTokens) private var tokens
    let selection: String
    let isDisabled: Bool
    let onSelect: (String) -> Void

    private let rows: [[PortraitCornerOption]] = [
        [.topLeft, .topRight],
        [.centerLeft, .centerRight],
        [.bottomLeft, .bottomRight]
    ]

    var body: some View {
        VStack(spacing: 5) {
            ForEach(0..<rows.count, id: \.self) { rowIndex in
                HStack(spacing: 8) {
                    ForEach(rows[rowIndex]) { pos in
                        let isSelected = selection == pos.rawValue
                        Button {
                            onSelect(pos.rawValue)
                        } label: {
                            Text(pos.title)
                                .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .foregroundStyle(isSelected ? Color.white : tokens.palette.textPrimary)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(isSelected ? tokens.palette.accent : tokens.palette.controlBackground)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .stroke(isSelected ? tokens.palette.accent : tokens.palette.border, lineWidth: 0.75)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(isDisabled)
                    }
                }
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(tokens.palette.chromeBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(tokens.palette.border, lineWidth: 0.75)
        )
        .opacity(isDisabled ? 0.45 : 1)
    }
}

struct PortraitSizePresetRow: View {

    @Environment(\.designTokens) private var tokens
    let currentScale: Double
    let isDisabled: Bool
    let onSelect: (Double) -> Void

    private let presets: [(label: String, scale: Double)] = [
        ("小", 0.22),
        ("中", 0.32),
        ("大", 0.45)
    ]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(presets, id: \.label) { preset in
                let isSelected = abs(currentScale - preset.scale) < 0.03
                Button(preset.label) {
                    onSelect(preset.scale)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .foregroundStyle(isSelected ? Color.white : tokens.palette.textPrimary)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isSelected ? tokens.palette.accent : tokens.palette.controlBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(isSelected ? tokens.palette.accent : tokens.palette.border, lineWidth: 0.75)
                )
                .disabled(isDisabled)
            }
        }
        .opacity(isDisabled ? 0.45 : 1)
    }
}
