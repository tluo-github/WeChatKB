import AppKit
import WeChatBridgeCore
import Foundation

/// 执行用户在系统「转发到其他应用」菜单或微信流内选择的投递动作。
@MainActor
final class ActionRunner {
    var openEntries: (() -> Void)?
    var openSkills: (() -> Void)?

    private let model: AppModel
    private let authorization: AccessibilityAuthorization
    private let targets: ForwardTargets
    private let preferences: Preferences
    private let sceneCoordinator: SceneCoordinator
    private let skills: SkillLibrary
    private let deskCLIRunner: DeskCLIRunner
    private let toast = ToastPresenter()
    private let notifier: DeliveryNotifier
    private let picker = TargetPickerPanel()
    private let chatNameConfirmPanel = ChatNameConfirmPanel()
    private var pending: Task<Void, Never>?

    init(
        model: AppModel,
        authorization: AccessibilityAuthorization,
        targets: ForwardTargets,
        preferences: Preferences,
        sceneCoordinator: SceneCoordinator,
        skills: SkillLibrary,
        deskCLIRunner: DeskCLIRunner = DeskCLIRunner(),
        notifier: DeliveryNotifier? = nil
    ) {
        self.model = model
        self.authorization = authorization
        self.targets = targets
        self.preferences = preferences
        self.sceneCoordinator = sceneCoordinator
        self.skills = skills
        self.deskCLIRunner = deskCLIRunner
        self.notifier = notifier ?? DeliveryNotifier()
    }

    func enqueueExclusive(_ operation: @escaping @MainActor () async -> Void) {
        let previous = pending
        pending = Task { await previous?.value; await operation() }
    }

    func configureNotifications() {
        notifier.configure()
    }

    func handle(_ arrival: ArrivedBatch) {
        switch arrival.action {
        case .collect:
            return
        case .clipboard:
            enqueueExclusive { [weak self] in
                FilePasteboard.write(arrival.urls)
                self?.model.recordDelivery(urls: arrival.urls, action: .clipboard)
            }
        case .folder, .codex, .claudeCode, .agy, .haiyin, .custom:
            let pointer = NSEvent.mouseLocation
            let previous = pending
            pending = Task { [weak self] in
                await previous?.value
                guard let self else { return }
                guard arrival.isFresh else {
                    self.model.recordExpired(urls: arrival.urls)
                    return
                }
                let context = await self.sceneCoordinator.prepare(
                    // 「到海印处理」不用场景：选技能、写提示词全归海印。
                    enabled: arrival.action != .folder
                        && arrival.action != .haiyin
                        && !self.preferences.scenes.enabledScenes.isEmpty,
                    groupName: nil,
                    captureTitle: arrival.capturesGroupName,
                    urls: arrival.urls,
                    pointer: pointer,
                    allowDefault: false
                )
                switch context {
                case .expired:
                    self.model.recordExpired(urls: arrival.urls)
                case .ready(let context):
                    await self.deliver(arrival, askingNear: pointer, context: context)
                }
            }
        }
    }

