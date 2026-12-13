import Foundation
import AVFoundation
import CoreGraphics
import ScreenCaptureKit
import ApplicationServices
import AppKit

/// 系统权限类型（对应 `UI/Permissions/PermissionKind` 并封装在 Capture 层，防止 UI import 音视频框架）。
public enum CapturePermissionKind: String, CaseIterable, Sendable {
    case screenRecording
    case camera
    case microphone
    case accessibility
}

/// 权限状态值（与系统权限 API 一一映射）。
public enum CapturePermissionState: String, Equatable, Sendable {
    case notDetermined
    case granted
    case denied
}

/// 4 项系统权限的实时检测、按需申请与系统设置深链跳转（D10）。
public enum CapturePermissions {

    /// 检查单项目前系统权限状态（不触发系统弹窗）。
    public static func status(of kind: CapturePermissionKind) -> CapturePermissionState {
        switch kind {
        case .screenRecording:
            return CGPreflightScreenCaptureAccess() ? .granted : .notDetermined
        case .camera:
            return mapAVStatus(AVCaptureDevice.authorizationStatus(for: .video))
        case .microphone:
            return mapAVStatus(AVCaptureDevice.authorizationStatus(for: .audio))
        case .accessibility:
            return AXIsProcessTrusted() ? .granted : .notDetermined
        }
    }

    /// 异步校验真实屏幕录制权限（`CGPreflightScreenCaptureAccess` 缓存可能滞后，用 `SCShareableContent` 实测确认）。
    public static func verifyScreenCaptureAccess() async -> CapturePermissionState {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            if !content.displays.isEmpty {
                return .granted
            }
        } catch {
            // SCShareableContent 被系统拒绝时绝不回落信任过期缓存的 CGPreflightScreenCaptureAccess。
            return .denied
        }
        return .denied
    }

    /// 获取全部 4 项权限当前状态。
    public static func currentSnapshot() -> [CapturePermissionKind: CapturePermissionState] {
        var result: [CapturePermissionKind: CapturePermissionState] = [:]
        for kind in CapturePermissionKind.allCases {
            result[kind] = status(of: kind)
        }
        return result
    }

    /// 第一次用到对应功能时按需向系统申请权限（D10）。
    public static func request(_ kind: CapturePermissionKind) async -> CapturePermissionState {
        switch kind {
        case .screenRecording:
            if await verifyScreenCaptureAccess() == .granted {
                return .granted
            }
            await activateAppForPrompt()
            _ = CGRequestScreenCaptureAccess()
            return await verifyScreenCaptureAccess()

        case .camera:
            let current = AVCaptureDevice.authorizationStatus(for: .video)
            if current == .authorized { return .granted }
            if current == .denied || current == .restricted { return .denied }
            await activateAppForPrompt()
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            return granted ? .granted : .denied

        case .microphone:
            let current = AVCaptureDevice.authorizationStatus(for: .audio)
            if current == .authorized { return .granted }
            if current == .denied || current == .restricted { return .denied }
            await activateAppForPrompt()
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            return granted ? .granted : .denied

        case .accessibility:
            if AXIsProcessTrusted() { return .granted }
            await activateAppForPrompt()
            let key = "AXTrustedCheckOptionPrompt" as CFString
            let options = [key: kCFBooleanTrue] as CFDictionary
            let trusted = AXIsProcessTrustedWithOptions(options)
            return trusted ? .granted : .denied
        }
    }

    /// 打开系统设置对应的隐私权限面板。
    @MainActor
    public static func openSystemSettings(for kind: CapturePermissionKind) {
        let anchor: String
        switch kind {
        case .screenRecording: anchor = "Privacy_ScreenCapture"
        case .camera: anchor = "Privacy_Camera"
        case .microphone: anchor = "Privacy_Microphone"
        case .accessibility: anchor = "Privacy_Accessibility"
        }

        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)"),
           NSWorkspace.shared.open(url) {
            return
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }

    @MainActor
    private static func activateAppForPrompt() {
        NSApplication.shared.activate()
    }

    private static func mapAVStatus(_ status: AVAuthorizationStatus) -> CapturePermissionState {
        switch status {
        case .authorized: return .granted
        case .notDetermined: return .notDetermined
        case .denied, .restricted: return .denied
        @unknown default: return .denied
        }
    }
}
