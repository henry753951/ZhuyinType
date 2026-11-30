import AppKit
import Combine
import SwiftUI
import ZhuyinEngine

/// The settings window: a source-list sidebar and one pane at a time, like System Settings.
final class SettingsWindowController: NSObject, NSWindowDelegate, NSToolbarDelegate, NSSearchFieldDelegate {
    static let shared = SettingsWindowController()
    /// Rendering previews: the window's frame and the last pane are not saved.
    static var isPreview = false

    /// Set once the engine has loaded; the word lists read and edit through it.
    var engine: Engine? {
        didSet { model.engine = engine }
    }

    let model = SettingsModel()
    private var window: NSWindow?
    private var split: SettingsSplitViewController?
    private var pane: SettingsPane = .intro
    private static let searchItem = NSToolbarItem.Identifier("search")
    private var subpageObserver: AnyCancellable?
    private weak var toolbar: NSToolbar?

    /// Shows the window, at `place` when given (otherwise where it was).
    func show(_ place: SettingsPlace? = nil) {
        UsageStatsStore.shared.saveIfNeeded()
        let built = self.window != nil
        let window = self.window ?? makeWindow()
        if let place { open(place) }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        // A new window read the lists as it was built.
        if built { model.reloadLists() }
        WizardWindowController.shared.showOnFirstUse()
    }

    /// The window, built but not shown, open on `pane`; also used by the preview renderer.
    func makeWindow(pane: SettingsPane? = nil) -> NSWindow {
        if let window {
            if let pane { split?.select(pane) }
            return window
        }
        let split = SettingsSplitViewController(model: model)
        let window = Self.isPreview ? HeadlessTitledWindow(contentViewController: split) : NSWindow(contentViewController: split)
        if Self.isPreview { window.ignoresMouseEvents = true }
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        let toolbar = NSToolbar(identifier: "ZhuyinTypeSettings")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.setContentSize(NSSize(width: 720, height: 520))
        window.contentMinSize = NSSize(width: 640, height: 440)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        // Headless runs (self-tests) never touch the user's remembered window frame or page.
        if !Self.isPreview, !Headless.isActive { window.setFrameAutosaveName("ZhuyinTypeSettings") }
        self.toolbar = toolbar
        split.onSelect = { [weak self, weak window] pane in
            window?.title = pane.title
            self?.model.subpage = nil
            // A page from the sidebar has no arrival; `open` sets the next one after this.
            self?.model.focusTarget = nil
            self?.paneChanged(pane)
        }
        // A sub-page with a list (自訂詞, 記住的字詞) gets the toolbar search.
        subpageObserver = model.$subpage.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self else { return }
            self.paneChanged(self.pane)
        }
        split.select(pane ?? SettingsPane.lastSelected)
        model.reloadLists()
        self.window = window
        self.split = split
        return window
    }

    /// The UI previews: forget the window, so the next `makeWindow` builds a new one and the old views go away.
    func discardWindow() {
        window?.orderOut(nil)
        window?.contentViewController = nil
        window?.close()
        window = nil
        split = nil
        subpageObserver = nil
    }

    /// Shows `pane`, as when its row in the sidebar is clicked.
    func select(_ pane: SettingsPane) {
        split?.select(pane)
    }

    /// Whether `pane` is the page on screen.
    func isShowing(_ pane: SettingsPane) -> Bool { self.pane == pane }

    /// Every link in the window goes through here (docs/product/SETTINGS_IA.md §4.1): the page, its sub-page when the
    /// place has one, then the arrival — `SettingsPaneView.reveal` scrolls to the row, gives it the keyboard focus and
    /// lights it once.  The sidebar and ‹ do not come here: they show a page without an arrival.
    func open(_ place: SettingsPlace) {
        if split == nil { _ = makeWindow() }
        let place = place.resolved
        select(place.pane)
        model.subpage = place.subpage
        model.focusTarget = place.row
        model.scrollTarget = place.row
    }

    /// Shows the 快捷鍵 page scrolled to `section`.
    func showKeys(_ section: KeySection, command: ShortcutCommand? = nil) {
        open(SettingsPlace.keysSection(command?.section ?? section))
    }

    /// The settings window, when it is on screen.
    var visibleWindow: NSWindow? { window?.isVisible == true ? window : nil }

    func windowWillClose(_ notification: Notification) {
        guard !Self.isPreview else { return }
        // Its pages go with it: the input method runs for days, and the pages' views and the word lists would
        // otherwise stay in memory after one look at the settings (`show` builds them again, on the same page).
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window?.isVisible != true else { return }
            self.releaseWindow()
        }
        guard !Headless.isActive else { return }
        // The wizard may still be open over it; the app stays in front for it.
        if WizardWindowController.shared.isOpen { return }
        NSApp.setActivationPolicy(.accessory)
    }

    /// Forgets the closed window, its pages and the word lists.
    private func releaseWindow() {
        window?.delegate = nil
        window?.toolbar = nil
        window?.contentViewController = nil
        window = nil
        split = nil
        subpageObserver = nil
        HoverState.shared.clear()
        model.unloadLists()
        // Hand the freed pages back after the views' autorelease pools drain, so the footprint drops too.
        DispatchQueue.main.async { malloc_zone_pressure_relief(nil, 0) }
    }

    /// The pages built so far (the self-tests check they go with the window).
    var builtPages: [NSViewController] { split?.detail.builtPages ?? [] }

    // MARK: Toolbar search, for the word lists

    /// The toolbar search filters the word lists, and the actions of the 快捷鍵 page.
    private var searches: Bool { pane == .keys }

    /// The window sheets of the list pages attach to.
    var sheetWindow: NSWindow? { window }

    func windowDidResignKey(_ notification: Notification) { HoverState.shared.clear() }

    private func paneChanged(_ pane: SettingsPane) {
        HoverState.shared.clear()
        model.phrases.list.query = ""
        model.learned.list.query = ""
        model.keysQuery = ""
        self.pane = pane
        guard let toolbar else { return }
        let index = toolbar.items.firstIndex { $0.itemIdentifier == Self.searchItem }
        if searches, index == nil {
            toolbar.insertItem(withItemIdentifier: Self.searchItem, at: toolbar.items.count)
        } else if !searches, let index {
            toolbar.removeItem(at: index)
        }
        (toolbar.items.first { $0.itemIdentifier == Self.searchItem } as? NSSearchToolbarItem)?.searchField.stringValue = ""
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebarTrackingSeparator, .flexibleSpace, Self.searchItem]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebarTrackingSeparator, .flexibleSpace]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard identifier == Self.searchItem else { return nil }
        let item = NSSearchToolbarItem(itemIdentifier: identifier)
        item.searchField.placeholderString = "搜尋"
        item.searchField.delegate = self
        item.preferredWidthForSearchField = 200
        return item
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSearchField else { return }
        if pane == .keys { model.keysQuery = field.stringValue }
    }
}