    /// 交付「分批收集」汇总后的聊天记录到 Markdown 知识库或 CLI/自定义目标。
    func deliverCollection(
        _ arrival: ArrivedBatch,
        scene: WeChatScene?,
        customFolderPath: String? = nil,
        completion: @escaping (Bool, String?) -> Void
    ) {
        enqueueExclusive { [weak self] in
            guard let self else { return }
            let started = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
            guard arrival.isFresh else {
                self.model.recordExpired(urls: arrival.urls)
                completion(false, L10n.text("等待交付超时，原始文件已保留。请重新选择目标。"))
                return
            }
            guard let conversations = self.model.collectionConversations(for: arrival.urls) else {
                completion(false, L10n.text("请先补充每批的群名或聊天人。"))
                return
            }
            var context = SceneCoordinator.Selection(
                scenes: scene.map { [$0] } ?? [],
                groupName: conversations.count == 1 ? conversations[0].name : nil
            )
            if scene != nil, arrival.action != .haiyin {
                context.insights = await Task.detached(priority: .utility) {
                    (try? WeChatBatchInsightsReader.read(urls: arrival.urls)) ?? WeChatBatchInsights()
                }.value
            }
            if arrival.action == .folder {
                for conversation in conversations {
                    var namedContext = context
                    namedContext.groupName = conversation.name
                    let namedArrival = ArrivedBatch(
                        action: .folder,
                        target: nil,
                        urls: conversation.urls,
                        requestedAt: arrival.requestedAt
                    )
                    await self.deliverToFolder(
                        namedArrival,
                        context: namedContext,
                        folderPathOverride: customFolderPath,
                        subfolderOverride: customFolderPath != nil ? "" : nil
                    )
                }
            } else if arrival.action == .haiyin {
                for conversation in conversations {
                    var namedContext = context
                    namedContext.scenes = []
                    namedContext.groupName = conversation.name
                    let namedArrival = ArrivedBatch(
                        action: .haiyin,
                        target: nil,
                        urls: conversation.urls,
                        requestedAt: arrival.requestedAt
                    )
                    await self.deliverToHaiyin(namedArrival, context: namedContext)
                }
            } else if arrival.action.isCLIAgent,
                      self.shouldExportMarkdownForCLI(action: arrival.action, target: arrival.target) {
                self.preferences.migrateExportFolderIfNeeded()
                var exportedNotes: [URL] = []
                for conversation in conversations {
                    if let notes = try? KnowledgeDelivery.deliver(
                        urls: conversation.urls,
                        folderPath: self.preferences.folderDeliveryPath,
                        subfolder: self.preferences.folderDeliverySubfolder,
                        chatName: conversation.name,
                        sceneName: context.scene?.name
                    ) {
                        for note in notes where !exportedNotes.contains(note) {
                            exportedNotes.append(note)
                        }
                    }
                }
                await self.forward(
                    arrival,
                    context: context,
                    pasteURLsOverride: exportedNotes.isEmpty ? nil : exportedNotes
                )
            } else {
                await self.deliver(arrival, askingNear: NSEvent.mouseLocation, context: context)
            }
            let outcomes = self.model.batchIDs(for: arrival.urls).compactMap { self.model.batch(id: $0)?.outcome }
            let success = !outcomes.isEmpty && outcomes.count == self.model.batchIDs(for: arrival.urls).count
                && outcomes.allSatisfy { $0.kind == .delivered && $0.at >= started }
            completion(success, outcomes.first(where: { $0.kind == .failed || $0.kind == .expired })?.detail)
        }
    }

    private func deliver(
        _ arrival: ArrivedBatch,
        askingNear pointer: NSPoint,
        context: SceneCoordinator.Selection
    ) async {
        if arrival.action == .folder || arrival.action == .haiyin {
            var resolvedContext = context
            switch await resolveExportChatName(
                for: arrival,
                detectedName: context.groupName,
                pointer: pointer
            ) {
            case .confirmed(let name):
                resolvedContext.groupName = name
            case .cancelled:
                model.recordFailure(L10n.text("已取消"), urls: arrival.urls)
                return
            case .expired:
                model.recordExpired(urls: arrival.urls)
                return
            }
            model.recordContext(
                chatName: resolvedContext.groupName,
                sceneID: resolvedContext.scene?.id,
                sceneName: resolvedContext.scene?.name,
                urls: arrival.urls
            )
            if arrival.action == .folder {
                await deliverToFolder(arrival, context: resolvedContext)
            } else {
                await deliverToHaiyin(arrival, context: resolvedContext)
            }
            return
        }

        model.recordContext(
            chatName: context.groupName,
            sceneID: context.scene?.id,
            sceneName: context.scene?.name,
            urls: arrival.urls
        )
        guard arrival.action == .custom, arrival.target == nil else {
            await forward(arrival, context: context)
            return
        }

        switch CustomForwardDecision.decide(targets: targets.orderedTargets) {
        case .none:
            fallBack(
                arrival,
                message: L10n.text("还没有添加自定义应用。"),
                action: ToastPresenter.Action(title: L10n.text("添加应用")) { [weak self] in
                    self?.openEntries?()
                }
            )
        case .single(let target):
            await forward(arrival, to: target, context: context)
        case .choose(let list):
            FilePasteboard.write(arrival.urls)
            let answer = await picker.choose(from: list) { size in
                FloatingCapsule.near(pointer, size: size)
            }
            switch answer {
            case .picked(let target):
                await forward(arrival, to: target, context: context)
            case .cancelled:
                model.recordFailure(L10n.text("已取消"), urls: arrival.urls)
            case .expired:
                model.recordExpired(urls: arrival.urls)
            }
        }
    }

