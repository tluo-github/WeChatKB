import AppKit
import WeChatBridgeCore
import Foundation

/// Carries out what the user picked in the Share menu.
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
    private let toast = ToastPresenter()
    private let notifier: DeliveryNotifier
    private let picker = TargetPickerPanel()
    private var pending: Task<Void, Never>?

    init(
        model: AppModel,
        authorization: AccessibilityAuthorization,
        targets: ForwardTargets,
        preferences: Preferences,
        sceneCoordinator: SceneCoordinator,
        skills: SkillLibrary,
        notifier: DeliveryNotifier? = nil
    ) {
        self.model = model
        self.authorization = authorization
        self.targets = targets
        self.preferences = preferences
        self.sceneCoordinator = sceneCoordinator
        self.skills = skills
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
        case .folder, .codex, .claudeCode, .agy, .custom:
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
                    enabled: arrival.action != .folder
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

    /// Delivers a multi-batch collection to Markdown folder or a CLI/custom target.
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
            if scene != nil {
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
            } else if arrival.action.isCLIAgent,
                      self.shouldExportMarkdownForCLI(action: arrival.action, target: arrival.target) {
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
        model.recordContext(
            chatName: context.groupName,
            sceneID: context.scene?.id,
            sceneName: context.scene?.name,
            urls: arrival.urls
        )
        if arrival.action == .folder {
            await deliverToFolder(arrival, context: context)
            return
        }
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

    /// Exports WeChat archive(s) into `<folder>/<subfolder>/<chatName>/<chatName>.md`
    /// plus `attachments/` and `archives/`.
    private func deliverToFolder(
        _ arrival: ArrivedBatch,
        context: SceneCoordinator.Selection,
        folderPathOverride: String? = nil,
        subfolderOverride: String? = nil
    ) async {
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

        var pasteURLs = pasteURLsOverride ?? arrival.urls
        if pasteURLsOverride == nil,
           action.isCLIAgent,
           preferences.cliExportMarkdownBeforePaste {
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

        let agent = AgentID.matching(action) ?? AgentID.matching(bundleIdentifier: bundleIdentifier)
        let scenePrompt: String? = context.scene.flatMap { scene -> String? in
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
        let plan = PastePlan.make(
            urls: pasteURLs,
            pathOnly: pathOnly,
            prompt: scenePrompt
        )
        writePasteboard(plan)

        authorization.refresh()
        guard authorization.isTrusted else {
            // Even without Accessibility permission for automatic ⌘V, still
            // bring the target app (e.g. iTerm2) to the front so the user sees
            // an immediate effect and only needs to press ⌘V.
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
        plan: [PastePayload]? = nil
    ) {
        writePasteboard(plan ?? [.files(arrival.urls)])
        model.recordFailure(message, urls: arrival.urls, targetName: arrival.target?.displayName)
        toast.show(message, symbol: "exclamationmark.triangle.fill", tone: .warning, action: action)
    }
}
