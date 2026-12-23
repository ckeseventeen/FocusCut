import Foundation

extension AppRuntimeBridge {

    // MARK: - 隐身提词器与脚本生命周期

    func bindTeleprompterCallbacks() {
        teleprompterModel.onHUDStateChanged = { [weak self] in
            self?.syncTeleprompterHUD()
        }
        teleprompterModel.onModeChanged = { [weak self] in
            self?.handleTeleprompterModeChangedDuringRecording()
        }
    }

    func syncTeleprompterHUD() {
        if teleprompterModel.isEnabled {
            teleprompterHUD.show(model: teleprompterModel) { [weak self] in
                self?.teleprompterModel.isEnabled = false
            }
            teleprompterHUD.syncInteractionMode(isClickThrough: teleprompterModel.isClickThroughEnabled)
        } else {
            stopTeleprompterDrivers()
            teleprompterHUD.hide()
        }
    }

    func startTeleprompterForRecording() {
        guard teleprompterModel.isEnabled else { return }
        teleprompterModel.startSession(atUs: 0)
        syncTeleprompterHUD()
        stopTeleprompterDrivers()
        startTeleprompterDriverForCurrentMode()
    }

    func handleTeleprompterModeChangedDuringRecording() {
        guard recorderModel.phase == .recording, teleprompterModel.isEnabled else { return }
        stopTeleprompterDrivers()
        startTeleprompterDriverForCurrentMode()
    }

    func stopAndPersistTeleprompter(into package: ProjectPackage?, endUs: Int64) {
        stopTeleprompterDrivers()

        guard teleprompterModel.isEnabled else { return }
        let (script, telemetry) = teleprompterModel.finishSession(atUs: endUs)
        guard let package else { return }
        do {
            try package.saveScript(script)
            try package.savePrompterTelemetry(telemetry)
        } catch {
            recorderModel.failWithMessage("提词脚本或遥测保存失败：\(error.localizedDescription)")
        }
    }

    private func stopTeleprompterDrivers() {
        teleprompterAutoScrollTask?.cancel()
        teleprompterAutoScrollTask = nil
        livePrompterSpeech.stop()
        teleprompterModel.setSpeechListeningActive(false)
    }

    private func startTeleprompterDriverForCurrentMode() {
        if teleprompterModel.mode == .autoScroll {
            startAutoScrollTicker()
            return
        }

        let language = UserDefaults.standard.string(forKey: AppConstants.transcriptionLanguageDefaultsKey) ?? "zh-CN"
        let started = livePrompterSpeech.start(
            languageCode: language,
            contextualTerms: teleprompterModel.document.technicalVocabulary
        ) { [weak self] partialText in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let nowUs = self.recorderModel.recordedDurationUs
                self.teleprompterModel.handleSpokenTranscript(partialText, atUs: nowUs)
            }
        }
        teleprompterModel.setSpeechListeningActive(started)
        if !started {
            // 无离线语音权限时自动平滑降级为匀速滚动，避免提词器静止不动。
            startAutoScrollTicker()
        }
    }

    private func startAutoScrollTicker() {
        teleprompterAutoScrollTask?.cancel()
        teleprompterAutoScrollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                let sentenceLen = max(8, self.teleprompterModel.currentSentence?.text.count ?? 16)
                let wpm = max(60, self.teleprompterModel.wordsPerMinute)
                let seconds = max(1.5, Double(sentenceLen) * 60.0 / Double(wpm))
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard !Task.isCancelled else { break }
                if self.recorderModel.phase == .recording {
                    self.teleprompterModel.advanceSentence(atUs: self.recorderModel.recordedDurationUs)
                }
            }
        }
    }
}