    /// 导出到知识库 / 到海印处理落盘前，结合自动识别名、别名记忆与知识库已有目录算出建议名；
    /// 若开启「每次导出前确认会话名」，弹出确认浮窗并在确认后持久化记住别名映射。
    private func resolveExportChatName(
        for arrival: ArrivedBatch,
        detectedName: String?,
        pointer: NSPoint
    ) async -> ChatNameConfirmPanel.Answer {
        preferences.migrateExportFolderIfNeeded()
        let folderPath = preferences.folderDeliveryPath
        let subfolder = preferences.folderDeliverySubfolder
        let urls = arrival.urls
        let aliases = preferences.chatNameAliases

        let prepared: (folders: [KnowledgeBaseFolder], suggestion: ChatNameSuggestion, destinationLabel: String) =
            await Task.detached(priority: .userInitiated) {
                let folders = KnowledgeBaseFolders.list(folderPath: folderPath, subfolder: subfolder)
                let transcript = ChatNameResolver.firstTranscript(in: urls)
                let suggestion = ChatNameResolver.suggest(
                    detectedChatName: detectedName,
                    transcript: transcript,
                    existingFolders: folders,
                    aliases: aliases
                )
                let root = KnowledgeDelivery.rootDirectory(folderPath: folderPath, subfolder: subfolder)
                return (folders, suggestion, root.lastPathComponent)
            }.value

        guard preferences.confirmChatNameBeforeExport else {
            return .confirmed(prepared.suggestion.suggestedName)
        }

        let request = ChatNameConfirmPanel.Request(
            initialName: prepared.suggestion.suggestedName,
            matchedAliasFrom: prepared.suggestion.matchedAliasFrom,
            destinationLabel: prepared.destinationLabel,
            existingFolders: prepared.folders
        )
        let answer = await chatNameConfirmPanel.confirm(request) { size in
            FloatingCapsule.near(pointer, size: size)
        }
        if case .confirmed(let confirmedName) = answer {
            preferences.recordChatNameAlias(
                detected: prepared.suggestion.aliasSource,
                confirmed: confirmedName
            )
        }
        return answer
    }

    private func forward(
        _ arrival: ArrivedBatch,
        to target: ForwardTarget,
        context: SceneCoordinator.Selection
    ) async {
        targets.recordUse(target)
        await forward(
            ArrivedBatch(
                action: arrival.action,
                target: target,
                urls: arrival.urls,
                requestedAt: arrival.requestedAt,
                capturesGroupName: false
            ),
            context: context
        )
    }

    /// 导出微信聊天记录到 `<folder>/<subfolder>/<chatName>/<chatName>.md` 及 `attachments/`。
    private func deliverToFolder(
        _ arrival: ArrivedBatch,
        context: SceneCoordinator.Selection,
        folderPathOverride: String? = nil,
        subfolderOverride: String? = nil
    ) async {
        if folderPathOverride == nil { preferences.migrateExportFolderIfNeeded() }
        let folderPath = folderPathOverride ?? preferences.folderDeliveryPath
        let subfolder = subfolderOverride ?? preferences.folderDeliverySubfolder
        do {
            let notes = try KnowledgeDelivery.deliver(
                urls: arrival.urls,
                folderPath: folderPath,
                subfolder: subfolder,
                chatName: context.groupName,
                sceneName: context.scene?.name
            )
            model.recordDelivery(urls: arrival.urls, action: .folder)
            sceneCoordinator.advance(context)
            let folder = URL(fileURLWithPath: folderPath, isDirectory: true)
            await notifier.notify(savedTo: folder.lastPathComponent, revealing: notes)
        } catch {
            fallBack(
                arrival,
                message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            )
        }
    }

    func report(_ failure: ShareFailure) {
        toast.show(
            L10n.format("没能接住这次转发：%@", failure.message),
            symbol: "exclamationmark.triangle.fill",
            tone: .warning
        )
    }

    func notify(_ message: String, action: ToastPresenter.Action? = nil) {
        toast.show(message, symbol: "exclamationmark.triangle.fill", tone: .warning, action: action)
    }

    func dismissNotice() { toast.dismiss() }

    private func resolveBundleIdentifier(for action: ShareAction, target: ForwardTarget?) -> String? {
        if let target { return target.bundleIdentifier }
        if action.isCLIAgent {
            let configured = preferences.cliTerminalBundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            if !configured.isEmpty, InstalledApp.lookup(configured).isInstalled {
                return configured
            }
        }
        return action.installedTargetBundleIdentifier
    }

    private func shouldExportMarkdownForCLI(action: ShareAction, target: ForwardTarget?) -> Bool {
        action.isCLIAgent && preferences.cliExportMarkdownBeforePaste
    }

