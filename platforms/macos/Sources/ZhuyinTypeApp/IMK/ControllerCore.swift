import AppKit
import Carbon.HIToolbox
import ZhuyinEngine

protocol TextClient: AnyObject {
    func insertText(_ text: String, replacementRange: NSRange)
    func setMarkedText(_ text: NSAttributedString, selectionRange: NSRange, replacementRange: NSRange)
    var markedRange: NSRange { get }
    var selectedRange: NSRange { get }
    var bundleIdentifier: String { get }
    /// Opaque text-input session ID. A missing ID never authorizes sharing text with another controller.
    var contextIdentifier: String? { get }
    func caretRect(cursorIndex: Int) -> NSRect
    /// Whether the focus is a place to type: the app reports a selection, a composition or the caret's line.  False in
    /// games and other windows without a text field, where Shift is not a mode switch.
    var hasInsertionPoint: Bool { get }
    /// Up to `maxLength` UTF-16 units of the document before the insertion point; "" at its start, nil when the app
    /// does not say.
    func textBeforeInsertion(maxLength: Int) -> String?
    /// The selected text, when it is at most `maxLength` UTF-16 units; nil when nothing is selected or the app does
    /// not say.
    func selectedText(maxLength: Int) -> String?
}

extension TextClient {
    var contextIdentifier: String? { nil }
    func selectedText(maxLength: Int) -> String? { nil }
}

final class ControllerCore {
    let composer: Composer
    let client: TextClient
    private(set) var isEnglish: Bool
    var shiftToggle: ShiftToggle = .both
    var popupCompositionApps: [String] = []
    var showPanel: ((CandidateList?, String?, NSRect, String?, String?) -> Void)?
    var hidePanel: (() -> Void)?
    /// Opens the 加入自訂詞 form with the app's selected text (nil: nothing usable was selected).
    var addPhraseForm: ((String?) -> Void)?
    var modeChanged: ((Bool, NSRect) -> Void)?
    var punctuationWidthChanged: ((PunctuationWidth) -> Void)?
    /// The 開啟快速設定 shortcut was pressed (in Chinese or English mode), with the caret.
    var quickSettingsRequested: ((NSRect) -> Void)?
    /// 「繁／簡」: 簡體 converts what reaches the app and the candidate window, never what the engine sees.
    var outputScript: OutputScript = .traditional {
        didSet { if outputScript != oldValue { lastMark = nil; render() } }
    }
    /// 「記錄改字」 when it is on: observes keys, clicks and commits, never changes what happens.
    var recorder: CorrectionRecorder? {
        didSet { recorder?.settings.punctuationWidth = composer.punctuationWidth.recordingValue }
    }
    /// 「記錄使用統計」 when it is on: counts keys, picks and corrections, and times each key.  Never changes anything.
    var stats: UsageStatsObserver?
    /// Optional key features turned off on the 快捷鍵 page; their keys go to the app.
    var disabledFeatures: Set<KeyFeature> = []
    /// The sentence shown has a typing correction (as last chosen by the reranker).
    private(set) var shownCorrected = false
    /// 「標示自動修正」: characters shown through an automatic correction get a dotted accent underline.
    var showCorrections = true {
        didSet { if showCorrections != oldValue { lastMark = nil } }
    }
    /// When the last word action from the candidate window was done; ⌃Z and a click on the notice undo it for
    /// `wordUndoSeconds` while the composition is still there (ControllerCore+WordActions.swift).
    var wordActionTime: Date?
    /// Whether the list was open at the last render, to count list openings for the word-action hint.
    var listWasOpen = false
    /// Where the word-action hint counts list openings: the app's settings; the wizard's practice field keeps its
    /// own, so practising never writes the user's settings.
    var hintStorage: SettingsStorage = UserDefaults.standard
    /// 符號與 Emoji (ControllerCore+Symbols.swift): the symbols, nil when the engine has none; the open picker, which
    /// gets every key while it is open; where it was opened.
    var symbolSource: SymbolSource?
    var recentSymbols: RecentSymbols?
    var symbolPicker: SymbolPicker?
    var symbolCaret = NSRect.zero
    var showSymbolPicker: ((SymbolPicker, NSRect) -> Void)?
    var hideSymbolPicker: (() -> Void)?

