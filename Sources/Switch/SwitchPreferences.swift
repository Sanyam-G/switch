import AppKit
import SwiftUI
import Combine

extension UserDefaults {
    func read<T>(_ key: String, default fallback: T) -> T {
        (object(forKey: key) as? T) ?? fallback
    }
}

/// A setting with a few named options, stored by raw value.
protocol SettingChoice: RawRepresentable, CaseIterable, Identifiable, Hashable
    where RawValue == String, AllCases: RandomAccessCollection {
    var label: String { get }
}

extension SettingChoice {
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

/// A setting's defaults key and default value, readable from any thread.
struct Pref<Value: Sendable>: Sendable {
    let key: String
    let fallback: Value

    var stored: Value { UserDefaults.standard.read(key, default: fallback) }
    func save(_ value: Value) { UserDefaults.standard.set(value, forKey: key) }
}

extension Pref where Value == Bool {
    // Parse launch arguments the same way as the event tap, even for settings that default to on.
    var stored: Bool {
        if fallback && UserDefaults.standard.object(forKey: key) == nil { return true }
        return UserDefaults.standard.bool(forKey: key)
    }
}

extension Pref where Value == Set<String> {
    var stored: Set<String> { Set(UserDefaults.standard.stringArray(forKey: key) ?? Array(fallback)) }
    func save(_ value: Set<String>) { UserDefaults.standard.set(Array(value), forKey: key) }
}

extension Pref where Value: RawRepresentable, Value.RawValue == String {
    var stored: Value { UserDefaults.standard.string(forKey: key).flatMap(Value.init(rawValue:)) ?? fallback }
    func save(_ value: Value) { UserDefaults.standard.set(value.rawValue, forKey: key) }
}

/// Every setting's key and default. Keys are stored in users' defaults, so never rename one.
enum PrefKeys {
    static let accent = Pref(key: "switch.accent", fallback: SwitchPreferences.AccentChoice.system)
    static let backgroundBlur = Pref(key: "switch.backgroundBlur", fallback: SwitchPreferences.BackgroundBlur.light)
    static let appearance = Pref(key: "switch.appearance", fallback: SwitchPreferences.Appearance.system)
    static let moveCursorToWindow = Pref(key: "switch.moveCursorToWindow", fallback: false)
    static let showTitleFirst = Pref(key: "switch.showTitleFirst", fallback: false)
    static let showCrossSpace = Pref(key: "switch.showCrossSpace", fallback: true)
    static let stickyMode = Pref(key: "switch.stickyMode", fallback: false)
    static let disableMouse = Pref(key: "switch.disableMouse", fallback: false)
    static let clickOnly = Pref(key: "switch.clickOnly", fallback: true)
    static let disableAnimations = Pref(key: "switch.disableAnimations", fallback: false)
    static let verticalList = Pref(key: "switch.verticalList", fallback: false)
    static let blacklist = Pref(key: "switch.blacklist", fallback: Set<String>())
    static let passthroughApps = Pref(key: "switch.passthroughApps", fallback: Set<String>())
    static let titleExclusions = Pref(key: "switch.titleExclusions", fallback: [String]())
    static let includedAppNames = Pref(key: "switch.includedAppNames", fallback: [String]())
    static let mruMixSpaces = Pref(key: "switch.mruMixSpaces", fallback: true)
    static let staticOrder = Pref(key: "switch.staticOrder", fallback: false)
    static let appOrder = Pref(key: "switch.appOrder", fallback: [String]())
    static let includeWindowlessApps = Pref(key: "switch.includeWindowlessApps", fallback: false)
    static let hideWindowlessFinder = Pref(key: "switch.hideWindowlessFinder", fallback: false)
    static let hideMenuBarIcon = Pref(key: "switch.hideMenuBarIcon", fallback: false)
    static let showThumbnails = Pref(key: "switch.showThumbnails", fallback: true)
    static let showStoplights = Pref(key: "switch.showStoplights", fallback: true)
    static let showQuitButton = Pref(key: "switch.showQuitAppButton", fallback: false)
    static let verticalShowStoplights = Pref(key: "switch.verticalShowStoplights", fallback: true)
    static let verticalShowPreview = Pref(key: "switch.verticalShowPreview", fallback: true)
    static let verticalShowHeader = Pref(key: "switch.verticalShowHeader", fallback: true)
    static let showHintStrip = Pref(key: "switch.showHintStrip", fallback: true)
    static let showWindowCount = Pref(key: "switch.showWindowCount", fallback: true)
    static let showDockBadges = Pref(key: "switch.showDockBadges", fallback: true)
    static let currentDisplayOnly = Pref(key: "switch.currentDisplayOnly", fallback: false)
    static let showFocusAge = Pref(key: "switch.showFocusAge", fallback: false)
    static let markDialogs = Pref(key: "switch.markDialogs", fallback: false)
    static let pickerFont = Pref(key: "switch.pickerFont", fallback: "")
    static let followHotkey = Pref(key: "switch.followHotkey", fallback: false)
    static let typeToFilter = Pref(key: "switch.typeToFilter", fallback: true)
    static let vimNavigation = Pref(key: "switch.vimNavigation", fallback: false)
    static let homeRowSelection = Pref(key: "switch.homeRowSelection", fallback: false)
    static let thumbnailHeight = Pref(key: "switch.thumbnailHeight", fallback: 130.0)
    static let appIconSize = Pref(key: "switch.appIconSize", fallback: 32.0)
    static let gridColumns = Pref(key: "switch.gridColumns", fallback: 4)
    static let maxListRows = Pref(key: "switch.maxListRows", fallback: 8)
    static let maxGridRows = Pref(key: "switch.maxGridRows", fallback: 3)
    static let panelWidthScale = Pref(key: "switch.panelWidthScale", fallback: 1.0)
    static let pinnedBundleIDs = Pref(key: "switch.pinnedBundleIDs", fallback: Set<String>())
    static let pickerActivationDelay = Pref(key: "switch.pickerActivationDelay", fallback: 130.0)
    static let shiftTapReverses = Pref(key: "switch.shiftTapReverses", fallback: false)
    static let backtickReverses = Pref(key: "switch.backtickReverses", fallback: false)
    static let hideMinimizedWindows = Pref(key: "switch.hideMinimizedWindows", fallback: false)
    static let showNumberKeyHints = Pref(key: "switch.showNumberKeyHints", fallback: false)
    static let pickerDisplay = Pref(key: "switch.pickerDisplay", fallback: SwitchPreferences.PickerDisplay.mouse)
    static let outlineSelectedWindow = Pref(key: "switch.outlineSelectedWindow", fallback: false)
}

@MainActor
final class SwitchPreferences: ObservableObject {
    static let shared = SwitchPreferences()
    nonisolated static let minPanelWidthScale = 0.65  // 572pt grid, above its 560pt floor
    nonisolated static let maxPanelWidthScale = 2.4  // covers the 300pt thumbnail maximum when migrating
    nonisolated static let defaultGridPanelWidth = 880.0
    nonisolated static let defaultListPanelWidth = 520.0
    nonisolated static let minListPanelWidth = 460.0  // the default hint strip keeps its padding
    nonisolated static let compactThumbnailHeight = 72.0