    private func exportMarkdownIfNeeded(
        for arrival: ArrivedBatch,
        context: SceneCoordinator.Selection,
        pasteURLsOverride: [URL]?
    ) -> [URL] {
        var pasteURLs = pasteURLsOverride ?? arrival.urls
        if pasteURLsOverride == nil,
           arrival.action.isCLIAgent,
           preferences.cliExportMarkdownBeforePaste {
            preferences.migrateExportFolderIfNeeded()
            if let notes = try? KnowledgeDelivery.deliver(
                urls: arrival.urls,
                folderPath: preferences.folderDeliveryPath,
                subfolder: preferences.folderDeliverySubfolder,
                chatName: context.groupName,
                sceneName: context.scene?.name
            ), !notes.isEmpty {
                pasteURLs = notes
            }
        }
        return pasteURLs
    }

    private func renderScenePrompt(
        scene: WeChatScene?,
        agent: AgentID?,
        context: SceneCoordinator.Selection
    ) -> String? {
        scene.flatMap { scene -> String? in
            if let agent, !scene.compatibleAgents.contains(agent) {
                return nil
            }
            return ScenePrompt.render(
                scene: scene,
                previousSummaryAt: context.previousSummaryAt,
                currentEnd: context.insights.end,
                skills: scene.effectiveSkillIDs.isEmpty
                    ? nil
                    : skills.promptContext(agent: agent)
            )
        }
    }