    private struct Mark: Equatable {
        var text: String
        var cursor: Int
        var clauses: [Range<Int>]
        var focus: Int?
        var target: Int?
        var corrections: [Range<Int>] = []
    }
    private var lastMark: Mark?
    private var heldShifts: Set<UInt16> = []
    private var shiftTap: (key: UInt16, time: TimeInterval)?
    private var rendering = false
    private let insertionRange = NSRange(location: NSNotFound, length: 0)

    /// The text before the insertion point as far as the input method knows it, which the reranker reads: the app's own
    /// text when a composition starts, otherwise what was committed in this input session within `contextWindow`.
    private(set) var recentText = ""
    /// What a full composition committed by itself during the key being handled, not yet inserted: the models read it
    /// after `recentText` while the rest is converted again.  Empty under secure input.
    private var sentDuringKey = ""
    /// The composition encountered secure input (the composer's `learningSuspended`, kept here so the commit
    /// listener need not ask the composer while it is busy).
    private var secureComposition = false
    /// The text before the composition, as the models read it.
    private var modelContext: String { recentText + sentDuringKey }
    /// Read the app's text before the insertion point and remember commits per input session (a setting).
    var usesPrecedingText = true {
        didSet { if oldValue && !usesPrecedingText { disableCachedContext() } }
    }
    /// With this switch off, use only the visible document, never prior messages from an empty input field.
    var usesRecentCommits = true {
        didSet { if oldValue && !usesRecentCommits { disableCachedContext() } }
    }
    private func disableCachedContext() {
        Self.appContext.removeAll()
        recentText = ""
        sentDuringKey = ""
        breakContext()
    }
    /// How long what was committed in an input session stays context once typing there stops.
    static let contextWindow: TimeInterval = 60
    /// Characters read from the app before the insertion point, and kept as context: the character model reads up to
    /// 255, the reranker its last 24.
    static let contextRead = 128
    static let contextKept = 255
    /// Include the window when reported. A client may own several windows. Neither ID is a chat channel ID.
    private struct ContextKey: Hashable {
        let app: String
        let session: String
        let window: Int
    }
    private var windowNumber = 0
    private let fallbackSession = UUID().uuidString
    private var contextKey: ContextKey {
        let id = client.contextIdentifier ?? ""
        return ContextKey(app: client.bundleIdentifier, session: id.isEmpty ? fallbackSession : id, window: windowNumber)
    }
    private static var appContext: [ContextKey: (text: String, time: Date)] = [:]

    func noteWindow(_ number: Int) {
        guard max(0, number) != windowNumber else { return }
        // The previous window already owns its marked text. Do not insert it into the new client.
        if composer.isComposing {
            composer.reset()
            lastMark = nil
            hidePanel?()
        }
        closeSymbolPicker()
        heldShifts.removeAll()
        shiftTap = nil
        windowNumber = max(0, number)
        recentText = ""
        sentDuringKey = ""
        breakContext()
    }

    /// Clear only transient context. The next composition may still read the current document.
    func clearRecentContext() {
        Self.appContext.removeValue(forKey: contextKey)
        recentText = ""
        sentDuringKey = ""
        breakContext()
        if composer.isComposing { render() }
    }
    var now: () -> Date = Date.init
    var automaticEnglish = true {
        didSet { if automaticEnglish != oldValue { composer.setAutomaticEnglish(automaticEnglish) } }
    }

    init(engine: Engine, client: TextClient, options: ComposerOptions, isEnglish: Bool,
         reranker: NeuralReranker? = nil, characterModel: SyllableScorer? = nil) {
        self.composer = Composer(engine: engine, options: options)
        self.composer.punctuationWidth = .full
        self.composer.setAutomaticEnglish(true)
        self.client = client
        self.isEnglish = isEnglish
        // A full composition commits its head before converting the rest: the head is text before the rest.
        composer.commitListener = { [weak self] text in
            guard let self, !self.secureComposition else { return }
            self.sentDuringKey += text
        }
        if let characterModel {
            composer.characterWeight = SyllableScorer.appWeight
            composer.characterScorer = { [weak self] syllables, candidates in
                characterModel.scores(context: self?.modelContext ?? "", syllables: syllables.map {
                    SyllableScorer.Syllable(base: $0.base, tone: $0.tone, costBucket: $0.costBucket, implicit: $0.implicit)
                }, candidates: candidates)
            }
        }
        if let reranker {
            composer.rerankingCount = reranker.candidateCount
            composer.reranker = { [weak self] sentences in
                let index = reranker.choose(sentences, context: self?.modelContext ?? "")
                let shown = sentences.indices.contains(index) ? sentences[index] : sentences.first
                self?.shownCorrected = shown?.corrected ?? false
                return index
            }
            composer.candidateScorer = { [weak self] before, candidates in
                reranker.candidateScores(context: (self?.modelContext ?? "") + before, candidates: candidates)
            }
        }
    }