    // Keys that code off the main actor reads directly.
    nonisolated static let moveCursorToWindowKey = PrefKeys.moveCursorToWindow.key
    nonisolated static let stickyModeKey = PrefKeys.stickyMode.key
    nonisolated static let disableMouseKey = PrefKeys.disableMouse.key
    nonisolated static let blacklistKey = PrefKeys.blacklist.key
    nonisolated static let passthroughAppsKey = PrefKeys.passthroughApps.key
    nonisolated static let includedAppNamesKey = PrefKeys.includedAppNames.key
    nonisolated static let hideMenuBarIconKey = PrefKeys.hideMenuBarIcon.key
    nonisolated static let shiftTapReversesKey = PrefKeys.shiftTapReverses.key
    nonisolated static let backtickReversesKey = PrefKeys.backtickReverses.key

    // Pick windows 1-9 by layout character; H is left out so ⌘H still hides (#171).
    nonisolated static let homeRowKeys: [Character] = ["a", "s", "d", "f", "g", "j", "k", "l", ";"]

    // For the event tap, which can't read this main-actor state.
    nonisolated static var storedActivationDelay: Double { PrefKeys.pickerActivationDelay.stored }

    /// Home row beats Vim, and either one turns off type to filter.
    nonisolated static func storedInputModes() -> (homeRow: Bool, vim: Bool, typeToFilter: Bool) {
        let homeRow = PrefKeys.homeRowSelection.stored
        let vim = !homeRow && PrefKeys.vimNavigation.stored
        return (homeRow, vim, !(vim || homeRow) && PrefKeys.typeToFilter.stored)
    }

