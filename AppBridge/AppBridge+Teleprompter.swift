import Foundation
import AppKit

extension AppRuntimeBridge {

    // MARK: - 隐身提词器与脚本生命周期

    func bindTeleprompterCallbacks() {
        teleprompterModel.currentRecordingTimeUsProvider = { [weak self] in
            self?.recorderModel.recordedDurationUs ?? 0
        }
        teleprompterModel.onHUDStateChanged = { [weak self] in
            self?.syncTeleprompterHUD()
        }
        teleprompterModel.onHUDSizeChanged = { [weak self] in
            guard let self else { return }
            self.teleprompterHUD.resizePreservingTopCenter(
                width: self.teleprompterModel.hudWidth,
                height: self.teleprompterModel.hudHeight
            )
        }
        teleprompterModel.onModeChanged = { [weak self] in
            self?.handleTeleprompterModeChangedDuringRecording()
        }
        teleprompterModel.onRefreshObsidianScripts = { [weak self] in
            self?.refreshObsidianScripts()
        }
        teleprompterModel.onSelectObsidianScript = { [weak self] entry in
            self?.loadObsidianScript(entry)
        }
        teleprompterModel.onChooseObsidianScriptsDirectory = { [weak self] in
            self?.chooseObsidianScriptsDirectory()
        }
        refreshObsidianScripts()
    }

    func refreshObsidianScripts() {
        let root: URL
        if persistsWorkspacePreference,
           let stored = UserDefaults.standard.string(forKey: AppConstants.obsidianScriptsDirectoryDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !stored.isEmpty {
            root = URL(fileURLWithPath: stored, isDirectory: true).standardizedFileURL
        } else {
            root = ScriptLibraryScanner.defaultObsidianScriptsDirectory()
        }
        teleprompterModel.obsidianScriptsDirectoryPath = root.path
        teleprompterModel.availableScripts = ScriptLibraryScanner.scanScripts(in: root)
    }

    func loadObsidianScript(_ entry: ScriptLibraryScanner.ScriptFileEntry) {
        do {
            let markdown = try ScriptLibraryScanner.loadScriptMarkdown(from: entry.url)
            teleprompterModel.rawMarkdown = markdown
            teleprompterModel.activeScriptTitle = entry.title
        } catch {
            recorderModel.failWithMessage("读取 Obsidian 脚本失败：\(error.localizedDescription)")
        }
    }

    func chooseObsidianScriptsDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择 Obsidian 脚本目录"
        panel.prompt = "选择"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if !teleprompterModel.obsidianScriptsDirectoryPath.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: teleprompterModel.obsidianScriptsDirectoryPath, isDirectory: true)
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if persistsWorkspacePreference {
            UserDefaults.standard.set(url.standardizedFileURL.path, forKey: AppConstants.obsidianScriptsDirectoryDefaultsKey)
        }
        refreshObsidianScripts()
    }

    func syncTeleprompterHUD() {
        if teleprompterModel.isEnabled {
            teleprompterHUD.show(model: teleprompterModel) { [weak self] in
                self?.teleprompterModel.isEnabled = false
            }
            teleprompterHUD.syncInteractionMode(isClickThrough: teleprompterModel.isClickThroughEnabled)
            if recorderModel.phase == .recording,
               !teleprompterModel.speechListeningActive,
               teleprompterAutoScrollTask == nil {
                startTeleprompterDriverForCurrentMode()
            }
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

    func pauseTeleprompterForRecording() {
        teleprompterAutoScrollTask?.cancel()
        teleprompterAutoScrollTask = nil
        livePrompterSpeech.pause()
        teleprompterModel.setSpeechListeningActive(false)
    }

    func resumeTeleprompterForRecording() {
        guard teleprompterModel.isEnabled else { return }
        if teleprompterModel.mode == .autoScroll {
            startAutoScrollTicker()
        } else {
            stopTeleprompterDrivers()
            startTeleprompterDriverForCurrentMode()
        }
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

        if LivePrompterSpeechEngine.isAuthorizationNotDetermined {
            startAutoScrollTicker()
            Task { @MainActor [weak self] in
                let granted = await LivePrompterSpeechEngine.requestAuthorization()
                guard let self,
                      granted,
                      self.recorderModel.phase == .recording,
                      self.teleprompterModel.isEnabled,
                      self.teleprompterModel.mode != .autoScroll else { return }
                self.stopTeleprompterDrivers()
                self.startTeleprompterDriverForCurrentMode()
            }
            return
        }

        let language = UserDefaults.standard.string(forKey: AppConstants.transcriptionLanguageDefaultsKey) ?? "zh-CN"
        let started = livePrompterSpeech.start(
            languageCode: language,
            contextualTerms: teleprompterModel.document.technicalVocabulary,
            onPartialTranscript: { [weak self] partialText in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let nowUs = self.recorderModel.recordedDurationUs
                    self.teleprompterModel.handleCumulativeSpokenTranscript(partialText, atUs: nowUs)
                }
            },
            onStreamReset: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.teleprompterModel.resetSpeechStream()
                }
            },
            onListeningStateChanged: { [weak self] active in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.teleprompterModel.setSpeechListeningActive(active)
                    if !active,
                       self.recorderModel.phase == .recording,
                       self.teleprompterModel.isEnabled,
                       self.teleprompterModel.mode != .autoScroll {
                        // 实时识别重试耗尽或不可用时平滑降级为匀速滚动，避免提词浮窗静默卡死。
                        self.startAutoScrollTicker()
                    }
                }
            }
        )
        teleprompterModel.setSpeechListeningActive(started)
        if !started {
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
