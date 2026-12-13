import AppKit
import Carbon.HIToolbox
import InputMethodKit
import os
import ZhuyinEngine

final class IMKTextClient: TextClient {
    let input: IMKTextInput
    private var lastCaret = NSRect.zero

    init(_ input: IMKTextInput) { self.input = input }
    var markedRange: NSRange { input.markedRange() }
    var selectedRange: NSRange { input.selectedRange() }
    var bundleIdentifier: String { input.bundleIdentifier() ?? "" }
    // One query per adapter. Never retain a proxy, window title or document text in the session key.
    private(set) lazy var contextIdentifier: String? = {
        guard (input as? NSObjectProtocol)?.responds(to: #selector(IMKTextInput.uniqueClientIdentifierString)) == true
        else { return nil }
        return input.uniqueClientIdentifierString()
    }()
    var windowLevel: NSWindow.Level {
        NSWindow.Level(rawValue: max(NSWindow.Level.popUpMenu.rawValue, Int(input.windowLevel()) + 1))
    }

    func insertText(_ text: String, replacementRange: NSRange) {
        input.insertText(text, replacementRange: replacementRange)
    }

    func textBeforeInsertion(maxLength: Int) -> String? {
        let selection = input.selectedRange()
        guard selection.location != NSNotFound, selection.location < Int(Int32.max) else { return nil }
        guard selection.location > 0 else { return "" }
        let start = max(0, selection.location - maxLength)
        guard let text = input.attributedSubstring(from: NSRange(location: start, length: selection.location - start))?.string,
              text.utf16.count <= maxLength else { return nil }
        return text
    }

    func selectedText(maxLength: Int) -> String? {
        let selection = input.selectedRange()
        guard selection.location != NSNotFound, selection.length > 0, selection.length <= maxLength else { return nil }
        return input.attributedSubstring(from: selection)?.string
    }

    func setMarkedText(_ text: NSAttributedString, selectionRange: NSRange, replacementRange: NSRange) {
        input.setMarkedText(text, selectionRange: selectionRange, replacementRange: replacementRange)
    }

    /// Where the candidate window goes: a zero-width rectangle as tall as the line.  Sources, most reliable first:
    /// the attributes query at the composition start (answered by Cocoa and web-engine clients alike), the composed text's own
    /// rectangle, the selection, the last caret found for this client, and finally the mouse.  Rectangles returned
    /// through the client proxy can arrive garbled (subnormal numbers), so every one is checked before use.
    func caretRect(cursorIndex: Int) -> NSRect {
        let marked = markedRange
        var sources: [(String, NSRect)] = []
        // Index 0 is the start of the composition, the one index every client answers; the candidate window lines
        // up with it.  (Web-engine clients return nothing for an index at the end of the composition.)
        var line = NSRect.zero
        _ = input.attributes(forCharacterIndex: 0, lineHeightRectangle: &line)
        sources.append(("attributes", line.standardized))
        if marked.location != NSNotFound {
            let cursor = min(max(0, cursorIndex), marked.length)
            if cursor > 0 {
                let character = input.firstRect(forCharacterRange: NSRange(location: marked.location + cursor - 1, length: 1),
                                                actualRange: nil).standardized
                sources.append(("marked-before-caret", NSRect(x: character.maxX, y: character.minY, width: 0, height: character.height)))
            }
            let start = input.firstRect(forCharacterRange: NSRange(location: marked.location, length: 0), actualRange: nil)
            sources.append(("marked-start", start.standardized))
        }
        let selection = selectedRange
        if selection.location != NSNotFound {
            sources.append(("selection", input.firstRect(forCharacterRange: NSRange(location: selection.location, length: 0),
                                                          actualRange: nil).standardized))
        }
        let chosen = sources.first { valid($0.1) }
        Self.log.debug("caret \(self.bundleIdentifier, privacy: .private) cursor=\(cursorIndex) marked=\(marked.location),\(marked.length) chosen=\(chosen?.0 ?? "none", privacy: .public) \(sources.map { "\($0.0)=\(NSStringFromRect($0.1))" }.joined(separator: " "), privacy: .public)")
        if let chosen {
            lastCaret = chosen.1
            return chosen.1
        }
        if valid(lastCaret) { return lastCaret }
        let mouse = NSEvent.mouseLocation
        return NSRect(x: mouse.x, y: mouse.y - 10, width: 0, height: 20)
    }

    var hasInsertionPoint: Bool {
        if input.selectedRange().location != NSNotFound || input.markedRange().location != NSNotFound { return true }
        var line = NSRect.zero
        _ = input.attributes(forCharacterIndex: 0, lineHeightRectangle: &line)
        return valid(line.standardized)
    }

    private static let log = Logger(subsystem: "org.zhuyintype", category: "caret")

    /// A caret is a zero-width rectangle, so only the height must be positive — and plausible: a line between 4 and
    /// 400 points tall, on a screen, not the zero rectangle clients return when they cannot answer.
    private func valid(_ rect: NSRect) -> Bool {
        guard rect.origin.x.isFinite, rect.origin.y.isFinite, rect.width.isFinite, rect.height.isFinite,
              rect.width >= 0, rect.width < 10_000, rect.height >= 4, rect.height < 400,
              abs(rect.origin.x) >= 0.001 || abs(rect.origin.y) >= 0.001 else { return false }
        return NSScreen.screens.contains { $0.frame.insetBy(dx: -1, dy: -1).contains(NSPoint(x: rect.minX, y: rect.midY)) }
    }
}

/// One IMK client can represent several windows. Only its focused window can receive held key events.
struct PendingInput {
    struct Key {
        let keyCode: UInt16
        let modifiers: NSEvent.ModifierFlags
        let time: TimeInterval
        let text: String
    }
    private var queues: [Int: [Key]] = [:]
    private(set) var window = 0
    var hasKeys: Bool { queues[window] != nil }
    private var last: (code: UInt16, modifiers: NSEvent.ModifierFlags, time: TimeInterval, handled: Bool)?