    private var capsLock = false
    /// Rebindable shortcuts, by key.
    /// A key that pages or moves through the open list stopped at its end (1: past the last, -1: before the first).
    var listEdge: ((Int) -> Void)?
    var shortcuts: [Shortcut: ShortcutCommand] = Dictionary(
        ShortcutCommand.defaultBindings.flatMap { command, list in list.map { ($0, command) } }, uniquingKeysWith: { first, _ in first })

    func update(options: ComposerOptions, shiftToggle: ShiftToggle, popupCompositionApps: [String]) {
        composer.options = options
        self.shiftToggle = shiftToggle
        self.popupCompositionApps = popupCompositionApps
        shiftTap = nil
        render()
    }

    @discardableResult
    func keyDown(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, time: TimeInterval? = nil) -> Bool {
        shiftTap = nil
        guard !rendering else { return false }
        if let handled = symbolKey(keyCode: keyCode, modifiers: modifiers) { return handled }
        // 快速設定 opens in English mode too: it is one way back to Chinese.
        if let quickSettingsRequested, let shortcut = Shortcut(keyCode: keyCode, modifiers: modifiers),
           shortcuts[shortcut] == .quickSettings {
            quickSettingsRequested(client.caretRect(cursorIndex: composer.presentation.cursor))
            return true
        }
        guard !isEnglish else { return false }
        // With 「Caps Lock 打英文」 off, Caps Lock does not change what the keys type.
        let modifiers = disabledFeatures.contains(.capsLockEnglish) ? modifiers.subtracting(.capsLock) : modifiers
        // Caps Lock types English, every key of it, until it is released; what was being composed is kept.
        if modifiers.contains(.capsLock) {
            commit()
            breakContext()
            return false
        }
        // The numeric keypad picks from an open list, as the row's own 選字鍵 does (learned and counted the same).
        if let row = keypadRow(keyCode: keyCode, modifiers: modifiers) {
            if let key = row.key { handle(.char(key), time: time) }
            return true
        }
        if let shortcut = Shortcut(keyCode: keyCode, modifiers: modifiers), let command = shortcuts[shortcut] {
            if let action = command.candidateAction { return wordAction(action) }
            if command == .addSelectedText { return addSelectedText() }
            if let input = command.input { return handle(input, time: time) }
            if command == .togglePunctuationWidth { return togglePunctuationWidth() }
            if command == .symbolPicker { return false }
            return neighbour(command == .nextCharacter ? 1 : -1, time: time)
        }
        if isUndoKey(keyCode: keyCode, modifiers: modifiers), wordUndoOffered { return undoWordAction() }
        // A command's input comes only through its shortcut; its old default key, now unbound, is the app's.
        guard let key = KeyMapping.input(keyCode: keyCode, modifiers: modifiers),
              !ShortcutCommand.commandInputs.contains(key), !turnedOff(key) else {
            commit()
            breakContext()
            return false
        }
        return handle(key, time: time)
    }

