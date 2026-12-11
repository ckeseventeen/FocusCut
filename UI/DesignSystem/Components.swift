import SwiftUI

/// 卡片容器：背景 + 圆角 + 1px 描边 + 小阴影（ui.md §4）。
struct Card<Content: View>: View {

    @Environment(\.designTokens) private var tokens
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(tokens.spacing.panelPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tokens.palette.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: tokens.radii.card, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: tokens.radii.card, style: .continuous)
                    .stroke(tokens.palette.border, lineWidth: 1)
            )
            .shadow(
                color: tokens.shadow.smallColor,
                radius: tokens.shadow.smallRadius,
                x: 0, y: tokens.shadow.smallY
            )
    }
}

/// 主操作按钮。
///
/// 焦点态按 ui.md §4「2px 强调色描边」实现；悬停态降低不透明度，动效 180ms。
struct PrimaryButton: View {

    @Environment(\.designTokens) private var tokens
    @FocusState private var isFocused: Bool
    @State private var isHovering = false

    let title: String
    var systemImage: String?
    var isEnabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: tokens.spacing.xs) {
                if let systemImage {
                    Image(systemName: systemImage)
                }
                Text(title)
                    .font(.system(size: tokens.type.body, weight: .semibold))
            }
            .foregroundStyle(tokens.palette.onAccent)
            .padding(.horizontal, tokens.spacing.m)
            .padding(.vertical, tokens.spacing.xs)
            .frame(maxWidth: .infinity)
            .background(tokens.palette.accent.opacity(backgroundOpacity))
            .clipShape(RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous)
                    .stroke(tokens.palette.accent, lineWidth: isFocused ? 2 : 0)
            )
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .focused($isFocused)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.18), value: isHovering)
        .animation(.easeOut(duration: 0.18), value: isEnabled)
    }

    private var backgroundOpacity: Double {
        guard isEnabled else { return 0.35 }
        return isHovering ? 0.86 : 1
    }
}

/// 次要按钮：描边 + 透明底，用于「取消」「打开系统设置」这类辅助操作。
struct SecondaryButton: View {

    @Environment(\.designTokens) private var tokens
    @State private var isHovering = false

    let title: String
    var systemImage: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: tokens.spacing.xs) {
                if let systemImage {
                    Image(systemName: systemImage)
                }
                Text(title)
                    .font(.system(size: tokens.type.body))
            }
            .foregroundStyle(tokens.palette.textPrimary)
            .padding(.horizontal, tokens.spacing.m)
            .padding(.vertical, tokens.spacing.xs)
            .background(
                tokens.palette.textWeak.opacity(isHovering ? 0.18 : 0.08)
            )
            .clipShape(RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous)
                    .stroke(tokens.palette.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.18), value: isHovering)
    }
}

/// 危险操作按钮（停止录制、删除工程）。
struct DangerButton: View {

    @Environment(\.designTokens) private var tokens
    @State private var isHovering = false

    let title: String
    var systemImage: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: tokens.spacing.xs) {
                if let systemImage {
                    Image(systemName: systemImage)
                }
                Text(title)
                    .font(.system(size: tokens.type.body, weight: .semibold))
            }
            .foregroundStyle(tokens.palette.onAccent)
            .padding(.horizontal, tokens.spacing.m)
            .padding(.vertical, tokens.spacing.xs)
            .background(tokens.palette.danger.opacity(isHovering ? 0.86 : 1))
            .clipShape(RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.18), value: isHovering)
    }
}

/// 区块标题：第 2 级文字层级（caption 字号 + 次要色）。
struct SectionLabel: View {

    @Environment(\.designTokens) private var tokens
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: tokens.type.caption, weight: .semibold))
            .foregroundStyle(tokens.palette.textSecondary)
    }
}

/// 空状态：图标 + 引导文案 + 主操作（ui.md §3）。
struct EmptyStateView: View {

    @Environment(\.designTokens) private var tokens

