import Foundation
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 单步演示动作执行器（将 `DemoStep` 路由到桌面原生驱动或无边框 Web 舞台，同时产出精确 `MouseEvent`）。
enum AutoDemoStepExecutor {

    static func execute(
        _ step: DemoStep,
        mode: DemoExecutionMode,
        webStage: WebStageClient?,
        currentPointer: (x: Double, y: Double),
        session: RecordingSession
    ) async throws -> ((x: Double, y: Double), [MouseEvent]) {
        var events: [MouseEvent] = []
        var pointer = currentPointer
        let moveMs = step.smoothMoveMs ?? 420

        switch step.action {
        case .wait:
            if let ms = step.waitMs, ms > 0 {
                try await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
            }
        case .launchApp:
            try await DesktopActionDriver.launchOrActivateApp(named: step.appName ?? "")
        case .move:
            let dest = try await DesktopActionDriver.resolveTarget(step.target ?? DemoTarget())
            let t0 = await session.currentRecordedDurationUs()
            if mode == .desktop {
                try await DesktopActionDriver.smoothMove(to: dest, durationMs: moveMs)
            }
            events.append(contentsOf: DemoTimelineBuilder.smoothPointerEvents(from: pointer, to: dest, startUs: t0, durationUs: moveMs * 1_000))
            pointer = dest
        case .click, .doubleClick, .rightClick:
            let dest = try await DesktopActionDriver.resolveTarget(step.target ?? DemoTarget())
            let t0 = await session.currentRecordedDurationUs()
            if mode == .desktop {
                try await DesktopActionDriver.smoothMove(to: dest, durationMs: moveMs)
                try await DesktopActionDriver.click(at: dest, rightButton: step.action == .rightClick, clickCount: step.action == .doubleClick ? 2 : 1)
            }
            events.append(contentsOf: DemoTimelineBuilder.smoothPointerEvents(from: pointer, to: dest, startUs: t0, durationUs: moveMs * 1_000))
            let clickUs = await session.currentRecordedDurationUs()
            events.append(MouseEvent(tUs: clickUs, type: .leftDown, x: dest.x, y: dest.y))
            events.append(MouseEvent(tUs: clickUs + 40_000, type: .leftUp, x: dest.x, y: dest.y))
            if step.zoom == true {
                events.append(MouseEvent(tUs: clickUs, type: .zoomBookmark, x: dest.x, y: dest.y))
            }
            pointer = dest
        case .typeText:
            try await DesktopActionDriver.typeText(step.text ?? "")
        case .hotkey:
            let combo = try await DesktopActionDriver.sendHotkey(step.keys ?? [])
            let tUs = await session.currentRecordedDurationUs()
            events.append(MouseEvent(tUs: tUs, type: .keyDown, x: pointer.x, y: pointer.y, keyCombo: combo))
        case .scroll:
            let delta = step.deltaY ?? -320
            try await DesktopActionDriver.scroll(deltaY: delta)
            let tUs = await session.currentRecordedDurationUs()
            events.append(MouseEvent(tUs: tUs, type: .scroll, x: pointer.x, y: pointer.y, deltaY: delta))
        case .webOpen:
            try await webStage?.open(url: step.url ?? "")
        case .webClick:
            let t0 = await session.currentRecordedDurationUs()
            let dest = try await webStage?.click(selector: step.target?.selector ?? "") ?? pointer
            events.append(contentsOf: DemoTimelineBuilder.smoothPointerEvents(from: pointer, to: dest, startUs: t0, durationUs: moveMs * 1_000))
            let clickUs = await session.currentRecordedDurationUs()
            events.append(MouseEvent(tUs: clickUs, type: .leftDown, x: dest.x, y: dest.y))
            events.append(MouseEvent(tUs: clickUs + 40_000, type: .leftUp, x: dest.x, y: dest.y))
            if step.zoom == true {
                events.append(MouseEvent(tUs: clickUs, type: .zoomBookmark, x: dest.x, y: dest.y))
            }
            pointer = dest
        case .webType:
            let t0 = await session.currentRecordedDurationUs()
            let dest = try await webStage?.type(selector: step.target?.selector ?? "", text: step.text ?? "") ?? pointer
            events.append(contentsOf: DemoTimelineBuilder.smoothPointerEvents(from: pointer, to: dest, startUs: t0, durationUs: moveMs * 1_000))
            let clickUs = await session.currentRecordedDurationUs()
            events.append(MouseEvent(tUs: clickUs, type: .leftDown, x: dest.x, y: dest.y))
            events.append(MouseEvent(tUs: clickUs + 40_000, type: .leftUp, x: dest.x, y: dest.y))
            pointer = dest
        case .webScroll:
            let y = step.deltaY ?? 360
            try await webStage?.scroll(y: y)
            let tUs = await session.currentRecordedDurationUs()
            events.append(MouseEvent(tUs: tUs, type: .scroll, x: pointer.x, y: pointer.y, deltaY: y))
        case .shell:
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
            proc.arguments = ["-lc", step.command ?? ""]
            proc.standardInput = FileHandle.nullDevice
            proc.standardOutput = FileHandle.nullDevice
            let errPipe = Pipe()
            proc.standardError = errPipe
            try proc.run()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else {
                let err = String(decoding: errData, as: UTF8.self)
                throw AutoDemoError.shellCommandFailed(err)
            }
        }
        return (pointer, events)
    }
}