    /// What the keypad's 1–9 pick from the open list, whatever the 選字鍵 are; `key` is nil past the page's last row.
    /// Nil: no list to pick from, the digit is the app's.
    func keypadRow(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> (key: Character?, index: Int)? {
        guard let number = KeyMapping.keypadNumber(keyCode: keyCode, modifiers: modifiers),
              let list = composer.presentation.candidates, !list.passive, !list.items.isEmpty else { return nil }
        let index = list.page * list.pageSize + number - 1
        let keys = composer.options.selectionKeys
        let exists = number <= list.pageSize && list.items.indices.contains(index) && keys.indices.contains(number - 1)
        return (exists ? keys[number - 1] : nil, index)
    }

    @discardableResult
    func togglePunctuationWidth() -> Bool {
        guard !rendering, !isEnglish else { return false }
        composer.togglePunctuationWidth()
        recorder?.punctuationWidthChanged(to: composer.punctuationWidth, presentation: composer.presentation,
                                         secure: composer.learningSuspended || learnsNothing)
        punctuationWidthChanged?(composer.punctuationWidth)
        return true
    }

    /// ⌃ and ⌥ symbol keys whose feature is off go to the app.
    private func turnedOff(_ key: KeyInput) -> Bool {
        switch key {
        case .controlChar: return disabledFeatures.contains(.controlPunctuation)
        case .printed: return disabledFeatures.contains(.optionSymbols)
        default: return false
        }
    }

    @discardableResult
    func handle(_ key: KeyInput, time: TimeInterval? = nil) -> Bool {
        guard !rendering else { return false }
        if !composer.isComposing, Self.startsComposition(key) { prepareContext() }
        else { suspendIfPrivate() }
        // With 「送出後刪掉重打」 off, ⌫ on sent text is an ordinary key for the app: the next composition starts a
        // sentence and nothing is learned from retyping.
        if key == .backspace, !composer.isComposing, disabledFeatures.contains(.deleteAfterCommit) { composer.breakContext() }
        let started = stats == nil ? 0 : DispatchTime.now().uptimeNanoseconds
        let before = composer.presentation
        let candidate = recorder?.candidate(for: .key(key, time: time), composer: composer,
                                             secure: composer.learningSuspended || learnsNothing)
        let result = time.map { composer.handle(key, at: $0) } ?? composer.handle(key)
        if let move = Self.listMove(key, vertical: composer.options.verticalList), let old = before.candidates,
           let new = composer.presentation.candidates, old.items.count == new.items.count, old.pageSize == new.pageSize,
           move.page ? old.page == new.page : old.selection == new.selection {
            listEdge?(move.direction)
        }
        let commit = preservingVisibleSuffix(result.commit, visible: before.text)
        render(commit: commit)
        let latency = stats == nil ? nil : DispatchTime.now().uptimeNanoseconds - started
        observe(.key(key, time: time), before: before, commit: commit, handled: result.handled, latency: latency,
                candidate: candidate)
        if !result.handled {
            // Keys the app receives extend or trim the text before the insertion point.  Others (arrows, shortcuts)
            // may move it; the next composition reads the app again, or the remembered text ages out.
            switch key {
            case .backspace: remember { String($0.dropLast()) }
            case .space: remember { $0.isEmpty ? "" : $0 + " " }
            case .enter, .shiftEnter: remember { $0.isEmpty ? "" : $0 + "\n" }
            default: break
            }
        }
        return result.handled
    }

    /// 改前一個字／改後一個字: with the list open, the list moves to the neighbouring character in the same mode.  A
    /// vertical list does it with ← →; a horizontal one uses ← → for the highlight, so the list is closed, the cursor
    /// moved and the list opened again.  With no list the key is ← or →: it moves the cursor, or goes to the app.
    private func neighbour(_ delta: Int, time: TimeInterval?) -> Bool {
        let arrow: KeyInput = delta < 0 ? .left : .right
        guard let list = composer.presentation.candidates, !composer.options.verticalList else { return handle(arrow, time: time) }
        let reopen: KeyInput = list.singleCharacter ? .shiftDown : list.tolerant == true ? .shiftUp : .down
        suspendIfPrivate()
        _ = composer.handle(.escape)
        _ = composer.handle(arrow)
        _ = composer.handle(reopen)
        render()
        return true
    }

    /// How `key` moves through an open list, for keys that stop at its ends: the direction (1 on, -1 back) and whether
    /// it turns pages (or moves the highlight); nil for other keys.  Space goes round to the first page, so it never stops.
    static func listMove(_ key: KeyInput, vertical: Bool) -> (direction: Int, page: Bool)? {
        switch key {
        case .tab, .pageDown: return (1, true)
        case .shiftTab, .pageUp: return (-1, true)
        case .down: return (1, !vertical)
        case .up: return (-1, !vertical)
        case .right where !vertical: return (1, false)
        case .left where !vertical: return (-1, false)
        default: return nil
        }
    }

    private static func startsComposition(_ key: KeyInput) -> Bool {
        switch key {
        case .char, .shiftedChar, .printed, .controlChar: return true
        default: return false
        }
    }

    /// Before a composition starts: the app's text before the insertion point, or what was committed in this input session
    /// recently.  The composer continues its last words; the reranker reads all of it.
    private func prepareContext() {
        // Secure input (a password field, or an app protecting what is typed): no text is read or remembered, and
        // nothing is learned from this composition.
        secureComposition = learnsNothing
        composer.learningSuspended = secureComposition
        if secureComposition || !usesPrecedingText {
            recentText = ""
            sentDuringKey = ""
            Self.appContext.removeValue(forKey: contextKey)
            composer.breakContext()
            return
        }
        let time = now()
        Self.appContext = Self.appContext.filter { (0...Self.contextWindow).contains(time.timeIntervalSince($0.value.time)) }
        let key = contextKey
        let saved = usesRecentCommits ? Self.appContext[key] : nil
        let before = client.textBeforeInsertion(maxLength: Self.contextRead) ?? ""
        guard let joined = Self.joinedContext(saved?.text ?? "", before) else {
            // A different visible prefix can mean the user changed conversations within one input session.
            // Discard the stale fallback too, so it cannot reappear when the new field becomes empty.
            Self.appContext.removeValue(forKey: key)
            recentText = String(before.suffix(Self.contextKept))
            breakContext()
            composer.setPrecedingText(recentText)
            return
        }
        recentText = String(joined.suffix(Self.contextKept))
        // A single Return often sends a chat message. Keep its boundary for the neural models, but let
        // the word history continue. A blank line, punctuation or space still starts a new sentence.
        if let saved, saved.text.hasSuffix("\n"), recentText.hasSuffix(saved.text) {
            composer.setPrecedingText(String(recentText.dropLast()))
        } else {
            composer.setPrecedingText(recentText)
        }
    }

    /// The same text may be both a recent commit and the app's document; include their overlap only once.
    private static func joinedContext(_ recent: String, _ before: String) -> String? {
        if recent.isEmpty || before.hasSuffix(recent) { return before }
        if before.isEmpty || recent.hasSuffix(before) { return recent }
        // A web client may still report the previous message before it clears its field.
        if recent.hasSuffix("\n") {
            let sent = recent.dropLast()
            if sent.hasSuffix(before) { return recent }
            if before.hasSuffix(sent) { return before + "\n" }
        }
        for length in stride(from: min(recent.count, before.count), through: 1, by: -1) {
            if recent.suffix(length) == before.prefix(length) { return recent + before.dropFirst(length) }
        }
        return nil
    }

    private func observe(_ input: CorrectionRecorder.Input, before: Presentation, commit: String?, handled: Bool,
                         latency: UInt64? = nil, candidate: CandidateDetails? = nil) {
        guard recorder != nil || stats != nil else { return }
        let secure = composer.learningSuspended || learnsNothing
        recorder?.observe(input, before: before, after: composer.presentation, commit: commit, handled: handled,
                          options: composer.options, secure: secure, candidate: candidate, context: recentText)
        stats?.observe(input, before: before, after: composer.presentation, commit: commit, handled: handled,
                       options: composer.options, secure: secure, corrected: shownCorrected, latency: latency)
        if composer.presentation.isEmpty { shownCorrected = false }
    }

    /// Whether the system's secure event input is on; a closure so the self-test can switch it.
    var secureInput: () -> Bool = { IsSecureEventInputEnabled() }
    /// 暫停學習 (快速設定); a closure so the self-test can switch it.  In memory only (`QuickSettings`).
    var learningPaused: () -> Bool = { QuickSettings.learningPaused }
    /// Secure input or 暫停學習: typing works, but no text is read or remembered, nothing is learned and no correction
    /// is recorded — what a private field gets on Linux and Windows.
    var learnsNothing: Bool { secureInput() || learningPaused() }

    /// 暫停學習 was switched: a composition already started stops learning at once; resuming applies from the next one.
    func learningPauseChanged() {
        suspendIfPrivate()
    }

    /// Secure input can start between keystrokes. Suspend before the engine learns from a pick or commit,
    /// and keep the whole composition private even if secure input ends before it is sent.
    private func suspendIfPrivate() {
        guard !secureComposition, learnsNothing else { return }
        secureComposition = true
        composer.learningSuspended = true
        recentText = ""
        sentDuringKey = ""
        Self.appContext.removeValue(forKey: contextKey)
        breakContext()
    }

    /// 中／英 from 快速設定 or the input menu; like a Shift tap, the composition is sent first.
    func setEnglish(_ english: Bool) {
        guard !rendering, english != isEnglish else { return }
        commit()
        isEnglish = english
        breakContext()
        modeChanged?(isEnglish, client.caretRect(cursorIndex: 0))
    }

    /// 全形／半形 from 快速設定 or the input menu (in English mode too: it is kept for when Chinese resumes).
    func setPunctuationWidth(_ width: PunctuationWidth) {
        guard !rendering, composer.punctuationWidth != width else { return }
        composer.togglePunctuationWidth()
        recorder?.punctuationWidthChanged(to: composer.punctuationWidth, presentation: composer.presentation,
                                         secure: composer.learningSuspended || learnsNothing)
        punctuationWidthChanged?(composer.punctuationWidth)
    }

    /// What the app and the candidate window show for engine text.
    private func shown(_ text: String) -> String { outputScript == .simplified ? simplified(text) : text }
    private func shown(_ list: CandidateList?) -> CandidateList? {
        guard outputScript == .simplified, var list else { return list }
        list.items = list.items.map { item in
            var item = item
            item.text = simplified(item.text)
            return item
        }
        return list
    }

    /// Apply edits to this app's own commits only. The document read by prepareContext may contain text
    /// from someone else, and must not follow the user into another field.
    private func remember(_ edit: (String) -> String) {
        guard !secureComposition, !learnsNothing, usesPrecedingText else {
            recentText = ""
            Self.appContext.removeValue(forKey: contextKey)
            return
        }
        let key = contextKey
        let time = now()
        guard usesRecentCommits else {
            Self.appContext.removeValue(forKey: key)
            recentText = composer.isComposing ? String(edit(recentText).suffix(Self.contextKept)) : ""
            return
        }
        let saved = Self.appContext[key].flatMap { entry in
            (0...Self.contextWindow).contains(time.timeIntervalSince(entry.time)) ? entry.text : nil
        } ?? ""
        let committed = String(edit(saved).suffix(Self.contextKept))
        if !key.app.isEmpty { Self.appContext[key] = committed.isEmpty ? nil : (committed, time) }
        // Auto-committing a head must not discard the document while the rest is still being composed.
        recentText = composer.isComposing ? String(edit(recentText).suffix(Self.contextKept)) : committed
    }

    func selectCandidate(at index: Int) {
        guard !rendering, let list = composer.presentation.candidates,
              list.items.indices.contains(index) else { return }
        suspendIfPrivate()
        let before = composer.presentation
        let candidate = recorder?.candidate(for: .click(index: index), composer: composer,
                                             secure: composer.learningSuspended || learnsNothing)
        let result = composer.selectCandidate(at: index)
        let commit = preservingVisibleSuffix(result.commit, visible: before.text)
        render(commit: commit)
        observe(.click(index: index), before: before, commit: commit, handled: true, candidate: candidate)
    }

    /// The candidate window switches between every span from the target and its single character (Shift-↓).
    func toggleSingleCharacter() {
        guard !rendering, composer.presentation.candidates != nil else { return }
        _ = handle(.shiftDown)
    }

    /// The candidate window switches between words for the keys as typed and typing corrections.
    func toggleCorrections() {
        guard !rendering else { return }
        suspendIfPrivate()
        let before = composer.presentation
        composer.toggleCorrections()
        render()
        observe(.toggleCorrections, before: before, commit: nil, handled: true)
    }

    func selectZhuyin() {
        guard composer.presentation.zhuyinHint != nil else { return }
        _ = handle(.char("`"))
    }

    // Side-specific state rejects aggregate-only synthetic events; remembered state rejects duplicates.
    @discardableResult
    func flagsChanged(keyCode: UInt16, modifiers: NSEvent.ModifierFlags,
                      physicallyDown: Bool, timestamp: TimeInterval) -> Bool {
        guard !rendering else { return false }
        if keyCode == 57 {
            shiftTap = nil
            heldShifts.removeAll()
            let on = modifiers.contains(.capsLock)
            // With 「Caps Lock 打英文」 off, Caps Lock neither sends the composition nor shows the badge.
            if disabledFeatures.contains(.capsLockEnglish) { capsLock = on; return false }
            if on != capsLock {
                capsLock = on
                commit()
                if !isEnglish, client.hasInsertionPoint { modeChanged?(on, client.caretRect(cursorIndex: 0)) }
            }
            return false
        }
        // A Shift tap while the symbol picker is open does not switch 中/英.
        guard keyCode == 56 || keyCode == 60, symbolPicker == nil else {
            shiftTap = nil
            return false
        }
        let claimsDown = modifiers.contains(.shift)
        // Releasing one Shift while the other remains down keeps the aggregate Shift flag set.
        if claimsDown && !physicallyDown && heldShifts.count > 1 {
            heldShifts.remove(keyCode)
            shiftTap = nil
            return false
        }
        guard claimsDown == physicallyDown else { return false }
        if physicallyDown {
            guard heldShifts.insert(keyCode).inserted else { return false }
            let allowed = shiftToggle == .both || (shiftToggle == .left && keyCode == 56)
                || (shiftToggle == .right && keyCode == 60)
            let otherModifiers = modifiers.intersection([.command, .control, .option, .capsLock, .function])
            shiftTap = allowed && heldShifts.count == 1 && otherModifiers.isEmpty ? (keyCode, timestamp) : nil
        } else {
            guard heldShifts.remove(keyCode) != nil else { return false }
            let tap = shiftTap
            shiftTap = nil
            if let tap, tap.key == keyCode, heldShifts.isEmpty,
               modifiers.intersection([.command, .control, .option, .capsLock, .function]).isEmpty,
               timestamp >= tap.time, timestamp - tap.time <= 0.35, client.hasInsertionPoint {
                commit()
                isEnglish.toggle()
                breakContext()
                modeChanged?(isEnglish, client.caretRect(cursorIndex: 0))
            }
        }
        return false
    }

    /// A second activation of the same active client need not end its marked composition.
    func resumeMarkedComposition() -> Bool {
        guard !rendering, !learnsNothing, !secureComposition, usesPrecedingText,
              let mark = lastMark, composer.isComposing, !mark.text.isEmpty,
              mark.focus == nil, mark.cursor == mark.text.utf16.count else { return false }
        let marked = client.markedRange
        let selection = client.selectedRange
        // Only compare the exact inline text we already own. An unavailable range or a changed
        // caret is not evidence of continuity, even if the IMK proxy itself was reused.
        guard marked.location != NSNotFound, marked.length == mark.cursor,
              selection.location != NSNotFound, selection.length == 0, selection.location >= marked.length,
              selection.location - marked.length == marked.location,
              client.textBeforeInsertion(maxLength: marked.length) == shown(mark.text) else { return false }
        heldShifts.removeAll()
        shiftTap = nil
        return true
    }

    func endSession() {
        closeSymbolPicker()
        commit()
        heldShifts.removeAll()
        shiftTap = nil
        hidePanel?()
    }

    /// The insertion point may have moved (a click, switching to English): the next composition starts a sentence.
    /// The reranker keeps the recent text as loose context until the app is read again or it ages out.
    func breakContext() {
        composer.breakContext()
        recorder?.breakContext()
    }

    func commit() {
        guard !rendering else { return }
        suspendIfPrivate()
        let before = composer.presentation
        let text = composer.commitAll()
        let commit = preservingVisibleSuffix(text, visible: before.text)
        render(commit: commit)
        observe(.commit, before: before, commit: commit, handled: true)
    }

    private func preservingVisibleSuffix(_ commit: String?, visible: String) -> String? {
        guard let commit else { return nil }
        // A finalized syllable may change spelling, but a shortened prefix must not discard unfinished input.
        return composer.presentation.isEmpty && visible.hasPrefix(commit) ? visible : commit
    }

    func render(commit: String? = nil) {
        guard !rendering else { return }
        rendering = true
        defer { rendering = false }
        // A head the composer committed by itself comes back as (the start of) `commit`: from here it is recentText.
        sentDuringKey = ""
        if let commit, !commit.isEmpty {
            client.insertText(shown(commit), replacementRange: insertionRange)
            remember { $0 + commit }
            lastMark = nil // insertText replaces the old marked range, even if the next string is identical.
        }

        let p = composer.presentation
        let length = p.text.utf16.count
        guard (0...length).contains(p.cursor),
              p.clauses.allSatisfy({ $0.lowerBound >= 0 && $0.upperBound <= length }),
              p.focusedClause.map({ p.clauses.indices.contains($0) }) ?? true else {
            let recovered = composer.commitAll()
            composer.reset()
            let text = recovered.isEmpty ? p.text : recovered
            if !text.isEmpty { client.insertText(shown(text), replacementRange: insertionRange) }
            else { clearMark() }
            lastMark = nil
            hidePanel?()
            return
        }

        let popup = popupCompositionApps.contains(client.bundleIdentifier)
        if popup || p.text.isEmpty {
            clearMark()
        } else {
            let corrections = showCorrections ? p.corrections.filter { $0.lowerBound >= 0 && $0.upperBound <= length } : []
            let mark = Mark(text: p.text, cursor: p.cursor, clauses: p.clauses, focus: p.focusedClause,
                            target: p.targetClause, corrections: corrections)
            if mark != lastMark {
                let text = NSMutableAttributedString(string: shown(p.text))
                for (index, range) in p.clauses.enumerated() {
                    var attributes: [NSAttributedString.Key: Any] = [
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                        .markedClauseSegment: index,
                    ]
                    if p.focusedClause == index {
                        // The part the candidate window replaces: a thick accent underline on a light accent wash,
                        // so it is clear which side of the caret is being changed.
                        attributes[.underlineStyle] = NSUnderlineStyle.thick.rawValue
                        attributes[.underlineColor] = NSColor.controlAccentColor
                        attributes[.backgroundColor] = NSColor.controlAccentColor.withAlphaComponent(0.18)
                    } else if p.targetClause == index {
                        // The character ↓ would change, with the cursor inside the composition: the same accent
                        // underline without the wash, so the side of the cursor is visible before the list opens.
                        attributes[.underlineStyle] = NSUnderlineStyle.thick.rawValue
                        attributes[.underlineColor] = NSColor.controlAccentColor
                    }
                    text.addAttributes(attributes, range: NSRange(location: range.lowerBound, length: range.count))
                }
                markCorrections(corrections, in: text, presentation: p)
                // While choosing, the replaced part is the marked text's selection; clients that draw their own
                // composition (web engines) show the selected clause with a thick underline.
                let selection = p.focusedClause.flatMap { p.clauses.indices.contains($0) ? p.clauses[$0] : nil }
                    .map { NSRange(location: $0.lowerBound, length: $0.count) }
                    ?? NSRange(location: p.cursor, length: 0)
                client.setMarkedText(text, selectionRange: selection, replacementRange: insertionRange)
                lastMark = mark
            }
        }
        if !p.text.isEmpty, p.candidates != nil || popup || p.notice != nil {
            showPanel?(shown(p.candidates), popup ? shown(p.text) : nil, client.caretRect(cursorIndex: p.cursor),
                       wordActionNotice(p.notice, listOpen: p.candidates != nil), p.zhuyinHint)
        } else {
            hidePanel?()
        }
    }

    /// Corrected characters outside the focused and target clauses: a dotted underline in the accent colour instead
    /// of the plain one.  Only the underline changes, so each character keeps its clause; clients that draw their own
    /// composition from the clause segments ignore it.
    private func markCorrections(_ corrections: [Range<Int>], in text: NSMutableAttributedString, presentation p: Presentation) {
        let accented = [p.focusedClause, p.targetClause].compactMap { $0 }.filter { p.clauses.indices.contains($0) }.map { p.clauses[$0] }
        let attributes: [NSAttributedString.Key: Any] = [.underlineStyle: NSUnderlineStyle.single.union(.patternDot).rawValue,
                                                         .underlineColor: NSColor.controlAccentColor]
        for unit in Set(corrections.joined()) where !accented.contains(where: { $0.contains(unit) }) {
            text.addAttributes(attributes, range: NSRange(location: unit, length: 1))
        }
    }

    private func clearMark() {
        guard lastMark != nil else { return }
        client.setMarkedText(NSAttributedString(string: ""), selectionRange: NSRange(location: 0, length: 0),
                             replacementRange: insertionRange)
        lastMark = nil
    }
}
