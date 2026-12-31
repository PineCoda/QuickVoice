import Cocoa

/// A write request is the point of no return, including a timeout or a lost reply.
@MainActor
enum InputDelivery {
    case blocked, pasted, direct, uncertain

    static func send(
        _ text: String, to pid: pid_t?, direct: DirectInsertion?, plan: PasteHelper.Plan?,
        stable: () -> Bool
    ) -> Self {
        guard let pid, pid > 0, let plan, !text.isEmpty, !Task.isCancelled else { return .blocked }
        if let direct {
            guard direct.pid == pid, stable() else { return .blocked }
            return direct.write(text) ? .direct : .uncertain
        }
        return PasteHelper.paste(text, plan: plan, targetPID: pid, stable: stable) ? .pasted : .blocked
    }
}

extension AppDelegate {
    private enum PasteTarget { case verified, unconfirmed, blocked }

    func submitLocal(_ session: LocalSession, elapsed: Elapsed) {
        turn.phases = TurnPhases(capture: elapsed.ms)
        // Freeze provider and target at key-down. This path cannot invoke the cloud client.
        recording = nil
        turn.localSession = nil
        let seq = sessionSeq
        let snapshot = turn.captureConfig
        hud.finishRecording()
        lastRoute = Engine.apple.title
        _ = recent.startRequest(seq)
        statusLine = "转写中…"
        turn.liveSpinner = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled, let self, self.sessionSeq == seq, self.pending != nil else { return }
            self.hud.showTranscribing()
            self.updateIcon()
        }
        pending = Task { [weak self] in
            let result: Result<String, Error>
            do {
                let answer = try await session.end()
                guard !Task.isCancelled, let self else { return }
                guard
                    self.received(
                        answer.original, for: seq, elapsed: elapsed, polishing: false, recognizedAt: answer.recognizedAt
                    )
                else {
                    if self.sessionSeq == seq { self.abortLocal(.interrupted) }
                    return
                }
                result = .success(answer.text)
            } catch { result = .failure(error) }
            await self?.complete(result, seq: seq, elapsed: elapsed, snapshot: snapshot, local: true)
        }
    }

    func submit(_ input: VoiceInput, elapsed: Elapsed) {
        turn.phases = TurnPhases(capture: elapsed.ms)
        let service = engine == .cloud && recording == input.source ? extensions.selected(for: input.source) : nil
        recording = nil
        let seq = sessionSeq
        let snapshot = turn.captureConfig
        let hooks = events(for: seq, elapsed: elapsed, custom: service)
        let route = RecognitionRoute(
            engine: engine, offline: connectivity.offline,
            localFallback: engine == .sense && localChoice == .auto ? .apple : nil,
            senseAvailable: { [weak self] in self?.sensePresent == true },
            beginLocal: { [weak self] target, reason in
                guard !Task.isCancelled, let self, self.inputAllowed, self.sessionSeq == seq,
                    self.recent.needsResult(seq)
                else { return false }
                self.turn.processingLocally = true
                self.lastRoute = reason.map { "\($0) → \(target.title)" } ?? target.title
                self.statusLine = self.lastRoute ?? target.title
                self.hud.showTranscribing(reason != nil ? "已改用本机识别" : (target == .sense ? "本机识别 · 增强" : "本机识别"))
                self.invalidateMenu()
                return true
            })
        lastRoute = hooks.custom?.name ?? engine.title
        statusLine = "转写中…"
        hud.showTranscribing()
        updateIcon()
        pending = Task { [weak self] in
            let result: Result<String, Error>
            do {
                result = .success(try await route.transcribe(input, config: snapshot, events: hooks))
            } catch {
                result = .failure(error)
            }
            await self?.complete(
                result, seq: seq, elapsed: elapsed, snapshot: snapshot, local: self?.turn.processingLocally == true)
        }
    }

    private func complete(
        _ result: Result<String, Error>, seq: Int, elapsed: Elapsed,
        snapshot: AppConfig, local: Bool = false
    ) async {
        guard !Task.isCancelled else { return }
        guard seq == sessionSeq else {
            _ = recent.finish(seq)
            return
        }
        turn.phases?.finished = elapsed.ms
        if local {
            turn.stopSpinner()
        }
        var plan: PasteHelper.Plan?
        var direct: DirectInsertion?
        var target = PasteTarget.blocked
        var checkedContext: OptionTap.Context?
        if case .success(let text) = result, !text.isEmpty, inputAllowed, !secureInput {
            // Check protection and our own receipt first. Defer the contents snapshot until paste is needed.
            if PasteHelper.unchanged(since: turn.clipboardGeneration) {
                plan = PasteHelper.prepare(restoreClipboard: false, targetPID: turn.targetPID)
            }
            guard !Task.isCancelled, sessionSeq == seq else { return }
            let beforeCheck = OptionTap.Context.current()
            checkedContext = beforeCheck
            func resolve() async -> PasteTarget {
                let focus = await learning.stillFocused()
                guard !Task.isCancelled, sessionSeq == seq else { return .blocked }
                direct = nil
                if focus && !learning.uncertainTarget {
                    if turn.inputPolicy != .terminal { direct = learning.direct }
                    return .verified
                }
                return await learning.unconfirmedAllowed() ? .unconfirmed : .blocked
            }
            target = await resolve()
            guard !Task.isCancelled, sessionSeq == seq else { return }
            if direct == nil, target != .blocked, plan != nil, snapshot.restoreClipboard,
                PasteHelper.unchanged(since: turn.clipboardGeneration)
            {
                // A lazy clipboard owner can take time. Verify the target again *after* the snapshot.
                plan = PasteHelper.prepare(restoreClipboard: true, targetPID: turn.targetPID)
                target = await resolve()
            }
            if beforeCheck != OptionTap.Context.current() || NSEvent.pressedMouseButtons != 0 {
                guard !Task.isCancelled, sessionSeq == seq else { return }
                turn.targetPID = nil
                target = .blocked
                plan = nil
            }
        }
        guard !Task.isCancelled, sessionSeq == seq else { return }
        // Consume once after the existing focus check. A device callback may
        // arrive during that await. No waiting, retry or new interaction baseline.
        var triggerDiagnostic: InputDiagnostics.RemoteBlock? = turn.remoteAudioMs == nil ? nil : .unverified
        if turn.deviceTurn != nil {
            let credit = turn.remoteCredit()
            triggerDiagnostic = credit == 0 ? .deviceMismatch : .matched
            turn.startContext?.keyChanges &+= credit
            turn.deviceTurn = nil
            turn.deviceSource = nil
        }
        handleTranscriptionResult(
            result, seq: seq, elapsed: elapsed, snapshot: snapshot,
            local: local, target: target, plan: plan, direct: direct, checkedContext: checkedContext,
            triggerDiagnostic: triggerDiagnostic)
    }

    // Receipt alone cannot prove that the editor updated its data model. Do not resend.
    func observeDelivery(seq: Int, directText: String? = nil, check: @escaping @Sendable () async -> Bool) {
        turn.delivery = Task { [weak self] in
            for delay in [100, 260] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self, self.canObserve(seq) else { return }
                let moved = await check()
                guard self.canObserve(seq) else { return }
                if moved || delay == 260 {
                    if moved { self.diagnostics.responded += 1 } else { self.diagnostics.unconfirmed += 1 }
                    if !moved, let directText { self.recent.keepUnsent(directText, for: seq) }
                    self.statusLine = moved ? "输入框已响应" : "已发送，请看输入框"
                    self.invalidateMenu()
                    // Unavailable metadata is not a failed paste. Keep the detail in the menu only.
                    return
                }
            }
        }
    }

    private func canObserve(_ seq: Int) -> Bool {
        !Task.isCancelled && seq == sessionSeq && inputAllowed && !secureInput
            && turn.targetEpoch == inputEpoch && turn.targetPID != nil
            && turn.targetPID == NSWorkspace.shared.frontmostApplication?.processIdentifier
            && (statusLine.hasPrefix("已发送粘贴") || statusLine.hasPrefix("已请求直写"))
            && recent.options.contains { $0.id == seq }
    }

    private func recordDelivery(
        posted: Bool, focus: Bool, checkedContext: OptionTap.Context?,
        triggerDiagnostic: InputDiagnostics.RemoteBlock?, units: Int, stable: () -> Bool
    ) {
        let outcome: InputDiagnostics.Outcome
        if posted {
            outcome = .sent
        } else if learning.changedTarget || turn.targetPID == nil || turn.targetEpoch != inputEpoch
            || turn.startContext != checkedContext || !stable()
        {
            outcome = .changed
        } else if !focus || learning.uncertainTarget {
            switch learning.failure {
            case .editing: outcome = .editing
            case .metadata: outcome = .metadata
            case .missing, .none: outcome = .focus
            }
        } else {
            outcome = .board
        }
        if let duration = turn.remoteAudioMs {
            diagnostics.remoteDelivery(audioMs: duration, sent: posted)
        }
        if outcome == .changed, let triggerDiagnostic {
            diagnostics.note(triggerDiagnostic)
            if let cause = turn.interruption { diagnostics.note(cause) }
            if turn.targetPID == nil { diagnostics.note(.target) }
            if turn.targetEpoch != inputEpoch
                || turn.startContext?.frontmost != checkedContext?.frontmost && turn.startContext != nil
            {
                diagnostics.note(.app)
            }
            if learning.changedTarget { diagnostics.note(.focus) }
            if let start = turn.startContext, let checkedContext {
                if start.keyChanges != checkedContext.keyChanges { diagnostics.note(.keys) }
                if start.clicksAndScrolls != checkedContext.clicksAndScrolls { diagnostics.note(.pointer) }
            }
            if !stable() { diagnostics.note(.commit) }
        }
        diagnostics.record(
            outcome, original: turn.originalUnits, final: units, retried: learning.neededRetry)
    }

    private func handleTranscriptionResult(
        _ res: Result<String, Error>, seq: Int, elapsed: Elapsed, snapshot: AppConfig, local: Bool = false,
        target: PasteTarget, plan: PasteHelper.Plan? = nil, direct: DirectInsertion? = nil,
        checkedContext: OptionTap.Context? = nil, triggerDiagnostic: InputDiagnostics.RemoteBlock? = nil
    ) {
        guard seq == sessionSeq else {
            QVLogger.log("Discarded stale ASR result seq=\(seq) current=\(sessionSeq)")
            return
        }
        pending = nil
        // A failed or empty turn has no dispatch sample. Never carry its partial clocks forward.
        defer { if seq == sessionSeq { turn.phases = nil } }
        if case .success(let text) = res, !text.isEmpty {
            // A local adapter without a separate raw result can still offer its final text.
            recent.capture(text, for: seq)
        }
        guard recent.finish(seq) else { return }
        switch res {
        case .success(let text):
            if text.isEmpty {
                learning.stop()
                if !secureInput { diagnostics.record(.empty) }
                statusLine = "未识别到语音"
                hud.showResult("未识别到语音", isError: true)
            } else {
                let unsafeTerminal = !turn.inputPolicy.canSend(text)
                let restricted = secureInput || learning.protectedInput || unsafeTerminal
                let unconfirmed = target == .unconfirmed
                func stable() -> Bool {
                    guard let checkedContext else { return true }
                    return checkedContext == OptionTap.Context.current() && NSEvent.pressedMouseButtons == 0
                }
                // Both paths use exactly the same interaction and privacy gate.
                let eligible =
                    target != .blocked && !restricted && inputAllowed && !learning.changedTarget
                    && turn.targetEpoch == inputEpoch && turn.targetPID != nil
                    && turn.targetPID == NSWorkspace.shared.frontmostApplication?.processIdentifier
                    && turn.startContext != nil && turn.startContext == checkedContext
                    && PasteHelper.unchanged(since: turn.clipboardGeneration)
                let delivery: InputDelivery =
                    eligible
                    ? .send(text, to: turn.targetPID, direct: target == .verified ? direct : nil, plan: plan) {
                        stable() && !secureInput && inputAllowed && seq == sessionSeq && turn.targetEpoch == inputEpoch
                            && turn.targetPID == NSWorkspace.shared.frontmostApplication?.processIdentifier
                    } : .blocked
                let posted = delivery != .blocked
                let ms = elapsed.milliseconds
                if posted, let phases = turn.phases, let sample = phases.sample(sent: Int(ms)) {
                    let route: PhaseStats.Route =
                        local ? (engine == .cloud ? .fallback : .local) : (phases.chat ? .chat : .cloud)
                    diagnostics.phases.add(sample, route: route)
                }
                if !restricted {
                    recordDelivery(
                        posted: posted, focus: target == .verified, checkedContext: checkedContext,
                        triggerDiagnostic: triggerDiagnostic, units: text.utf16.count, stable: stable)
                }
                if delivery == .uncertain {
                    diagnostics.unconfirmed += 1
                    learning.unavailable(.unverified)
                    recent.keepUnsent(text, for: seq)
                    statusLine = (turn.incompleteAudio ? "可能不完整 · " : "") + "写入未确认，请先核对输入框"
                    hud.showResult(statusLine, isError: true)
                } else if posted && !unconfirmed {
                    if !turn.incompleteAudio, let check = learning.deliveryCheck(units: text.utf16.count) {
                        observeDelivery(seq: seq, directText: delivery == .direct ? text : nil, check: check)
                    }
                    learning.pasted(text, restore: delivery == .pasted && snapshot.restoreClipboard)
                } else {
                    learning.unavailable(restricted ? .privacy : .unavailable)
                }
                QVLogger.log(
                    "Result mode=\(local ? "local" : snapshot.mode.rawValue) chars=\(text.count) posted=\(posted) totalMs=\(Int(ms.rounded()))"
                )
                if delivery == .uncertain { break }
                if posted {
                    if local { nativeTimes.add(ms) } else { cloudTimes.add(ms) }
                    let time = LatencyHistory.label(ms)
                    let action = delivery == .direct ? "已请求直写" : "已发送粘贴"
                    statusLine = "\(action) · \(text.count) 字 · \(time)"
                    if turn.incompleteAudio { statusLine = "录音可能不完整，请核对文字" }
                    if unconfirmed { statusLine = (turn.incompleteAudio ? "可能不完整 · " : "") + "已发送，请看输入框" }
                    hud.showResult(
                        turn.incompleteAudio || unconfirmed ? statusLine : "已发送 · \(time)",
                        isError: turn.incompleteAudio)
                } else {
                    recent.keepUnsent(text, for: seq)
                    // A change of focus revokes paste authority, not recovery by hand.
                    let copied =
                        !restricted && inputAllowed && sessionSeq == seq
                        && PasteHelper.copyUnsent(
                            text, since: turn.clipboardGeneration, plan: plan,
                            restore: snapshot.restoreClipboard || config.restoreClipboard
                        ) {
                            !Task.isCancelled && sessionSeq == seq && inputAllowed && !secureInput
                                && PasteHelper.safeDestinationForCopy(text)
                        }
                    statusLine = copied ? "已复制，请按 ⌘V" : "未自动粘贴，请从菜单复制"
                    if turn.incompleteAudio { statusLine = copied ? "可能不完整 · 已复制，请按 ⌘V" : "可能不完整 · 请从菜单复制" }
                    if restricted { statusLine = unsafeTerminal ? "终端仅自动输入单行文字" : "受保护输入，未粘贴或复制" }
                    hud.showResult(
                        restricted || turn.incompleteAudio || copied ? statusLine : "请从菜单复制",
                        isError: !copied || turn.incompleteAudio
                    )
                }
            }
        case .failure(let err):
            if !secureInput { diagnostics.record(.failed) }
            learning.stop()
            QVLogger.log("ASR failed code=\((err as NSError).code) totalMs=\(elapsed.ms)")
            if let missing = err as? RecognitionRoute.MissingLocalResources {
                statusLine = missing.guidance(enhanced: supportsSense)
                hud.showResult("缺少本机语音资源", isError: true)
                break
            }
            let message =
                local
                ? ((err as? SenseModel.Failure)?.localizedDescription ?? (err as? LocalFailure)?.localizedDescription
                    ?? "本机识别失败，请检查模型或重试") : err.localizedDescription
            statusLine = "失败：\(message)"
            hud.showResult((err as? LocalFailure) == .empty ? "未识别到语音" : "转写失败", isError: true)
        }
        updateIcon()
        invalidateMenu()
    }

    func setupMiRemote() {
        let mi = MiRemoteATVV()
        mi.onStatusChange = { [weak self, weak mi] in
            guard let self else { return }
            self.remoteF5.bind(self.pauses.isEmpty ? mi?.connectedIdentifier : nil)
            self.invalidateMenu()
            self.refreshSettings()
        }
        mi.onNotice = { [weak self] notice in
            guard let self, self.recording == .remote else { return }
            let held = notice == .incomplete
            if held { self.turn.incompleteAudio = true }
            self.statusLine = held ? "已暂停，请松键转写已录部分" : "将到 5 分钟，请松键"
            self.hud.showInputNotice(self.statusLine, disconnected: held)
            self.invalidateMenu()
        }
        mi.onRelease = { [weak self] in
            guard let self, self.recording == .remote else { return }
            self.turn.noteRemoteRelease()
            self.statusLine = "正在接收尾包…"
            self.updateIcon()
        }
        mi.canStart = { [weak self] in
            guard let self else { return false }
            return !self.refuseSecureInput() && self.canBeginRemote && self.canUseSelectedEngine()
        }
        mi.onVoiceStart = { [weak self] in
            guard let self = self else { return }
            guard self.canBeginRemote else { return }
            self.reloadConfigIfChanged()
            self.startSession(.remote)
            if self.engine == .cloud { self.miRemote?.protectCloudTail() }
            if self.localEnabled { _ = self.createLocalSession() }
            self.statusLine = "小米遥控器录音中…"
            self.hud.showRecording(local: self.engine != .cloud) { [weak self] in self?.miRemote?.livePower ?? 0 }
            self.updateIcon()
        }
        mi.onVoiceChunk = { [weak self] samples in
            guard let self, self.recording == .remote else { return true }
            guard let session = self.turn.localSession else { return false }
            if !session.push(samples) { self.miRemote?.holdPrefix() }
            return true
        }
        mi.onVoiceFinish = { [weak self] samples, interrupted, elapsed, late in
            guard let self, self.recording == .remote else { return }
            guard !self.refuseSecureInput() else { return }
            if interrupted {
                self.abortLocal(.interrupted)
                return
            }
            if let device = self.miRemote {
                self.turn.remoteAudioMs = device.audioMs
                self.diagnostics.remote(
                    total: device.packetCount, tail: late, first: device.firstLateMs,
                    audio: device.audioMs, drain: elapsed.ms, delayed: device.delayed)
            }
            QVLogger.log("Remote drainMs=\(elapsed.ms) latePackets=\(late)")
            if let session = self.turn.localSession {
                self.submitLocal(session, elapsed: elapsed)
            } else {
                self.submit(.remote(samples), elapsed: elapsed)
            }
        }
        miRemote = mi
    }
}
