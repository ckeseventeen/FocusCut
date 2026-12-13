import SwiftUI

/// 系统图标按钮，用于预览区的播放头微调操作。
struct StudioIconButton: View {

    let systemImage: String
    var size: CGFloat = 28
    var isEnabled: Bool = true
    var isActive: Bool = false
    var helpText: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("", systemImage: systemImage)
                .labelStyle(.iconOnly)
        }
        .buttonStyle(.bordered)
        .controlSize(size < 32 ? .small : .regular)
        .tint(isActive ? .accentColor : nil)
        .disabled(!isEnabled)
        .help(helpText ?? "")
    }
}

/// 文本形式显示的快捷键或鼠标操作说明。
struct KeycapBadge: View {

    let text: String

    var body: some View {
        Text(text)
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
    }
}