    enum AccentChoice: String, SettingChoice {
        case system, rose, blue, mint, peach, lavender, monochrome
        case crimson, orange, amber, green, cyan, cobalt, violet, magenta
        static let soft: [AccentChoice] = [.system, .rose, .blue, .mint, .peach, .lavender, .monochrome]
        static let vivid: [AccentChoice] = [.crimson, .orange, .amber, .green, .cyan, .cobalt, .violet, .magenta]
        var label: String { self == .monochrome ? "Mono" : rawValue.capitalized }
        var color: Color {
            switch self {
            case .system: return Color.accentColor
            case .rose: return Color(red: 0.741, green: 0.514, blue: 0.467)
            case .blue: return Color(red: 0.40, green: 0.62, blue: 0.92)
            case .mint: return Color(red: 0.42, green: 0.80, blue: 0.69)
            case .peach: return Color(red: 0.98, green: 0.69, blue: 0.49)
            case .lavender: return Color(red: 0.66, green: 0.58, blue: 0.86)
            case .monochrome:
                // Light grey vanishes on light material; dark grey there.
                return Color(nsColor: NSColor(name: nil) {
                    NSColor(white: $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? 0.86 : 0.25, alpha: 1)
                })
            case .crimson: return Color(red: 0.91, green: 0.13, blue: 0.22)
            case .orange: return Color(red: 1.00, green: 0.44, blue: 0.00)
            case .amber: return Color(red: 1.00, green: 0.72, blue: 0.00)
            case .green: return Color(red: 0.10, green: 0.74, blue: 0.28)
            case .cyan: return Color(red: 0.00, green: 0.68, blue: 0.90)
            case .cobalt: return Color(red: 0.13, green: 0.36, blue: 1.00)
            case .violet: return Color(red: 0.56, green: 0.24, blue: 0.96)
            case .magenta: return Color(red: 0.93, green: 0.13, blue: 0.62)
            }
        }
    }

    enum Appearance: String, SettingChoice {
        case system, light, dark
        var nsAppearance: NSAppearance? {
            switch self {
            case .system: return nil
            case .light: return NSAppearance(named: .aqua)
            case .dark: return NSAppearance(named: .darkAqua)
            }
        }
    }

    enum PickerDisplay: String, SettingChoice {
        case mouse, active, primary
    }

    enum BackgroundBlur: String, SettingChoice {
        case light, medium, heavy
        var label: String {
            switch self {
            case .light: return "Thin"
            case .medium: return "Regular"
            case .heavy: return "Thick"
            }
        }
        var material: Material {
            switch self {
            case .light: return .ultraThinMaterial
            case .medium: return .regularMaterial
            case .heavy: return .ultraThickMaterial
            }
        }
        var nsMaterial: NSVisualEffectView.Material {
            switch self {
            case .light: return .hudWindow
            case .medium: return .popover
            case .heavy: return .underWindowBackground
            }
        }
    }

    @Published var accent: AccentChoice = PrefKeys.accent.stored {
        didSet { PrefKeys.accent.save(accent) }
    }

    @Published var backgroundBlur: BackgroundBlur = PrefKeys.backgroundBlur.stored {
        didSet { PrefKeys.backgroundBlur.save(backgroundBlur) }
    }

    @Published var appearance: Appearance = PrefKeys.appearance.stored {
        didSet { PrefKeys.appearance.save(appearance) }
    }

    @Published var moveCursorToWindow: Bool = PrefKeys.moveCursorToWindow.stored {
        didSet { PrefKeys.moveCursorToWindow.save(moveCursorToWindow) }
    }

    @Published var showTitleFirst: Bool = PrefKeys.showTitleFirst.stored {
        didSet { PrefKeys.showTitleFirst.save(showTitleFirst) }
    }

    @Published var showCrossSpace: Bool = PrefKeys.showCrossSpace.stored {
        didSet { PrefKeys.showCrossSpace.save(showCrossSpace) }
    }

    @Published var stickyMode: Bool = PrefKeys.stickyMode.stored {
        didSet { PrefKeys.stickyMode.save(stickyMode) }
    }

    @Published var disableMouse: Bool = PrefKeys.disableMouse.stored {
        didSet { PrefKeys.disableMouse.save(disableMouse) }
    }

    @Published var clickOnly: Bool = PrefKeys.clickOnly.stored {
        didSet { PrefKeys.clickOnly.save(clickOnly) }
    }

    @Published var disableAnimations: Bool = PrefKeys.disableAnimations.stored {
        didSet { PrefKeys.disableAnimations.save(disableAnimations) }
    }