/// Shared state for the panes: the engine and the list controllers, which outlive pane switches.
final class SettingsModel: ObservableObject {
    @Published var engine: Engine? {
        // The engine is set at launch; the lists wait for the window.
        didSet { if listsLoaded || SettingsWindowController.isPreview || Headless.isActive { reloadLists() } }
    }
    /// Whether the word lists are read: from the window's showing until it closes.
    private(set) var listsLoaded = false
    lazy var phrases = PhraseListController(model: self)
    lazy var learned = LearnedListController(model: self)
    lazy var apps = AppListController()
    /// Records in the correction log, for the 進階 page.
    @Published var correctionCount = 0
    /// The toolbar search on the 快捷鍵 page.
    @Published var keysQuery = ""
    /// The sub-page shown in the current page (one level down), or nil for the page itself.
    @Published var subpage: SettingsSubpage? { didSet { HoverState.shared.clear() } }
    /// A row to scroll to, set by the links between pages; cleared once shown.
    @Published var scrollTarget: String?
    /// The row the last link led to: it takes the keyboard focus on arrival (`ArrivalFocus`), and a folded part of the
    /// page holding it unfolds.  Kept until the next link, so the focus can come back to it.
    @Published var focusTarget: String?
    /// The arrival's scroll, carried out by the row it names (`ArrivalScroll`).
    @Published var scrollRequest: ScrollRequest?
    /// The row that last took the focus on arrival (the self-tests read it).
    var focusedRow: String?
    /// The row a link just led to, and its section, highlighted for a moment.  A section alone: all its rows.
    @Published var arrivedRow: String?
    @Published var arrivedSection: String?
    private var correctionObserver: NSObjectProtocol?

    init() {
        correctionObserver = NotificationCenter.default.addObserver(forName: CorrectionLog.didChange, object: nil,
                                                                    queue: .main) { [weak self] _ in
            self?.reloadCorrections()
        }
    }

    deinit { correctionObserver.map(NotificationCenter.default.removeObserver) }

    func reloadLists() {
        listsLoaded = true
        phrases.reload()
        learned.reload()
        apps.reload()
        reloadCorrections()
    }

    /// Lets the lists go when the window closes (every learned word is a row).
    func unloadLists() {
        listsLoaded = false
        for list in [phrases.list, learned.list, apps.list] {
            list.query = ""
            list.set([])
        }
    }

    func reloadCorrections() {
        CorrectionLog.shared.count { [weak self] in self?.correctionCount = $0 }
    }
}

/// The sidebar's pages (docs/product/SETTINGS_IA.md §2).
enum SettingsPane: String, CaseIterable {
    case intro, analytics, typing, punctuation, mode, choosing, corrections, words, candidates, colors, keys, health,
         advanced, about