    /// 「到海印处理」：先照常存进 Markdown 知识库（`~/Documents/微信流/<聊天名>/`，不含原始 ZIP），
    /// 再把 `<聊天名>.md` 和本次新增附件的**长期路径**交给海印（`desk-cli inbox`），命令返回后这些文件原样保留。
    /// 选技能、定工作目录、写开场白、开会话、切前台全由海印做；微信流只交文件和聊天信息。
    /// 海印失败或超时：把知识库里的 `.md` 路径放进剪贴板兜底。
    private func deliverToHaiyin(
        _ arrival: ArrivedBatch,
        context: SceneCoordinator.Selection
    ) async {
        preferences.migrateExportFolderIfNeeded()
        // 只有 meta.json 放临时目录，命令返回后删；聊天文件都在知识库里长期保留。
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("wechatflow-haiyin-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        let urls = arrival.urls
        let groupName = context.groupName
        let folderPath = preferences.folderDeliveryPath
        let subfolder = preferences.folderDeliverySubfolder
        let prepared: Result<HaiyinHandoff, Error> = await Task.detached(priority: .userInitiated) {
            Result {
                try HaiyinHandoff.prepare(
                    urls: urls,
                    groupName: groupName,
                    folderPath: folderPath,
                    subfolder: subfolder,
                    staging: staging
                )
            }
        }.value

        let handoff: HaiyinHandoff
        switch prepared {
        case .success(let value):
            handoff = value
        case .failure(let error):
            fallBack(
                arrival,
                message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription,
                targetNameOverride: ShareAction.haiyin.targetDisplayName
            )
            return
        }
        let fallbackPlan = PastePlan.make(urls: handoff.markdownURLs, pathOnly: true, prompt: nil)

        // 技能、AI 和账号都改由海印收件面板每次选；底层仍固定传 `--agent claude` 兼容尚未更新的旧版海印，不再传 `--pick`。
        let evaluation = await deskCLIRunner.submitInbox(
            chat: handoff.chat,
            metaURL: handoff.metaURL,
            files: handoff.files
        )

        if evaluation.succeeded {
            model.recordDelivery(
                urls: arrival.urls,
                action: .haiyin,
                targetName: ShareAction.haiyin.targetDisplayName
            )
            var summary = DeskCLIBridge.successSummary(for: evaluation)
            let warnings = evaluation.result?.warnings ?? []
            if !warnings.isEmpty {
                summary += L10n.format("（提醒：%@）", warnings.joined(separator: "；"))
            }
            toast.show(
                summary,
                symbol: warnings.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                tone: warnings.isEmpty ? .positive : .warning
            )
            await notifier.notifyHaiyin(summary: summary)
            return
        }

        // 兜底：知识库里的 .md 路径放进剪贴板（临时导出马上就删）。
        let detail = evaluation.message?.trimmingCharacters(in: .whitespacesAndNewlines)
        let failureMessage: String
        if let detail, !detail.isEmpty {
            failureMessage = L10n.format("交给海印失败：%@（内容已放到剪贴板，可手动按 ⌘V 粘贴）", detail)
        } else {
            failureMessage = L10n.text("交给海印失败（内容已放到剪贴板，可手动按 ⌘V 粘贴）。")
        }
        fallBack(
            arrival,
            message: failureMessage,
            plan: fallbackPlan,
            targetNameOverride: ShareAction.haiyin.targetDisplayName
        )
        await notifier.notifyDeliveryFailed(
            targetName: ShareAction.haiyin.targetDisplayName,
            detail: detail
        )
    }

    private func forward(
        _ arrival: ArrivedBatch,
        context: SceneCoordinator.Selection,
        pasteURLsOverride: [URL]? = nil
    ) async {
        let action = arrival.action
        let target = arrival.target

        guard let bundleIdentifier = resolveBundleIdentifier(for: action, target: target) else {
            fallBack(arrival, message: L10n.text("这条转发没有指定目标 App。"))
            return
        }
        let resolvedApp = InstalledApp.lookup(bundleIdentifier)
        let name = target?.displayName ?? (action.isCLIAgent ? "\(action.targetDisplayName) (\(resolvedApp.name ?? bundleIdentifier))" : action.targetDisplayName)

        guard let applicationURL = AutoPaste.applicationURL(forBundleIdentifier: bundleIdentifier) else {
            fallBack(arrival, message: AutoPaste.Failure.notInstalled(name: name).localizedDescription)
            return
        }

        let isTerminal = ForwardTargets.terminalBundleIdentifiers.contains(bundleIdentifier)
        let configuredPathOnly = targets.pastesPathOnly(for: bundleIdentifier) ?? target?.pastesPathOnly ?? isTerminal
        let pathOnly = configuredPathOnly || isTerminal

        let pasteURLs = exportMarkdownIfNeeded(
            for: arrival,
            context: context,
            pasteURLsOverride: pasteURLsOverride
        )

        let agent = AgentID.matching(action) ?? AgentID.matching(bundleIdentifier: bundleIdentifier)
        let scenePrompt = renderScenePrompt(
            scene: context.scene,
            agent: agent,
            context: context
        )
        let plan = PastePlan.make(
            urls: pasteURLs,
            pathOnly: pathOnly,
            prompt: scenePrompt
        )
        writePasteboard(plan)

        authorization.refresh()
        guard authorization.isTrusted else {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            configuration.addsToRecentItems = false
            _ = try? await NSWorkspace.shared.openApplication(at: applicationURL, configuration: configuration)
            fallBack(
                arrival,
                message: pathOnly
                    ? L10n.format("路径已在剪贴板，去 %@ 按 ⌘V 就行。", name)
                    : L10n.format("文件已在剪贴板，去 %@ 按 ⌘V 就行。", name),
                action: ToastPresenter.Action(title: L10n.text("开启自动粘贴")) { [weak authorization] in
                    authorization?.guideIfNeeded()
                },
                plan: plan
            )
            return
        }

        do {
            try await AutoPaste.activateAndPaste(
                applicationAt: applicationURL,
                bundleIdentifier: bundleIdentifier,
                displayName: name,
                plan: plan
            )
            model.recordDelivery(
                urls: arrival.urls,
                action: action,
                targetName: target?.displayName
            )
            sceneCoordinator.advance(context)
            let missing = missingSkills(for: context.scene, agent: agent)
            if !missing.isEmpty {
                let names = missing.joined(separator: "、")
                toast.show(
                    L10n.format("场景「%@」引用的技能不可用：%@", context.scene?.name ?? "", names),
                    symbol: "puzzlepiece.extension.fill",
                    tone: .warning,
                    action: ToastPresenter.Action(title: L10n.text("查看技能")) { [weak self] in
                        self?.openSkills?()
                    }
                )
            }
        } catch {
            fallBack(
                arrival,
                message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription,
                plan: plan
            )
        }
    }

    private func missingSkills(
        for scene: WeChatScene?,
        agent: AgentID?
    ) -> [String] {
        guard let scene, let agent, !scene.effectiveSkillIDs.isEmpty else {
            return []
        }
        return scene.effectiveSkillIDs.compactMap { id in
            let resolved = skills.resolve(id, agent: agent)
            return resolved.mode == .missing ? resolved.displayName : nil
        }
    }

    private func writePasteboard(_ plan: [PastePayload]) {
        if let payload = PastePlan.manualPayload(plan) {
            FilePasteboard.write(payload)
        }
    }

    private func fallBack(
        _ arrival: ArrivedBatch,
        message: String,
        action: ToastPresenter.Action? = nil,
        plan: [PastePayload]? = nil,
        targetNameOverride: String? = nil
    ) {
        writePasteboard(plan ?? [.files(arrival.urls)])
        model.recordFailure(message, urls: arrival.urls, targetName: targetNameOverride ?? arrival.target?.displayName)
        toast.show(message, symbol: "exclamationmark.triangle.fill", tone: .warning, action: action)
    }
}
