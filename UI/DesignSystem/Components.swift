import SwiftUI

/// 系统分组容器：真机使用原生 `GroupBox`，离线截图路径使用浅底描边容器以避免 `ImageRenderer` 下 `GroupBox` 空白。
struct Card<Content: View>: View {

    @Environment(\.designTokens) private var tokens
    @Environment(\.isOffscreenShot) private var isOffscreenShot
    private let padding: CGFloat?
    private let content: Content

    init(padding: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        if isOffscreenShot {
            content
                .padding(padding ?? 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(tokens.palette.cardBackground)
                .clipShape(RoundedRectangle(cornerRadius: tokens.radii.card, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: tokens.radii.card, style: .continuous)
                        .stroke(tokens.palette.border, lineWidth: 0.75)
                )
        } else {
            GroupBox {
                content
                    .padding(padding ?? 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// 系统强调按钮。
struct PrimaryButton: View {

    let title: String
    var systemImage: String? = nil
    var isEnabled: Bool = true
    var tint: Color? = nil
    var fullWidth: Bool = true
    var compact: Bool = false
    var controlSize: ControlSize? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            buttonLabel
                .frame(maxWidth: fullWidth ? .infinity : nil)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(controlSize ?? (compact ? .small : .regular))
        .tint(tint ?? .accentColor)
        .disabled(!isEnabled)
    }

    @ViewBuilder
    private var buttonLabel: some View {
        if let systemImage {
            Label(title, systemImage: systemImage)
        } else {
            Text(title)
        }
    }
}

/// 系统标准次要按钮。
struct SecondaryButton: View {

    let title: String
    var systemImage: String? = nil
    var fullWidth: Bool = false
    var compact: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            buttonLabel
                .frame(maxWidth: fullWidth ? .infinity : nil)
        }
        .buttonStyle(.bordered)
        .controlSize(compact ? .small : .regular)
    }

    @ViewBuilder
    private var buttonLabel: some View {
        if let systemImage {
            Label(title, systemImage: systemImage)
        } else {
            Text(title)
        }
    }
}

/// 系统危险操作按钮。
struct DangerButton: View {

    let title: String
    var systemImage: String? = nil
    var fullWidth: Bool = false
    var compact: Bool = false
    let action: () -> Void

    var body: some View {
        Button(role: .destructive, action: action) {
            buttonLabel
                .frame(maxWidth: fullWidth ? .infinity : nil)
        }
        .buttonStyle(.borderedProminent)
        .tint(.red)
        .controlSize(compact ? .small : .regular)
    }

    @ViewBuilder
    private var buttonLabel: some View {
        if let systemImage {
            Label(title, systemImage: systemImage)
        } else {
            Text(title)
        }
    }
}

/// 系统分组标题样式。
struct SectionLabel: View {

    let text: String

    var body: some View {
        Text(text)
            .font(.headline)
            .foregroundStyle(.secondary)
    }
}

/// 原生复选框/开关。
struct SwitchControl: View {

    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(title, isOn: $isOn)
    }
}