    mutating func focus(window number: Int, isPrivate: Bool) {
        if isPrivate {
            queues.removeAll()
            last = nil
        }
        if window != max(0, number) {
            last = nil
            window = max(0, number)
        }
    }

    /// A proxy can re-send a keyDown. Zero timestamps do not identify a physical key press.
    func duplicate(_ event: NSEvent) -> Bool? {
        guard event.timestamp > 0, let last, last.code == event.keyCode, last.time == event.timestamp,
              last.modifiers == event.modifierFlags else { return nil }
        return last.handled
    }

    mutating func record(_ event: NSEvent, handled: Bool) {
        last = (event.keyCode, event.modifierFlags, event.timestamp, handled)
    }

    /// A plain Return confirms the pending composition. An app action (including a second Return)
    /// cannot be replayed asynchronously. Its caller delivers the pending spelling before passing it on.
    mutating func hold(_ event: NSEvent, isPrivate: Bool) -> Bool {
        guard !isPrivate, queues.values.reduce(0, { $0 + $1.count }) < 64,
              event.modifierFlags.isDisjoint(with: [.command, .control, .option, .capsLock]) else { return false }
        let text: String
        let input = KeyMapping.input(keyCode: event.keyCode, modifiers: event.modifierFlags)
        if input == .enter {
            guard let last = queues[window]?.last, !last.text.isEmpty,
                  KeyMapping.input(keyCode: last.keyCode, modifiers: last.modifiers) != nil else { return false }
            text = ""
        } else {
            // A keypad digit belongs to the app. Only queue it to preserve the order of earlier keys,
            // and never treat a following Return as confirmation of a digit that ended composition.
            guard input != nil || hasKeys, let characters = event.characters, !characters.isEmpty,
                  characters.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7f && $0.value < 0xf700 })
            else { return false }
            text = characters
        }
        queues[window, default: []].append(Key(keyCode: event.keyCode, modifiers: event.modifierFlags,
                                              time: event.timestamp, text: text))
        return true
    }

    mutating func take(isPrivate: Bool) -> [Key] {
        if isPrivate { queues.removeAll() }
        return queues.removeValue(forKey: window) ?? []
    }

    static func replay(_ keys: [Key], in core: ControllerCore) {
        for key in keys where !core.keyDown(keyCode: key.keyCode, modifiers: key.modifiers, time: key.time) && !key.text.isEmpty {
            core.client.insertText(key.text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
    }
}

@objc(ZhuyinInputController)
final class ZhuyinInputController: IMKInputController {
    private static weak var activeController: ZhuyinInputController?
    /// Every live controller, so EngineHost can tell whether anything is being composed.
    private static let controllers: NSHashTable<ZhuyinInputController> = {
        EngineHost.isComposing = { ZhuyinInputController.controllers.allObjects.contains { $0.core?.composer.isComposing == true } }
        return .weakObjects()
    }()
    private var core: ControllerCore?
    /// The EngineHost generation `core` was built from.
    private var coreGeneration = 0
    /// Keys typed while the engine was still loading (after a launch or an update), replayed once it is ready.
    private var pending = PendingInput()
    private var isPrivate: Bool { IsSecureEventInputEnabled() || QuickSettings.learningPaused }
    private var textClient: IMKTextClient?
    private var clientIdentity: ObjectIdentifier?
    private var observers: [NSObjectProtocol] = []
    private var active = false
    private var showModeToast = true
    private var loggedNotReady = false

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    override init!(server: IMKServer!, delegate: Any!, client inputClient: Any!) {
        super.init(server: server, delegate: delegate, client: inputClient)
        Self.controllers.add(self)
    }

    override func recognizedEvents(_ sender: Any!) -> Int {
        Int(NSEvent.EventTypeMask.keyDown.rawValue | NSEvent.EventTypeMask.flagsChanged.rawValue)
    }

    override func activateServer(_ sender: Any!) {
        guard bind(sender) else { return }
        if active, Self.activeController === self, core?.resumeMarkedComposition() == true { return }
        core?.endSession()
        core = nil
        Self.activeController = self
        active = true
        textClient?.input.overrideKeyboard(withKeyboardNamed: "com.apple.keylayout.ABC")
        installObservers()
        makeCoreIfReady()
        setPanelCallbacks()
        CandidatePanelController.shared.hide()
        SymbolPickerPanelController.shared.hide()
    }

    /// Keys come only to the controller of the focused text, so it owns the candidate window even when
    /// `activateServer` never ran for it: the input method restarted (an update) while the app kept focus.  Without
    /// this, typing and inline text work but the candidate window stays hidden.
    private func claimActive() {
        guard !active || Self.activeController !== self else { return }
        core?.composer.punctuationWidth = EngineHost.punctuationWidth
        core?.recorder?.settings.punctuationWidth = EngineHost.punctuationWidth.recordingValue
        EngineHost.logger.info("Claimed the candidate window for \(self.textClient?.bundleIdentifier ?? "?", privacy: .private) without activateServer")
        Self.activeController = self
        active = true
        installObservers()
        setPanelCallbacks()
    }

    override func deactivateServer(_ sender: Any!) {
        pending = PendingInput()
        core?.endSession()
        // Switching away is a natural moment to keep the statistics (written only if they changed).
        UsageStatsStore.shared.saveIfNeeded()
        active = false
        if Self.activeController === self {
            CandidatePanelController.shared.hide()
            SymbolPickerPanelController.shared.hide()
            ModeToast.shared.hide()
            QuickSettingsPanel.shared.hide()
            Self.activeController = nil
        }
    }

    override func commitComposition(_ sender: Any!) {
        // The client asks for this when the user clicks into the text or it moves the insertion point.
        flushBufferedKeys()
        core?.closeSymbolPicker()
        core?.commit()
        core?.breakContext()
        if Self.activeController === self {
            CandidatePanelController.shared.hide()
            QuickSettingsPanel.shared.hide()
        }
    }

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event else { return false }
        // The system may deliver the final Caps Lock flags after selecting its English input source.
        if event.type == .flagsChanged, !EngineHost.currentInputSourceIsOurs() { return false }
        guard bind(sender) else { return false }
        claimActive()
        if event.type == .keyDown {
            let privateInput = isPrivate
            pending.focus(window: event.windowNumber, isPrivate: privateInput)
            if let handled = pending.duplicate(event) { return handled }
            let handled = handleKeyDown(event)
            if !privateInput { pending.record(event, handled: handled) }
            return handled
        }
        guard event.type == .flagsChanged else { return false }
        if event.windowNumber > 0 {
            pending.focus(window: event.windowNumber, isPrivate: isPrivate)
            core?.noteWindow(pending.window)
        } else if isPrivate { pending.focus(window: pending.window, isPrivate: true) }
        return core?.flagsChanged(keyCode: event.keyCode, modifiers: event.modifierFlags,
                                  physicallyDown: KeyMapping.systemModifierIsDown(keyCode: event.keyCode),
                                  timestamp: event.timestamp) ?? false
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        replaceStaleCore()
        makeCoreIfReady()
        guard let core else {
            let english = EngineHost.lastEnglishMode ?? Preferences.shared.startInEnglish
            if EngineHost.isLoading, !english, pending.hold(event, isPrivate: isPrivate) { return true }
            flushBufferedKeys()
            if !loggedNotReady {
                EngineHost.logger.info("Engine not ready; passing session keys through")
                loggedNotReady = true
            }
            return false
        }
        if QuickSettingsPanel.shared.handle(keyCode: event.keyCode, modifiers: event.modifierFlags) { return true }
        let handled = core.keyDown(keyCode: event.keyCode, modifiers: event.modifierFlags, time: event.timestamp)
        EngineHost.restartIfIdle()
        Updater.shared.installIfIdle()
        UpdateNotice.shared.typed()
        return handled
    }

    override func menu() -> NSMenu! {
        let menu = NSMenu()
        // 快速設定: the switches, checked when on.
        let state = quickState()
        for item in QuickSettings.Item.allCases {
            let entry = menu.addItem(withTitle: item.title, action: #selector(toggleQuickSetting(_:)), keyEquivalent: "")
            entry.target = self
            entry.tag = item.rawValue
            entry.state = state.isOn(item) ? .on : .off
        }
        let clear = menu.addItem(withTitle: QuickSettings.Link.clearContext.title,
                                 action: #selector(clearContext(_:)), keyEquivalent: "")
        clear.target = self
        if QuickSettings.openSymbols != nil {
            let symbols = menu.addItem(withTitle: QuickSettings.Link.symbols.title, action: #selector(openSymbols(_:)),
                                       keyEquivalent: "")
            symbols.target = self
        }
        menu.addItem(.separator())
        for (title, action) in [("設定…", #selector(openSettings(_:))), ("自訂詞與學到的詞…", #selector(openWords(_:)))] {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
        }
        let wizard = menu.addItem(withTitle: "設定嚮導…", action: #selector(openWizard(_:)), keyEquivalent: "")
        wizard.target = self
        if WizardProgress.hasNewLessons {
            let tour = menu.addItem(withTitle: "新功能導覽…", action: #selector(openTour(_:)), keyEquivalent: "")
            tour.target = self
        }
        menu.addItem(.separator())
        let feedback = menu.addItem(withTitle: "回報問題…", action: #selector(openFeedback(_:)), keyEquivalent: "")
        feedback.target = self
        let about = menu.addItem(withTitle: "關於 ZhuyinType", action: #selector(openAbout(_:)), keyEquivalent: "")
        about.target = self
        return menu
    }

    @objc private func openSettings(_ sender: Any?) { SettingsWindowController.shared.show() }
    @objc private func openSymbols(_ sender: Any?) { QuickSettings.openSymbols?() }
    @objc private func clearContext(_ sender: Any?) { (Self.activeController ?? self).core?.clearRecentContext() }

    /// IMK hands menu actions a dictionary holding the item (`kIMKCommandMenuItemName`), or the item itself.
    @objc private func toggleQuickSetting(_ sender: Any?) {
        let item = (sender as? NSMenuItem) ?? ((sender as? [String: Any])?[kIMKCommandMenuItemName] as? NSMenuItem)
        guard let item, let setting = QuickSettings.Item(rawValue: item.tag) else { return }
        toggle(setting)
    }

    /// The switches as this field has them: 中／英 and 全形／半形 from its controller, the rest shared.
    private func quickState() -> QuickSettings.State {
        QuickSettings.State(english: core?.isEnglish ?? EngineHost.lastEnglishMode ?? Preferences.shared.startInEnglish,
                            halfWidth: (core?.composer.punctuationWidth ?? EngineHost.punctuationWidth) == .half,
                            simplified: Preferences.shared.outputScript == .simplified,
                            learningPaused: QuickSettings.learningPaused)
    }

    /// One switch of 快速設定 flipped, from the panel or the input menu.  Applies at once.
    private func toggle(_ item: QuickSettings.Item) {
        let state = quickState()
        switch item {
        case .english:
            if let core { core.setEnglish(!state.english) } else { EngineHost.lastEnglishMode = !state.english }
        case .halfWidth:
            let width: PunctuationWidth = state.halfWidth ? .full : .half
            if let core { core.setPunctuationWidth(width) } else { EngineHost.punctuationWidth = width }
        case .simplified:
            Preferences.shared.outputScript = state.simplified ? .traditional : .simplified
            showModeBadge()
        case .pauseLearning:
            QuickSettings.learningPaused.toggle()
            showModeBadge()
        }
    }

    /// The 中／简／英 badge by the caret, after a switch that changes it.
    private func showModeBadge() {
        guard active, Self.activeController === self, showModeToast, let client = textClient, let core else { return }
        ModeToast.shared.show(QuickSettings.modeLabel(english: core.isEnglish, script: Preferences.shared.outputScript),
                              caret: client.caretRect(cursorIndex: core.composer.presentation.cursor),
                              windowLevel: client.windowLevel)
    }

    private func showQuickSettings(caret: NSRect) {
        guard active, Self.activeController === self, let client = textClient else { return }
        ModeToast.shared.hide()
        let panel = QuickSettingsPanel.shared
        panel.state = { [weak self] in self?.quickState() ?? QuickSettings.State(english: false, halfWidth: false,
                                                                                 simplified: false, learningPaused: false) }
        panel.onToggle = { [weak self] in self?.toggle($0) }
        panel.onClearContext = { [weak self] in self?.core?.clearRecentContext() }
        panel.show(caret: caret, windowLevel: client.windowLevel)
    }
    @objc private func openWords(_ sender: Any?) { SettingsWindowController.shared.show(SettingsPlace(.words)) }
    @objc private func openAbout(_ sender: Any?) { SettingsWindowController.shared.show(SettingsPlace(.about)) }
    @objc private func openFeedback(_ sender: Any?) { SettingsWindowController.shared.show(Feedback.place) }
    @objc private func openWizard(_ sender: Any?) { WizardWindowController.shared.show(.quick) }
    @objc private func openTour(_ sender: Any?) {
        WizardWindowController.shared.show(.newSince(WizardProgress.seenVersion ?? "0"))
    }

    private func bind(_ sender: Any?) -> Bool {
        guard let input = (sender as? IMKTextInput) ?? client() else { return false }
        let identity = ObjectIdentifier(input as AnyObject)
        if identity != clientIdentity {
            // Held keys belong to the old client and must never reach the new one.
            pending = PendingInput()
            core?.endSession() // Finish against the old client before replacing its adapter.
            core = nil
            textClient = IMKTextClient(input)
            clientIdentity = identity
        }
        return true
    }

    /// Do not let a shortcut, a send action or a failed load overtake text already typed.
    private func flushBufferedKeys() {
        let text = pending.take(isPrivate: isPrivate).map(\.text).joined()
        if !text.isEmpty { textClient?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0)) }
    }

    /// After a reload, rebuild the core from the new engine and models once its composition is finished.
    private func replaceStaleCore() {
        guard let core, coreGeneration != EngineHost.generation, !core.composer.isComposing else { return }
        core.endSession()
        self.core = nil
    }

    private func makeCoreIfReady() {
        if let core {
            core.noteWindow(pending.window)
            if pending.hasKeys { PendingInput.replay(pending.take(isPrivate: isPrivate), in: core) }
            return
        }
        guard let engine = EngineHost.engine, let textClient else { return }
        coreGeneration = EngineHost.generation
        let preferences = Preferences.shared
        let core = ControllerCore(engine: engine, client: textClient, options: preferences.composerOptions,
                                  isEnglish: EngineHost.lastEnglishMode ?? preferences.startInEnglish,
                                  reranker: EngineHost.reranker, characterModel: EngineHost.characterModel)
        self.core = core
        core.composer.punctuationWidth = EngineHost.punctuationWidth
        core.punctuationWidthChanged = { [weak self, weak core] width in
            EngineHost.punctuationWidth = width
            guard let self, self.active, Self.activeController === self else { return }
            ScreenReader.announce(CandidateAnnouncer.punctuationWidth(half: width == .half))
            guard self.showModeToast, let client = self.textClient, let core else { return }
            ModeToast.shared.show(width == .half ? "半" : "全", caret: client.caretRect(cursorIndex: core.composer.presentation.cursor),
                                  windowLevel: client.windowLevel)
        }
        EngineHost.lastEnglishMode = core.isEnglish
        loggedNotReady = false
        core.addPhraseForm = { text in AddPhrasePanel.shared.show(text: text) }
        core.showPanel = { [weak self] list, preview, caret, notice, zhuyinHint in
            guard let self, self.active, Self.activeController === self, let client = self.textClient else { return }
            CandidatePanelController.shared.show(list: list, preview: preview, caret: caret,
                                                keys: self.core?.composer.options.selectionKeys ?? [],
                                                windowLevel: client.windowLevel, notice: notice, zhuyinHint: zhuyinHint,
                                                typedReading: self.core?.composer.presentation.typedReading)
        }
        core.quickSettingsRequested = { [weak self] caret in self?.showQuickSettings(caret: caret) }
        core.symbolSource = SymbolSources.app
        core.recentSymbols = RecentSymbols.shared
        core.showSymbolPicker = { [weak self] picker, caret in
            guard let self, self.active, Self.activeController === self, let client = self.textClient else { return }
            SymbolPickerPanelController.shared.show(picker, caret: caret, windowLevel: client.windowLevel)
        }
        core.hideSymbolPicker = { [weak self] in
            if let self, self.active, Self.activeController === self { SymbolPickerPanelController.shared.hide() }
        }
        core.listEdge = { [weak self] direction in
            if let self, self.active, Self.activeController === self { CandidatePanelController.shared.bounce(direction: direction) }
        }
        core.hidePanel = { [weak self] in
            if let self, self.active, Self.activeController === self { CandidatePanelController.shared.hide() }
        }
        core.modeChanged = { [weak self, weak core] english, caret in
            guard let self, let core, self.active, Self.activeController === self,
                  EngineHost.currentInputSourceIsOurs() else { return }
            // Caps Lock's badge is temporary; only the Shift-selected mode carries across fields.
            EngineHost.lastEnglishMode = core.isEnglish
            // VoiceOver hears the mode whether or not the badge shows.
            ScreenReader.announce(CandidateAnnouncer.mode(english: english))
            guard self.showModeToast, let client = self.textClient else { return }
            ModeToast.shared.show(english ? "英" : QuickSettings.modeLabel(english: false, script: core.outputScript),
                                  caret: caret, windowLevel: client.windowLevel)
        }
        refreshPreferences()
        core.noteWindow(pending.window)
        PendingInput.replay(pending.take(isPrivate: isPrivate), in: core)
    }

    private func refreshPreferences() {
        let p = Preferences.shared
        showModeToast = p.showModeToast
        core?.usesPrecedingText = p.usesPrecedingText
        core?.usesRecentCommits = p.usesRecentCommits
        core?.automaticEnglish = p.automaticEnglish
        core?.composer.setEnglishNames(p.automaticEnglish ? p.englishNames : [])
        core?.outputScript = p.outputScript
        core?.shortcuts = Dictionary(p.activeBindings.flatMap { command, list in list.map { ($0, command) } },
                                     uniquingKeysWith: { first, _ in first })
        core?.disabledFeatures = p.disabledKeyFeatures
        core?.showCorrections = p.showCorrections
        if let core, p.recordsUsageStats {
            core.stats = core.stats ?? UsageStatsObserver(store: UsageStatsStore.shared)
        } else {
            core?.stats = nil
        }
        EngineHost.engine?.fuzzySounds = p.fuzzySounds
        EngineHost.engine?.readingChannelEnabled = p.readingChannel
        core?.update(options: p.composerOptions, shiftToggle: p.shiftToggle, popupCompositionApps: p.popupCompositionApps)
        if let core, p.recordsCorrections {
            let recorder = core.recorder ?? CorrectionRecorder { CorrectionLog.shared.append($0) }
            recorder.recordsContext = p.recordsCorrectionContext
            recorder.settings = p.correctionSettings
            core.recorder = recorder
        } else {
            core?.recorder = nil
        }
    }

    private func setPanelCallbacks() {
        CandidatePanelController.shared.onZhuyin = { [weak self] in
            guard let self, self.active, Self.activeController === self, Preferences.shared.isEnabled(.zhuyinRowClick) else { return }
            self.core?.selectZhuyin()
        }
        CandidatePanelController.shared.onSingleCharacter = { [weak self] in
            guard let self, self.active, Self.activeController === self else { return }
            self.core?.toggleSingleCharacter()
        }
        CandidatePanelController.shared.onCorrections = { [weak self] in
            guard let self, self.active, Self.activeController === self else { return }
            self.core?.toggleCorrections()
        }
        CandidatePanelController.shared.onSelect = { [weak self] index in
            guard let self, self.active, Self.activeController === self else { return }
            self.core?.selectCandidate(at: index)
        }
        CandidatePanelController.shared.onMenu = { [weak self] index, event, view in
            guard let self, self.active, Self.activeController === self, let core = self.core else { return }
            WordActionMenu.show(for: core, index: index, event: event, view: view)
        }
        CandidatePanelController.shared.onNotice = { [weak self] in
            guard let self, self.active, Self.activeController === self else { return }
            self.core?.undoWordAction()
        }
        CandidatePanelController.shared.onPage = { [weak self] direction in
            guard let self, self.active, Self.activeController === self else { return }
            _ = self.core?.handle(direction < 0 ? .pageUp : .pageDown)
        }
        SymbolPickerPanelController.shared.onPick = { [weak self] index in
            guard let self, self.active, Self.activeController === self else { return }
            self.core?.pickSymbol(at: index)
        }
        SymbolPickerPanelController.shared.onTab = { [weak self] index in
            guard let self, self.active, Self.activeController === self else { return }
            self.core?.selectSymbolCategory(index)
        }
        SymbolPickerPanelController.shared.onScroll = { [weak self] rows in
            guard let self, self.active, Self.activeController === self else { return }
            self.core?.scrollSymbols(rows: rows)
        }
    }

    private func installObservers() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: Preferences.didChange, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.active else { return }
            self.refreshPreferences()
        })
        observers.append(center.addObserver(forName: QuickSettings.didChange, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.active else { return }
            if self.isPrivate { self.pending.focus(window: self.pending.window, isPrivate: true) }
            self.core?.learningPauseChanged()
        })
        observers.append(center.addObserver(forName: EngineHost.startupFailed, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.active, Self.activeController === self else { return }
            self.flushBufferedKeys()
        })
        observers.append(center.addObserver(forName: EngineHost.didLoad, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.active, Self.activeController === self else { return }
            self.replaceStaleCore()
            self.makeCoreIfReady()
        })
    }
}