    @Published var verticalList: Bool = PrefKeys.verticalList.stored {
        didSet { PrefKeys.verticalList.save(verticalList) }
    }

    @Published var blacklist: Set<String> = PrefKeys.blacklist.stored {
        didSet { PrefKeys.blacklist.save(blacklist) }
    }

    @Published var passthroughApps: Set<String> = PrefKeys.passthroughApps.stored {
        didSet { PrefKeys.passthroughApps.save(passthroughApps) }
    }

    @Published var titleExclusions: [String] = PrefKeys.titleExclusions.stored {
        didSet { PrefKeys.titleExclusions.save(titleExclusions) }
    }

    /// App-name substrings whose windows are listed even though the app isn't a regular Dock app (#196).
    @Published var includedAppNames: [String] = PrefKeys.includedAppNames.stored {
        didSet { PrefKeys.includedAppNames.save(includedAppNames) }
    }

    nonisolated static func isIncluded(_ appName: String, in names: [String]) -> Bool {
        let name = appName.lowercased()
        return names.contains { name.contains($0.lowercased()) }
    }

    @Published var mruMixSpaces: Bool = PrefKeys.mruMixSpaces.stored {
        didSet { PrefKeys.mruMixSpaces.save(mruMixSpaces) }
    }

    @Published var staticOrder: Bool = PrefKeys.staticOrder.stored {
        didSet { PrefKeys.staticOrder.save(staticOrder) }
    }

    @Published var appOrder: [String] = PrefKeys.appOrder.stored {
        didSet { PrefKeys.appOrder.save(appOrder) }
    }

    @Published var includeWindowlessApps: Bool = PrefKeys.includeWindowlessApps.stored {
        didSet { PrefKeys.includeWindowlessApps.save(includeWindowlessApps) }
    }

    /// Finder never quits, so it can't leave the windowless rows on its own (#215).
    @Published var hideWindowlessFinder: Bool = PrefKeys.hideWindowlessFinder.stored {
        didSet { PrefKeys.hideWindowlessFinder.save(hideWindowlessFinder) }
    }

    @Published var hideMenuBarIcon: Bool = PrefKeys.hideMenuBarIcon.stored {
        didSet { PrefKeys.hideMenuBarIcon.save(hideMenuBarIcon) }
    }

    @Published var showThumbnails: Bool = PrefKeys.showThumbnails.stored {
        didSet { PrefKeys.showThumbnails.save(showThumbnails) }
    }

    @Published var showStoplights: Bool = PrefKeys.showStoplights.stored {
        didSet { PrefKeys.showStoplights.save(showStoplights) }
    }

    @Published var showQuitButton: Bool = PrefKeys.showQuitButton.stored {
        didSet { PrefKeys.showQuitButton.save(showQuitButton) }
    }

    @Published var verticalShowStoplights: Bool = PrefKeys.verticalShowStoplights.stored {
        didSet { PrefKeys.verticalShowStoplights.save(verticalShowStoplights) }
    }

    @Published var verticalShowPreview: Bool = PrefKeys.verticalShowPreview.stored {
        didSet { PrefKeys.verticalShowPreview.save(verticalShowPreview) }
    }

    @Published var verticalShowHeader: Bool = PrefKeys.verticalShowHeader.stored {
        didSet { PrefKeys.verticalShowHeader.save(verticalShowHeader) }
    }

    @Published var showHintStrip: Bool = PrefKeys.showHintStrip.stored {
        didSet { PrefKeys.showHintStrip.save(showHintStrip) }
    }

    @Published var showWindowCount: Bool = PrefKeys.showWindowCount.stored {
        didSet { PrefKeys.showWindowCount.save(showWindowCount) }
    }

    @Published var showDockBadges: Bool = PrefKeys.showDockBadges.stored {
        didSet { PrefKeys.showDockBadges.save(showDockBadges) }
    }

    @Published var currentDisplayOnly: Bool = PrefKeys.currentDisplayOnly.stored {
        didSet { PrefKeys.currentDisplayOnly.save(currentDisplayOnly) }
    }

    @Published var showFocusAge = PrefKeys.showFocusAge.stored {
        didSet { PrefKeys.showFocusAge.save(showFocusAge) }
    }
    @Published var markDialogs = PrefKeys.markDialogs.stored {
        didSet { PrefKeys.markDialogs.save(markDialogs) }
    }
    @Published var pickerFont = PrefKeys.pickerFont.stored {
        didSet { PrefKeys.pickerFont.save(pickerFont) }
    }
    @Published var followHotkey = PrefKeys.followHotkey.stored {
        didSet { PrefKeys.followHotkey.save(followHotkey) }
    }
    @Published var typeToFilter: Bool {
        didSet {
            PrefKeys.typeToFilter.save(typeToFilter)
            if typeToFilter && vimNavigation { vimNavigation = false }
            if typeToFilter && homeRowSelection { homeRowSelection = false }
        }
    }

