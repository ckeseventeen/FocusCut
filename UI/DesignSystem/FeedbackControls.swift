import SwiftUI

/// 系统无内容状态。
struct EmptyStateView: View {

    let systemImage: String
    let title: String
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(message)
        } actions: {
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}

/// 逐字稿加载阶段的轻量占位行。
struct SkeletonBlock: View {

    @Environment(\.designTokens) private var tokens
    let widthFraction: Double

    var body: some View {
        GeometryReader { proxy in
            HStack {
                Rectangle()
                    .fill(tokens.palette.controlBackground)
                    .frame(width: max(1, proxy.size.width * widthFraction), height: 8)
                Spacer(minLength: 0)
            }
        }
        .frame(height: 12)
        .accessibilityHidden(true)
    }
}

/// 使用系统分组容器和按钮展示状态提示及操作。
struct InlineNotice: View {

    @Environment(\.designTokens) private var tokens
    @Environment(\.isOffscreenShot) private var isOffscreenShot

    enum Kind {
        case warning
        case danger
        case info

        var icon: String {
            switch self {
            case .warning: "exclamationmark.triangle"
            case .danger: "xmark.octagon"
            case .info: "info.circle"
            }
        }
    }

    let kind: Kind
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var secondaryActionTitle: String? = nil
    var secondaryAction: (() -> Void)? = nil

    private var tint: Color {
        switch kind {
        case .warning: tokens.palette.warning
        case .danger: .red
        case .info: .accentColor
        }
    }

    var body: some View {
        if isOffscreenShot {
            noticeBody
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(tint.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous)
                        .stroke(tint.opacity(0.35), lineWidth: 1)
                )
        } else {
            GroupBox {
                noticeBody
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var noticeBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(message, systemImage: kind.icon)
                .foregroundStyle(tint)
                .fixedSize(horizontal: false, vertical: true)

            if actionTitle != nil || secondaryActionTitle != nil {
                HStack {
                    if let actionTitle, let action {
                        Button(actionTitle, action: action)
                            .buttonStyle(.bordered)
                            .tint(tint)
                    }
                    if let secondaryActionTitle, let secondaryAction {
                        Button(secondaryActionTitle, action: secondaryAction)
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

/// 系统文本和状态符号。
struct StatusBadge: View {

    let text: String
    let color: Color

    var body: some View {
        Label(text, systemImage: "circle.fill")
            .font(.caption)
            .foregroundStyle(color)
    }
}

/// 系统进度条。
struct ProgressBar: View {

    @Environment(\.designTokens) private var tokens
    @Environment(\.isOffscreenShot) private var isOffscreenShot

    let fraction: Double
    var tint: Color? = nil

    var body: some View {
        if isOffscreenShot {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Rectangle().fill(tokens.palette.controlBackground)
                    Rectangle()
                        .fill(tint ?? tokens.palette.accent)
                        .frame(width: max(0, proxy.size.width * max(0, min(1, fraction))))
                }
            }
            .frame(height: 6)
            .accessibilityHidden(true)
        } else {
            ProgressView(value: max(0, min(1, fraction)))
                .tint(tint ?? tokens.palette.accent)
        }
    }
}
