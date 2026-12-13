import SwiftUI

/// 无真实本地视频时，在合成舞台上展示的精致 macOS 代码演示窗口（替代死灰占位条）。
struct MockMacDesktopPreview: View {

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)
            editorBody
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(hex: 0x161922))
    }

    private var titleBar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                Circle().fill(Color(hex: 0xFF5F57)).frame(width: 8, height: 8)
                Circle().fill(Color(hex: 0xFEBC2E)).frame(width: 8, height: 8)
                Circle().fill(Color(hex: 0x28C840)).frame(width: 8, height: 8)
            }

            Spacer(minLength: 0)

            HStack(spacing: 4) {
                Image(systemName: "swift")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Color(hex: 0xF97316))
                Text("LoadBalancer.swift")
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.75))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Color.white.opacity(0.06))
            .clipShape(Capsule())

            Spacer(minLength: 0)

            HStack(spacing: 4) {
                Circle().fill(Color(hex: 0x30D158)).frame(width: 5, height: 5)
                Text("60fps")
                    .font(.system(size: 8, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.55))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color(hex: 0x1E222E))
    }

    private var editorBody: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle()
                .fill(Color.white.opacity(0.06))
                .frame(width: 1)
            codeArea
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach([0.75, 0.9, 0.62, 0.84, 0.55], id: \.self) { widthFraction in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(widthFraction > 0.85 ? Color(hex: 0x2F81F7) : Color.white.opacity(0.22))
                        .frame(width: 6, height: 6)
                    GeometryReader { proxy in
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(Color.white.opacity(widthFraction > 0.85 ? 0.52 : 0.16))
                            .frame(width: proxy.size.width * widthFraction, height: 5)
                    }
                    .frame(height: 5)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(width: 78)
        .background(Color(hex: 0x13161E))
    }

    private var codeArea: some View {
        ZStack(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 7) {
                codeLine(num: "12", segments: [(0.14, 0xC084FC), (0.28, 0x60A5FA), (0.20, 0xE2E8F0)])
                codeLine(num: "13", segments: [(0.08, 0x94A3B8), (0.34, 0x38BDF8), (0.24, 0x34D399)])
                codeLine(num: "14", segments: [(0.10, 0xC084FC), (0.42, 0xFBBF24), (0.18, 0xE2E8F0)])
                codeLine(num: "15", segments: [(0.16, 0x60A5FA), (0.24, 0xE2E8F0), (0.26, 0xF472B6)])
                codeLine(num: "16", segments: [(0.12, 0x34D399), (0.36, 0xE2E8F0)])
                codeLine(num: "17", segments: [(0.20, 0xC084FC), (0.30, 0x38BDF8), (0.16, 0xFBBF24)])
                codeLine(num: "18", segments: [(0.10, 0x94A3B8), (0.22, 0xE2E8F0)])
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            HStack(spacing: 6) {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Color(hex: 0x30D158))
                Text("p99 4.2ms")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.85))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(hex: 0x1E2534).opacity(0.92))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
            )
            .padding(12)
        }
    }

    private func codeLine(num: String, segments: [(Double, UInt32)]) -> some View {
        HStack(spacing: 8) {
            Text(num)
                .font(.system(size: 8, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.24))
                .frame(width: 14, alignment: .trailing)

            GeometryReader { proxy in
                HStack(spacing: 6) {
                    ForEach(segments.indices, id: \.self) { idx in
                        let (fraction, hex) = segments[idx]
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(Color(hex: Int(hex), opacity: 0.72))
                            .frame(width: proxy.size.width * fraction, height: 6)
                    }
                }
            }
            .frame(height: 6)
        }
    }
}

/// iOS 演示布局的竖屏设备套壳占位预览。
struct MockIOSDevicePreview: View {

    let showsBezel: Bool

    var body: some View {
        GeometryReader { proxy in
            let height = max(40, proxy.size.height * 0.88)
            let width = height * 0.47
            let radius = height * (showsBezel ? 0.14 : 0.08)

            ZStack(alignment: .top) {
                LinearGradient(
                    colors: [Color(hex: 0x171B26), Color(hex: 0x10131C)],
                    startPoint: .top,
                    endPoint: .bottom
                )

                VStack(spacing: height * 0.04) {
                    if showsBezel {
                        Capsule()
                            .fill(Color.black)
                            .frame(width: width * 0.30, height: height * 0.042)
                            .padding(.top, height * 0.03)
                    } else {
                        Spacer().frame(height: height * 0.04)
                    }

                    RoundedRectangle(cornerRadius: radius * 0.4, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(hex: 0x2F81F7, opacity: 0.35), Color(hex: 0x5B5CE6, opacity: 0.25)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(height: height * 0.26)
                        .overlay(
                            Image(systemName: "chart.line.uptrend.xyaxis")
                                .font(.system(size: width * 0.18, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.85))
                        )

                    ForEach([0.85, 0.65, 0.75], id: \.self) { frac in
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.white.opacity(0.16))
                            .frame(width: width * 0.72 * frac, height: max(4, height * 0.025))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, width * 0.1)
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(
                        showsBezel ? Color(hex: 0x242834) : Color.white.opacity(0.18),
                        lineWidth: showsBezel ? max(3, height * 0.024) : 1
                    )
            )
            .shadow(color: Color.black.opacity(0.45), radius: 14, y: 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