    /// The sidebar's sections, each under a small grey header.
    static let groups: [(title: String, panes: [SettingsPane])] = [
        ("概覽", [.intro, .analytics]), ("輸入", [.typing, .punctuation, .mode]),
        ("選字與字詞", [.choosing, .corrections, .words]), ("外觀", [.candidates, .colors]),
        ("一般", [.keys, .health, .advanced, .about]),
    ]

    var title: String {
        switch self {
        case .intro: return "介紹"
        case .analytics: return "分析"
        case .typing: return "打字"
        case .punctuation: return "標點與符號"
        case .mode: return "中英切換"
        case .choosing: return "選字"
        case .corrections: return "修正"
        case .words: return "字詞"
        case .candidates: return "候選字視窗"
        case .colors: return "色彩"
        case .keys: return "快捷鍵"
        case .health: return "檢查輸入法"
        case .advanced: return "進階"
        case .about: return "關於"
        }
    }

    var symbol: String {
        switch self {
        case .intro: return "sparkles"
        case .analytics: return "chart.bar.fill"
        case .typing: return "keyboard.fill"
        case .punctuation: return "quote.opening"
        case .mode: return "globe"
        case .choosing: return "character.cursor.ibeam"
        case .corrections: return "wand.and.stars"
        case .words: return "character.book.closed.fill"
        case .candidates: return "list.bullet.rectangle"
        case .colors: return "paintpalette.fill"
        case .keys: return "command"
        case .health: return "stethoscope"
        case .advanced: return "slider.horizontal.3"
        case .about: return "info"
        }
    }

    var tint: NSColor {
        switch self {
        case .intro: return .systemPink
        case .analytics: return .systemGreen
        case .typing, .punctuation: return .systemIndigo
        case .mode: return .systemBlue
        case .choosing, .corrections: return .systemTeal
        case .words: return .systemOrange
        case .candidates: return .systemBlue
        case .colors: return .systemPurple
        case .keys, .health, .advanced, .about: return .systemGray
        }
    }

    /// Pages of earlier versions, for the remembered last page (SETTINGS_IA.md §4.4; the rest kept their ids).
    static let earlier: [String: SettingsPane] = ["general": .typing, "context": .choosing, "phrases": .words,
                                                  "learned": .words]

    private static let defaultsKey = "settingsLastPane"
    static var lastSelected: SettingsPane {
        get {
            guard let raw = UserDefaults.standard.string(forKey: defaultsKey) else { return .intro }
            return SettingsPane(rawValue: raw) ?? earlier[raw] ?? .intro
        }
        set {
            guard !SettingsWindowController.isPreview, !Headless.isActive else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
        }
    }

    /// A System Settings style icon: a white symbol on a rounded colour tile.  Drawn on demand, so it stays sharp at
    /// any scale and keeps its colour in both appearances.
    var icon: NSImage {
        let symbol = self.symbol
        let tint = self.tint
        let image = NSImage(size: NSSize(width: 22, height: 22), flipped: false) { rect in
            let tile = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 6.5, yRadius: 6.5)
            NSGradient(starting: tint.blended(withFraction: 0.2, of: .white) ?? tint, ending: tint)?.draw(in: tile, angle: -90)
            let configuration = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
                .applying(.init(paletteColors: [.white]))
            if let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration) {
                let size = glyph.size
                glyph.draw(in: NSRect(x: (rect.width - size.width) / 2, y: (rect.height - size.height) / 2,
                                      width: size.width, height: size.height))
            }
            return true
        }
        image.accessibilityDescription = title
        return image
    }
}

final class SettingsSplitViewController: NSSplitViewController {
    var onSelect: ((SettingsPane) -> Void)?
    private let sidebar = SettingsSidebarViewController()
    let detail = SettingsDetailViewController()

    init(model: SettingsModel) {
        detail.model = model
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        // Offscreen drawing leaves the sidebar material blank, so previews draw the sidebar on a plain background.
        let sidebarItem = SettingsWindowController.isPreview
            ? NSSplitViewItem(viewController: sidebar) : NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.canCollapse = false
        sidebarItem.minimumThickness = 190
        sidebarItem.maximumThickness = 230
        addSplitViewItem(sidebarItem)
        let detailItem = NSSplitViewItem(viewController: detail)
        detailItem.minimumThickness = 440
        addSplitViewItem(detailItem)
        sidebar.onSelect = { [weak self] pane in self?.show(pane) }
    }

    func select(_ pane: SettingsPane) {
        _ = view
        sidebar.select(pane)
        show(pane)
    }

    private func show(_ pane: SettingsPane) {
        detail.show(pane)
        SettingsPane.lastSelected = pane
        onSelect?(pane)
    }
}