    @Published var vimNavigation: Bool {
        didSet {
            PrefKeys.vimNavigation.save(vimNavigation)
            if vimNavigation && typeToFilter { typeToFilter = false }
            if vimNavigation && homeRowSelection { homeRowSelection = false }
        }
    }

    @Published var homeRowSelection: Bool {
        didSet {
            PrefKeys.homeRowSelection.save(homeRowSelection)
            if homeRowSelection && typeToFilter { typeToFilter = false }
            if homeRowSelection && vimNavigation { vimNavigation = false }
        }
    }

    @Published var thumbnailHeight: Double = PrefKeys.thumbnailHeight.stored {
        didSet { PrefKeys.thumbnailHeight.save(thumbnailHeight) }
    }

    @Published var appIconSize: Double = PrefKeys.appIconSize.stored {
        didSet { PrefKeys.appIconSize.save(appIconSize) }
    }

    @Published var gridColumns: Int = PrefKeys.gridColumns.stored {
        didSet { PrefKeys.gridColumns.save(gridColumns) }
    }

    @Published var maxListRows: Int = PrefKeys.maxListRows.stored {
        didSet { PrefKeys.maxListRows.save(maxListRows) }
    }

    @Published var maxGridRows: Int = PrefKeys.maxGridRows.stored {
        didSet { PrefKeys.maxGridRows.save(maxGridRows) }
    }

    @Published var panelWidthScale: Double {
        didSet { PrefKeys.panelWidthScale.save(panelWidthScale) }
    }

    @Published var pinnedBundleIDs: Set<String> = PrefKeys.pinnedBundleIDs.stored {
        didSet { PrefKeys.pinnedBundleIDs.save(pinnedBundleIDs) }
    }

    @Published var pickerActivationDelay: Double = PrefKeys.pickerActivationDelay.stored {
        didSet { PrefKeys.pickerActivationDelay.save(pickerActivationDelay) }
    }

    @Published var shiftTapReverses: Bool = PrefKeys.shiftTapReverses.stored {
        didSet { PrefKeys.shiftTapReverses.save(shiftTapReverses) }
    }

    @Published var backtickReverses: Bool = PrefKeys.backtickReverses.stored {
        didSet { PrefKeys.backtickReverses.save(backtickReverses) }
    }

    @Published var hideMinimizedWindows: Bool = PrefKeys.hideMinimizedWindows.stored {
        didSet { PrefKeys.hideMinimizedWindows.save(hideMinimizedWindows) }
    }

    @Published var showNumberKeyHints: Bool = PrefKeys.showNumberKeyHints.stored {
        didSet { PrefKeys.showNumberKeyHints.save(showNumberKeyHints) }
    }

    @Published var pickerDisplay: PickerDisplay = PrefKeys.pickerDisplay.stored {
        didSet { PrefKeys.pickerDisplay.save(pickerDisplay) }
    }

    /// An outline around the selected window on screen while the picker is open (#87).
    @Published var outlineSelectedWindow: Bool = PrefKeys.outlineSelectedWindow.stored {
        didSet { PrefKeys.outlineSelectedWindow.save(outlineSelectedWindow) }
    }

    private init() {
        let inputModes = Self.storedInputModes()
        homeRowSelection = inputModes.homeRow
        vimNavigation = inputModes.vim
        typeToFilter = inputModes.typeToFilter
        // Before this setting, thumbnail size also set the panel width; start from that so nobody's panel shrinks.
        let storedPanelWidth = UserDefaults.standard.object(forKey: PrefKeys.panelWidthScale.key) as? Double
        let panelWidth = Self.clampedPanelWidthScale(storedPanelWidth ?? PrefKeys.thumbnailHeight.stored / PrefKeys.thumbnailHeight.fallback)
        panelWidthScale = panelWidth
        if storedPanelWidth == nil { PrefKeys.panelWidthScale.save(panelWidth) }
    }

    nonisolated static func clampedPanelWidthScale(_ raw: Double?) -> Double {
        min(maxPanelWidthScale, max(minPanelWidthScale, raw ?? PrefKeys.panelWidthScale.fallback))
    }
}