    let systemImage: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: tokens.spacing.s) {
            Image(systemName: systemImage)
                .font(.system(size: tokens.type.display))
                .foregroundStyle(tokens.palette.textWeak)
            Text(title)
                .font(.system(size: tokens.type.title, weight: .semibold))
                .foregroundStyle(tokens.palette.textPrimary)
            Text(message)
                .font(.system(size: tokens.type.body))
                .foregroundStyle(tokens.palette.textSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(tokens.type.bodyLineSpacing)
            if let actionTitle, let action {
                PrimaryButton(title: actionTitle, action: action)
                    .frame(maxWidth: 200)
                    .padding(.top, tokens.spacing.xs)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(tokens.spacing.l)
    }
}

/// 骨架屏占位块（加载中状态）。
struct SkeletonBlock: View {

    @Environment(\.designTokens) private var tokens
    let widthFraction: Double

    var body: some View {
        GeometryReader { proxy in
            RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous)
                .fill(tokens.palette.textWeak.opacity(0.22))
                .frame(width: proxy.size.width * widthFraction, height: proxy.size.height)
        }
        .frame(height: tokens.type.body)
    }
}

/// 就地提示条：权限未授权、EDL 校验失败这类「只在该功能旁说明」的情况（ui.md §3）。
struct InlineNotice: View {

    @Environment(\.designTokens) private var tokens

    enum Kind {
        case warning
        case danger
        case info

        var icon: String {
            switch self {
            case .warning: return "exclamationmark.triangle.fill"
            case .danger: return "xmark.octagon.fill"
            case .info: return "info.circle.fill"
            }
        }
    }

    let kind: Kind
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    private var tint: Color {
        switch kind {
        case .warning: return tokens.palette.warning
        case .danger: return tokens.palette.danger
        case .info: return tokens.palette.accent
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: tokens.spacing.xs) {
            Image(systemName: kind.icon)
                .foregroundStyle(tint)
                .font(.system(size: tokens.type.body))
            VStack(alignment: .leading, spacing: tokens.spacing.xxs) {
                Text(message)
                    .font(.system(size: tokens.type.caption))
                    .foregroundStyle(tokens.palette.textSecondary)
                    .lineSpacing(tokens.type.bodyLineSpacing)
                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .buttonStyle(.plain)
                        .font(.system(size: tokens.type.caption, weight: .semibold))
                        .foregroundStyle(tokens.palette.accent)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(tokens.spacing.xs)
        .background(tint.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous))
    }
}

/// 状态圆点 + 文字，用于「录制中」「已就绪」这类状态标识。
struct StatusBadge: View {

    @Environment(\.designTokens) private var tokens

    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: tokens.spacing.xxs) {
            Circle()
                .fill(color)
                .frame(width: tokens.spacing.xs, height: tokens.spacing.xs)
            Text(text)
                .font(.system(size: tokens.type.caption, weight: .semibold))
                .foregroundStyle(tokens.palette.textSecondary)
        }
    }
}

/// 进度条。
///
/// 不用系统的 `ProgressView`：它由 AppKit 控件支撑，离屏渲染（`ImageRenderer`）下不出内容，
/// 截图里会变成占位方块。这里用形状画，渲染和真机一致。
struct ProgressBar: View {

    @Environment(\.designTokens) private var tokens

    /// 完成比例 `0...1`。只用于画长度，不代表时间。
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(tokens.palette.textWeak.opacity(0.25))
                Capsule()
                    .fill(tokens.palette.accent)
                    .frame(width: max(0, min(1, fraction)) * proxy.size.width)
            }
        }
        .frame(height: tokens.spacing.xs)
    }
}

/// 开关。
///
/// 同 ``ProgressBar``：系统的 `Toggle(.switch)` 在离屏渲染下不出内容。
/// 轨道与滑块都用 token 的颜色，和其他控件保持同一套外观（ui.md §5 V3）。
struct SwitchControl: View {

    @Environment(\.designTokens) private var tokens
    @State private var isHovering = false

    let title: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: tokens.spacing.xs) {
            Text(title)
                .font(.system(size: tokens.type.body))
                .foregroundStyle(tokens.palette.textPrimary)
            Spacer(minLength: 0)
            Button {
                isOn.toggle()
            } label: {
                Capsule()
                    .fill(isOn ? tokens.palette.accent : tokens.palette.textWeak.opacity(0.45))
                    .frame(width: tokens.spacing.xl, height: tokens.spacing.m)
                    .overlay(alignment: isOn ? .trailing : .leading) {
                        Circle()
                            .fill(tokens.palette.cardBackground)
                            .frame(width: tokens.spacing.s, height: tokens.spacing.s)
                            .padding(tokens.spacing.xxs)
                    }
                    .overlay(
                        Capsule()
                            .stroke(tokens.palette.accent, lineWidth: isHovering ? 2 : 0)
                    )
            }
            .buttonStyle(.plain)
            .onHover { isHovering = $0 }
            .animation(.easeOut(duration: 0.18), value: isOn)
        }
    }
}