final class SettingsSidebarViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    var onSelect: ((SettingsPane) -> Void)?
    private let table = NSTableView()
    private enum Row: Equatable {
        case header(String)
        case pane(SettingsPane)
        var pane: SettingsPane? { if case .pane(let pane) = self { return pane } else { return nil } }
    }
    /// Section headers and panes.
    private let rows: [Row] = SettingsPane.groups.flatMap { [Row.header($0.title)] + $0.panes.map(Row.pane) }
    private var icons: [SettingsPane: NSImage] = [:]
    /// 檢查輸入法's badge, redrawn when the checks change.
    private var healthObserver: AnyCancellable?
    private static let badgeID = NSUserInterfaceItemIdentifier("HealthBadge")

    override func loadView() {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        let column = NSTableColumn(identifier: .init("pane"))
        table.addTableColumn(column)
        table.headerView = nil
        // Previews draw the sidebar without its material, where the source-list selection would be drawn black.
        table.style = SettingsWindowController.isPreview ? .inset : .sourceList
        table.rowSizeStyle = .custom
        table.rowHeight = 32
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("設定項目")
        scroll.documentView = table
        view = scroll
        SettingsPane.allCases.forEach { icons[$0] = $0.icon }
        // After the change is published (`$checks` sends before it), redraw 檢查輸入法's row.
        healthObserver = HealthMonitor.shared.$checks.receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self, let row = self.rows.firstIndex(of: .pane(.health)) else { return }
            self.table.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
        }
        HealthMonitor.shared.refreshIfNeeded()
    }

    func select(_ pane: SettingsPane) {
        _ = view
        guard let row = rows.firstIndex(of: .pane(pane)), table.selectedRow != row else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        rows[row].pane == nil ? (row == 0 ? 22 : 30) : 30
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { rows[row].pane != nil }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let pane = rows[row].pane else {
            // A section header: small grey text, as the sidebars of macOS apps.
            let header = NSTableCellView()
            let text = NSTextField(labelWithString: { if case .header(let title) = rows[row] { return title } else { return "" } }())
            text.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
            text.textColor = .tertiaryLabelColor
            text.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(text)
            NSLayoutConstraint.activate([
                text.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 4),
                text.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -4),
            ])
            header.setAccessibilityRole(.staticText)
            return header
        }
        let identifier = NSUserInterfaceItemIdentifier("SidebarCell")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView ?? {
            let cell = NSTableCellView()
            cell.identifier = identifier
            let image = OpaqueImageView()
            let text = NSTextField(labelWithString: "")
            text.font = .systemFont(ofSize: NSFont.systemFontSize)
            text.lineBreakMode = .byTruncatingTail
            let badge = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle.fill",
                                                   accessibilityDescription: "有項目需要處理") ?? NSImage())
            badge.identifier = Self.badgeID
            badge.contentTintColor = .systemOrange
            badge.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
            badge.isHidden = true
            for view in [image, text, badge] as [NSView] {
                view.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(view)
            }
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 22),
                image.heightAnchor.constraint(equalToConstant: 22),
                text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 8),
                text.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                badge.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                badge.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                text.trailingAnchor.constraint(lessThanOrEqualTo: badge.leadingAnchor, constant: -4),
            ])
            cell.imageView = image
            cell.textField = text
            return cell
        }()
        cell.imageView?.image = icons[pane]
        cell.textField?.stringValue = pane.title
        cell.subviews.first { $0.identifier == Self.badgeID }?.isHidden = !(pane == .health && HealthMonitor.shared.needsAttention)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard rows.indices.contains(table.selectedRow), let pane = rows[table.selectedRow].pane else { return }
        onSelect?(pane)
    }
}

/// Hosts the selected pane.  Each pane's hosting controller is built once and kept.
final class SettingsDetailViewController: NSViewController {
    var model: SettingsModel!
    private var controllers: [SettingsPane: NSViewController] = [:]
    private var current: NSViewController?
    var builtPages: [NSViewController] { Array(controllers.values) }

    override func loadView() { view = NSView() }

    func show(_ pane: SettingsPane) {
        _ = view
        let controller = controllers[pane] ?? {
            let controller = NSHostingController(rootView: SettingsPaneView(pane: pane, model: model))
            controller.sizingOptions = []
            controllers[pane] = controller
            return controller
        }()
        guard controller !== current else { return }
        current?.view.removeFromSuperview()
        current?.removeFromParent()
        addChild(controller)
        controller.view.frame = view.bounds
        controller.view.autoresizingMask = [.width, .height]
        view.addSubview(controller.view)
        current = controller
    }
}

/// The sidebar is vibrant, and vibrancy would wash out the coloured icon tiles; draw them as they are.
private final class OpaqueImageView: NSImageView {
    override var allowsVibrancy: Bool { false }
}
