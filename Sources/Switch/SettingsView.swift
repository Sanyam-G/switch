import AppKit
import SwiftUI

enum SettingsTab: String, SettingChoice {
    case general, picker, appearance, permissions, about
}

/// The card behind a group of settings rows, also used by the Permissions rows.
struct SettingsRowBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Theme.cardFill)
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Theme.cardStroke, lineWidth: 1)
            )
    }
}

struct SettingsView: View {
    @StateObject private var model = SettingsModel()
    @ObservedObject private var prefs = SwitchPreferences.shared
    /// macOS Reduce Motion, which the picker follows whatever this window says.
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var tab: SettingsTab = .general
    @State private var draggedApp: String?
    @State private var openWindows: [WindowInfo] = []
    @State private var confirmHotkeyReset = false
    /// Outside conditions some rows depend on, read when Settings opens and whenever Switch comes forward.
    @State private var screenRecordingGranted = CGPreflightScreenCaptureAccess()
    @State private var displayCount = NSScreen.screens.count

    init(initialTab: SettingsTab = .general) {
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            Divider().opacity(0.5)
            Group {
                switch tab {
                case .general:     generalTab
                case .picker:      pickerTab
                case .permissions: PermissionsTabView()
                case .appearance:  appearanceTab
                case .about:       AboutView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // 420 tall fits the About tab under the tab bar without squeezing it.
        .frame(minWidth: 500, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity)
        .themedText()
        .tint(prefs.accent.color)
        .background(Theme.windowBackground)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshLoginItem()
            screenRecordingGranted = CGPreflightScreenCaptureAccess()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            displayCount = NSScreen.screens.count
        }
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(SettingsTab.allCases) { t in
                Button {
                    tab = t
                } label: {
                    // The selected label stays .primary: light accents like peach are too faint as text on the light window.
                    Text(t.label)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(tab == t ? AnyShapeStyle(Theme.text) : AnyShapeStyle(Theme.textSecondary))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(tab == t ? prefs.accent.color.opacity(0.22) : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == t ? .isSelected : [])
            }
            Spacer()
        }
        // Same inset as the cards below, so the first tab lines up with them.
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
    }

    // MARK: - Tabs

    private var generalTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                section("Startup") {
                    group {
                        toggleRow("Launch Switch at login",
                                  model.loginItemNote ?? "Run automatically when you sign in to your Mac.",
                                  Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                    }
                }

                section("Hotkeys") {
                    VStack(alignment: .leading, spacing: 12) {
                        hotkeyRow("All windows", rows: [("Primary", .allWindows), ("Alternate", .allWindowsAlternate)])
                        hotkeyRow("One per app", rows: [("Shortcut", .applications)],
                                  detail: "Show the last window you used in each app. Type to find any of its windows.")
                        hotkeyRow("Current app", rows: [("Primary", .currentApp), ("Alternate", .currentAppAlternate)])
                        hotkeyRow("Spaces", rows: [("Primary", .spaces), ("Alternate", .spacesAlternate)],
                                  detail: "Cycle Spaces. Conflicts with browser tab switching if set to ⌃Tab.")
                        hotkeyRow("Open sticky", rows: [("All windows", .allWindowsSticky), ("Current app", .currentAppSticky)],
                                  detail: "Opens the picker in sticky mode, leaving your main hotkeys quick.")
                        hotkeyRow("Current Space", rows: [("Shortcut", .currentSpace)],
                                  detail: "All windows on the current Space only, whatever the cross-Space setting.")
                        hotkeyRow("Current display", rows: [("Shortcut", .currentDisplay)],
                                  detail: "All windows on the picker's display only, whatever the display setting.")
                        hotkeyRow("Toggle sticky", rows: [("Shortcut", .stickyToggle)],
                                  detail: "Turns sticky mode on or off for the main hotkeys.")
                        if let msg = model.rejectMessage {
                            Text(msg)
                                .font(.system(size: 11))
                                .foregroundStyle(.red)
                        }
                        HStack(alignment: .top) {
                            caption("In the picker, ⇧⌘W closes a window, ⇧⌘Q quits its app and ⇧⌘H hides it. Leave out ⇧ when the picker is sticky or Type to filter is off.")
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button("Reset hotkeys…") { confirmHotkeyReset = true }
                                .controlSize(.small)
                                .confirmationDialog("Reset hotkeys?", isPresented: $confirmHotkeyReset) {
                                    Button("Reset hotkeys", role: .destructive) { model.resetHotkeys() }
                                } message: {
                                    Text("All windows goes back to ⌘Tab and Current app to ⌥`. Every other hotkey is cleared.")
                                }
                        }
                        .padding(.top, 4)
                    }
                    .settingsCard()
                }

                section("Updates") {
                    group {
                        toggleRow("Check for updates automatically",
                                  "Look for new versions in the background and offer to install them. Turn off if you update through Homebrew.",
                                  Binding(get: { model.autoUpdateCheck }, set: { model.setAutoUpdateCheck($0) }))
                    }
                }

                section("Switch") {
                    group {
                        toggleRow("Hide menu bar icon",
                                  "Open Settings with ⌘, in the picker, or by opening Switch again.",
                                  $prefs.hideMenuBarIcon)
                        rowDivider
                        row(title: "Quit Switch",
                            detail: "Relaunch any time from Spotlight or your Applications folder.") {
                            Button("Quit") { NSApp.terminate(nil) }
                                .controlSize(.small)
                        }
                    }
                }
            }
            .padding(24)
        }
    }

    private var pickerTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                keyboardSection

                windowsSection

                displaysSection

                crossSpaceSection

                appListSection(
                    "Pinned apps",
                    caption: "These apps' windows stay at the top of the picker.",
                    emptyText: "Pin an app from the picker.",
                    apps: $prefs.pinnedBundleIDs
                )

                appListSection(
                    "Excluded apps",
                    caption: "Windows from these apps won't appear in the picker.",
                    emptyText: "Nothing excluded.",
                    apps: $prefs.blacklist
                )

                appListSection(
                    "Pass-through apps",
                    caption: "Switch's hotkeys go to these apps while they're frontmost, e.g. a virtual machine or remote desktop.",
                    emptyText: "No pass-through apps.",
                    apps: $prefs.passthroughApps
                )

                titleExclusionSection

                includedAppsSection
            }
            .padding(24)
        }
        .onAppear {
            if let snap = WindowStore.shared.current {
                openWindows = snap.windows.allWindows
                if snap.age < 3 { return }
            }
            WindowStore.shared.refresh { snap in
                openWindows = snap.windows.allWindows
            }
        }
    }

    private var keyboardSection: some View {
        section("Keyboard and mouse") {
            group {
                toggleRow("Sticky picker",
                          "Release ⌘ to leave the picker open. Return to switch, Esc to cancel.",
                          $prefs.stickyMode)
                rowDivider
                toggleRow("Type to filter",
                          prefs.vimNavigation || prefs.homeRowSelection
                            ? "Turn this on to filter windows by typing. Turns off Vim navigation and home row keys."
                            : "Filter windows by typing while the picker is open. When off, ⌘W, ⌘Q and ⌘H work without ⇧.",
                          $prefs.typeToFilter)
                rowDivider
                toggleRow("Use the picker shortcut for window actions",
                          "Keep holding ⌥ after ⌥Tab and press W to close, Q to quit or H to hide. Add ⇧ while typing filters windows. ⌘ still works.",
                          $prefs.followHotkey)
                rowDivider
                toggleRow("Vim navigation",
                          "Use H J K L to move the selection; ⇧⌘H hides. Turns off type to filter and home row keys.",
                          $prefs.vimNavigation)
                rowDivider
                toggleRow("Home row keys",
                          "Pick the first nine windows with A S D F G J K L ; as well as 1-9. Turns off type to filter and Vim navigation.",
                          $prefs.homeRowSelection)
                rowDivider
                toggleRow("Keyboard only",
                          "Ignore mouse hover and click while the picker is open.",
                          $prefs.disableMouse)
                rowDivider
                toggleRow("Click only",
                          "Ignore mouse hover while the picker is open. Click a window to pick it.",
                          $prefs.clickOnly,
                          off: prefs.disableMouse ? Off.keyboardOnly : nil)
                rowDivider
                toggleRow("Reverse with Shift tap",
                          "While holding the hotkey, press Shift to step backward, or hold it to keep going. ⇧-Tab still works too.",
                          $prefs.shiftTapReverses)
                rowDivider
                toggleRow("Reverse with ⌘`",
                          "While the picker is open, ⌘` steps backward.",
                          $prefs.backtickReverses)
                rowDivider
                sliderRow("Picker activation delay",
                          "Hold the hotkey this long before the picker appears. A quick tap switches to your previous window without showing it.",
                          shown: "\(Int(prefs.pickerActivationDelay)) ms",
                          value: $prefs.pickerActivationDelay, in: 0...300, step: 10)
            }
        }
    }

    private var windowsSection: some View {
        section("Windows") {
            group {
                toggleRow("Show last used time",
                          "Show how long ago you used a window. Switch remembers this until it quits.",
                          $prefs.showFocusAge)
                rowDivider
                toggleRow("Label dialogs",
                          "Mark dialogs and floating panels that apps identify through Accessibility.",
                          $prefs.markDialogs)
                rowDivider
                toggleRow("Static order",
                          "Keep windows in the same spot every time instead of sorting by recent use.",
                          $prefs.staticOrder)
                if prefs.staticOrder {
                    rowDivider
                    appOrderList
                }
                rowDivider
                toggleRow("Hide minimized and hidden windows",
                          "Leave out windows that are minimized to the Dock or belong to hidden apps.",
                          $prefs.hideMinimizedWindows)
                rowDivider
                toggleRow("Include apps with no windows",
                          "Show running Dock apps that don't currently have any windows. Picking one activates the app.",
                          $prefs.includeWindowlessApps)
                rowDivider
                toggleRow("Leave out Finder with no windows",
                          "Finder is listed only while it has a window.",
                          $prefs.hideWindowlessFinder,
                          off: prefs.includeWindowlessApps ? nil : "Applies only with Include apps with no windows on.")
                rowDivider
                toggleRow("Outline the selected window",
                          "Draw a border in the accent color around the selected window on screen. Not for windows on other Spaces, minimized windows or hidden apps.",
                          $prefs.outlineSelectedWindow)
            }
        }
    }

    private var displaysSection: some View {
        section("Displays") {
            group {
                // Once for the section: all three rows only matter with a second display.
                if displayCount < 2 {
                    noteLine("Only one display is connected, so these settings have no effect for now.")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                    rowDivider
                }
                wideRow(title: "Show picker on",
                        detail: "Mouse: the screen under the cursor. Active: the screen with the frontmost app's window. Primary: your main display.") {
                    // Untitled: the row names it for VoiceOver, which would otherwise read the title twice.
                    segmented("", $prefs.pickerDisplay)
                }
                rowDivider
                toggleRow("Only windows on the picker's display",
                          "List only windows on the display the picker opens on.",
                          $prefs.currentDisplayOnly)
                rowDivider
                toggleRow("Move the cursor to the window",
                          "Jump the pointer to the chosen window when it sits on another display.",
                          $prefs.moveCursorToWindow)
            }
        }
    }

    private var blurPreview: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.36, green: 0.42, blue: 0.92),
                    Color(red: 0.86, green: 0.44, blue: 0.78),
                    Color(red: 0.98, green: 0.68, blue: 0.42)
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            HStack(spacing: 8) {
                ForEach(0..<3, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.white.opacity(0.18))
                        .frame(width: 46, height: 34)
                }
            }
            .padding(14)
            .background(PickerBackdrop(blur: prefs.backgroundBlur, behindWindow: false))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(18)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 110)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var crossSpaceSection: some View {
        section("Cross-Space") {
            group {
                toggleRow("Show cross-Space windows",
                          "Include windows on other Spaces. Picking one takes you to it.",
                          $prefs.showCrossSpace)
                rowDivider
                toggleRow("Mix by recent use",
                          "Sort all windows together by recency instead of grouping by Space.",
                          $prefs.mruMixSpaces)
            }
        }
    }

    private var panelWidthPoints: String {
        let points = Int((prefs.verticalList
            ? max(SwitchPreferences.minListPanelWidth, SwitchPreferences.defaultListPanelWidth * prefs.panelWidthScale)
            : SwitchPreferences.defaultGridPanelWidth * prefs.panelWidthScale).rounded())
        return "\(points) pt"
    }

    private func resetSizing() {
        prefs.gridColumns = PrefKeys.gridColumns.fallback
        prefs.maxListRows = PrefKeys.maxListRows.fallback
        prefs.maxGridRows = PrefKeys.maxGridRows.fallback
        prefs.panelWidthScale = PrefKeys.panelWidthScale.fallback
        prefs.thumbnailHeight = PrefKeys.thumbnailHeight.fallback
        prefs.appIconSize = PrefKeys.appIconSize.fallback
    }

    private var appOrderList: some View {
        let apps = orderedPickerApps()
        return VStack(alignment: .leading, spacing: 6) {
            caption("Drag to reorder. Unranked apps fall to the bottom alphabetically.")
            if apps.isEmpty {
                emptyNote("No windows open right now.")
            } else {
                VStack(spacing: 2) {
                    ForEach(apps, id: \.self) { name in
                        appOrderRow(name: name)
                            .accessibilityAction(named: "Move up") { moveApp(name, by: -1, in: apps) }
                            .accessibilityAction(named: "Move down") { moveApp(name, by: 1, in: apps) }
                            .onDrag {
                                draggedApp = name
                                return NSItemProvider(object: name as NSString)
                            }
                            .onDrop(of: [.text], delegate: AppOrderDropDelegate(
                                item: name,
                                current: $draggedApp,
                                apps: apps,
                                commit: commitAppOrder
                            ))
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func commitAppOrder(_ order: [String]) {
        // Keep the rank of apps with no window open right now.
        prefs.appOrder = order + prefs.appOrder.filter { !order.contains($0) }
    }

    /// The VoiceOver way to reorder, since dragging is mouse only.
    private func moveApp(_ name: String, by offset: Int, in apps: [String]) {
        guard let from = apps.firstIndex(of: name), apps.indices.contains(from + offset) else { return }
        var next = apps
        next.swapAt(from, from + offset)
        commitAppOrder(next)
    }

    private func appOrderRow(name: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(Theme.textTertiary)
                .font(.system(size: 11))
                .accessibilityHidden(true)
            if let icon = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name })?.icon {
                Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                    .accessibilityHidden(true)
            }
            Text(name).font(.system(size: 12))
            Spacer()
        }
        .accessibilityElement(children: .combine)
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(draggedApp == name ? Color.accentColor.opacity(0.10) : Color.clear)
        )
    }

    private func orderedPickerApps() -> [String] {
        let names = Set(openWindows.map(\.appName))
        let ranked = prefs.appOrder.filter { names.contains($0) }
        let unranked = names.subtracting(ranked).sorted { $0.lowercased() < $1.lowercased() }
        return ranked + unranked
    }

    @State private var newTitleExclusion = ""
    @State private var newIncludedApp = ""

    private var titleExclusionSection: some View {
        stringListSection("Excluded titles",
                          caption: "Windows whose title contains any of these won't appear in the picker. Untitled windows match their app name.",
                          emptyText: "Nothing excluded.",
                          placeholder: "Add title text, press Return",
                          items: $prefs.titleExclusions, draft: $newTitleExclusion)
    }

    private var includedAppsSection: some View {
        stringListSection("Always include apps",
                          caption: "Menu bar apps are left out. Windows of apps whose name contains any of these are listed anyway.",
                          emptyText: "None.",
                          placeholder: "Add app name, press Return",
                          items: $prefs.includedAppNames, draft: $newIncludedApp)
    }

    private func stringListSection(_ title: String, caption: String, emptyText: String, placeholder: String,
                                   items: Binding<[String]>, draft: Binding<String>) -> some View {
        listSection(title, caption: caption, emptyText: emptyText, isEmpty: items.wrappedValue.isEmpty) {
            ForEach(items.wrappedValue, id: \.self) { text in
                HStack(spacing: 8) {
                    Text(text).font(.system(size: 12))
                    Spacer()
                    removeButton("Remove \(text)") { items.wrappedValue.removeAll { $0 == text } }
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 6)
            }
        } add: {
            TextField(placeholder, text: draft)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11))
                .frame(width: 260)
                .accessibilityLabel("Add to \(title)")
                .onSubmit {
                    let t = draft.wrappedValue.trimmingCharacters(in: .whitespaces)
                    guard !t.isEmpty, !items.wrappedValue.contains(t) else { return }
                    items.wrappedValue.append(t)
                    draft.wrappedValue = ""
                }
        }
    }

    private func appListSection(_ title: String, caption: String, emptyText: String, apps: Binding<Set<String>>) -> some View {
        listSection(title, caption: caption, emptyText: emptyText, isEmpty: apps.wrappedValue.isEmpty) {
            ForEach(Array(apps.wrappedValue).sorted(by: { sortKey($0) < sortKey($1) }), id: \.self) { bid in
                appRow(bundleID: bid) { apps.wrappedValue.remove(bid) }
            }
        } add: {
            Menu {
                let addable = addableApps(excluding: apps.wrappedValue)
                if addable.isEmpty {
                    Button("Open a window of the app first") {}
                        .disabled(true)
                }
                ForEach(addable, id: \.bundleIdentifier) { app in
                    Button {
                        if let bid = app.bundleIdentifier {
                            apps.wrappedValue.insert(bid)
                        }
                    } label: {
                        if let icon = app.icon {
                            Image(nsImage: icon)
                        }
                        Text(app.localizedName ?? app.bundleIdentifier ?? "")
                    }
                }
            } label: {
                Text("+ Add app")
                    .font(.system(size: 11, weight: .medium))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Add to \(title)")
        }
    }

    /// A caption, then the rows or a note that there are none, then the control that adds one.
    private func listSection<Rows: View, Add: View>(_ title: String, caption captionText: String, emptyText: String, isEmpty: Bool,
                                                    @ViewBuilder rows: () -> Rows, @ViewBuilder add: () -> Add) -> some View {
        section(title) {
            VStack(alignment: .leading, spacing: 10) {
                caption(captionText)
                if isEmpty {
                    emptyNote(emptyText)
                        .padding(.vertical, 4)
                } else {
                    VStack(spacing: 4) { rows() }
                }
                add()
            }
            .settingsCard()
        }
    }

    private func appRow(bundleID: String, onRemove: @escaping () -> Void) -> some View {
        let (name, icon) = appInfo(for: bundleID)
        return HStack(spacing: 8) {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 18, height: 18)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.system(size: 12))
                Text(bundleID)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
            Spacer()
            removeButton("Remove \(name)", action: onRemove)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
    }

    /// Apps with a window open that aren't in the list yet, one entry per bundle ID.
    private func addableApps(excluding taken: Set<String>) -> [NSRunningApplication] {
        // By bundle ID, not pid: Steam's windows belong to its helper's pid (#206).
        let bids = Set(openWindows.compactMap(\.bundleID))
        var seen = taken
        if let own = Bundle.main.bundleIdentifier { seen.insert(own) }
        return NSWorkspace.shared.runningApplications
            .filter { app in app.bundleIdentifier.map { bids.contains($0) && seen.insert($0).inserted } ?? false }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
    }

    private static var appInfoCache: [String: (name: String, icon: NSImage?)] = [:]

    private func appInfo(for bid: String) -> (name: String, icon: NSImage?) {
        if let cached = Self.appInfoCache[bid] { return cached }
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid)
        let icon = url.map { NSWorkspace.shared.icon(forFile: $0.path) }
        let name = url.flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleName"] as? String }
            ?? url?.deletingPathExtension().lastPathComponent
            ?? bid
        let info = (name, icon)
        Self.appInfoCache[bid] = info
        return info
    }

    private func sortKey(_ bid: String) -> String {
        appInfo(for: bid).name.lowercased()
    }

    private static let fontFamilies = NSFontManager.shared.availableFontFamilies
        .filter { !$0.hasPrefix(".") }.sorted()

    private var appearanceTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                section("Window labels") {
                    group {
                        HStack {
                            Text("Font")
                            Spacer()
                            Picker("Font", selection: $prefs.pickerFont) {
                                Text("System").tag("")
                                ForEach(Self.fontFamilies, id: \.self) { family in
                                    Text(family).tag(family)
                                }
                            }.labelsHidden().frame(maxWidth: 240)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                    }
                }

                section("Accent") {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 14) {
                            ForEach(SwitchPreferences.AccentChoice.soft) { choice in
                                accentSwatch(choice)
                            }
                        }
                        HStack(spacing: 14) {
                            ForEach(SwitchPreferences.AccentChoice.vivid) { choice in
                                accentSwatch(choice)
                            }
                        }
                        Text(prefs.accent.label)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.textSecondary)
                        caption("Colors the picker's selection and the controls in Settings.")
                    }
                    .settingsCard()
                }

                section("Theme") {
                    VStack(alignment: .leading, spacing: 12) {
                        segmented("Theme", $prefs.appearance)
                        caption("Light or dark for the picker and this window, or follow the system.")
                    }
                    .settingsCard()
                }

                section("Background") {
                    VStack(alignment: .leading, spacing: 12) {
                        segmented("Background", $prefs.backgroundBlur)
                        blurPreview
                        caption("How much of the desktop shows through the picker.")
                    }
                    .settingsCard()
                }

                section("In the picker") {
                    group {
                        toggleRow("Reduce motion",
                                  "Turn off picker fade, selection movement, and other switcher animations.",
                                  Binding(get: { prefs.disableAnimations || systemReduceMotion },
                                          set: { prefs.disableAnimations = $0 }),
                                  off: systemReduceMotion
                                      ? "On because Reduce motion is on in macOS: System Settings > Accessibility > Display."
                                      : nil)
                        rowDivider
                        toggleRow("Show key hints",
                                  "Label the first nine windows with the key that picks them.",
                                  $prefs.showNumberKeyHints)
                        rowDivider
                        toggleRow("Show thumbnails",
                                  "Capture window previews. Turn off to run without Screen Recording.",
                                  $prefs.showThumbnails,
                                  note: !prefs.showThumbnails ? nil
                                      : !screenRecordingGranted ? "Screen Recording isn't allowed, so the picker shows app icons. See Permissions."
                                      : prefs.verticalList && !prefs.verticalShowPreview ? Note.listPreview : nil)
                        rowDivider
                        // A note, not greyed out: Show stoplights under Vertical mode needs this one on.
                        toggleRow("Show stoplights on thumbnails",
                                  "Red, yellow and green buttons to close, minimize or zoom each window.",
                                  $prefs.showStoplights,
                                  off: prefs.disableMouse ? Off.keyboardOnly : nil,
                                  note: prefs.showStoplights && prefs.verticalList && !prefs.verticalShowStoplights ? Note.listStoplights : nil)
                        rowDivider
                        toggleRow("Show quit button",
                                  "A purple button next to the stoplights that quits the window's app.",
                                  $prefs.showQuitButton,
                                  off: prefs.disableMouse ? Off.keyboardOnly
                                      : !prefs.showStoplights ? Off.stoplights
                                      : prefs.verticalList && !prefs.verticalShowStoplights ? Off.listStoplights : nil)
                        rowDivider
                        toggleRow("Show hint strip",
                                  "Keyboard shortcut hints at the bottom of the picker.",
                                  $prefs.showHintStrip)
                        rowDivider
                        toggleRow("Show window count",
                                  "The number of windows in the top right of the picker.",
                                  $prefs.showWindowCount,
                                  off: prefs.verticalList && !prefs.verticalShowHeader
                                      ? "The vertical list shows it only with Show top header on."
                                      : nil)
                        rowDivider
                        toggleRow("Show notification badges",
                                  "The count from each app's Dock icon, on its icon in the picker.",
                                  $prefs.showDockBadges)
                        rowDivider
                        toggleRow("Show window title first",
                                  "Put the window title ahead of the app name in each tile and row.",
                                  $prefs.showTitleFirst)
                    }
                }

                section("Vertical mode") {
                    group {
                        toggleRow("Vertical list",
                                  "One window per row instead of a grid.",
                                  $prefs.verticalList)
                        rowDivider
                        toggleRow("Show top header",
                                  "Filter text and window count at the top of the picker.",
                                  $prefs.verticalShowHeader,
                                  off: prefs.verticalList ? nil : Off.listOnly)
                        rowDivider
                        toggleRow("Show preview",
                                  "Window thumbnail at the trailing edge of each row, here and in the Spaces picker.",
                                  $prefs.verticalShowPreview,
                                  off: prefs.showThumbnails ? nil : Off.thumbnails)
                        rowDivider
                        toggleRow("Show stoplights",
                                  "Close, minimize and zoom buttons on each row.",
                                  $prefs.verticalShowStoplights,
                                  off: !prefs.verticalList ? Off.listOnly
                                      : prefs.disableMouse ? Off.keyboardOnly
                                      : prefs.showStoplights ? nil : Off.stoplights)
                    }
                }

                section("Sizing") {
                    group {
                        intSliderRow("Columns", "Number of columns in the grid view.",
                                     shown: "\(prefs.gridColumns)", value: $prefs.gridColumns, in: 3...6,
                                     off: prefs.verticalList ? Off.gridOnly : nil)
                        rowDivider
                        intSliderRow("Grid rows", "Rows visible at once in the grid view.",
                                     shown: "\(prefs.maxGridRows)", value: $prefs.maxGridRows, in: 2...10,
                                     off: prefs.verticalList ? Off.gridOnly : nil)
                        rowDivider
                        intSliderRow("List rows", "Rows visible at once in the list view and the Spaces picker.",
                                     shown: "\(prefs.maxListRows)", value: $prefs.maxListRows, in: 4...20)
                        rowDivider
                        sliderRow("Panel width", "Width of the picker, independent of thumbnail size.",
                                  shown: panelWidthPoints, value: $prefs.panelWidthScale,
                                  in: SwitchPreferences.minPanelWidthScale...SwitchPreferences.maxPanelWidthScale, step: 0.05)
                        rowDivider
                        sliderRow("Thumbnail size", "Height of each window preview.",
                                  shown: "\(Int(prefs.thumbnailHeight)) pt", value: $prefs.thumbnailHeight, in: 80...300, step: 5,
                                  off: prefs.verticalList ? Off.gridOnly : prefs.showThumbnails ? nil : Off.thumbnails)
                        rowDivider
                        sliderRow("App icon size", "Size of the app icon on each tile and list row.",
                                  shown: "\(Int(prefs.appIconSize)) pt", value: $prefs.appIconSize, in: 20...48, step: 2)
                        rowDivider
                        row(title: "Reset sizing",
                            detail: "Restore panel width, columns, rows, thumbnail size, and app icon size.") {
                            Button("Reset") {
                                resetSizing()
                            }
                            .controlSize(.small)
                        }
                    }
                }

            }
            .padding(24)
        }
    }

    // MARK: - Building blocks

    /// Why a setting has no effect right now, shown under its row.
    private enum Off {
        static let keyboardOnly = "Keyboard only is on, so the picker ignores the mouse."
        static let stoplights = "Needs Show stoplights on thumbnails on."
        static let thumbnails = "Needs Show thumbnails on."
        static let listOnly = "Applies only with Vertical list on."
        static let gridOnly = "Not used by the vertical list."
        static let listStoplights = "The vertical list needs Show stoplights on, under Vertical mode."
    }

    /// Why a setting that still matters may not show right now. The row stays live.
    private enum Note {
        static let listPreview = "The vertical list shows them only with Show preview on, under Vertical mode."
        static let listStoplights = "The vertical list shows them only with Show stoplights on, under Vertical mode."
    }


    /// `shown` is the current value with its unit, at the trailing end of the title line; the slider takes the row's width.
    private func sliderRow(_ title: String, _ detail: String, shown: String,
                           value: Binding<Double>, in range: ClosedRange<Double>, step: Double,
                           off: String? = nil) -> some View {
        wideRow(title: title, detail: detail, value: shown, off: off) {
            slider(value: value, in: range, step: step)
                .labelsHidden()
                .tint(prefs.accent.color)
                .accessibilityValue(shown)
        }
    }

    /// Tick marks only where there are few enough stops to read; more draw as a dotted line.
    @ViewBuilder
    private func slider(value: Binding<Double>, in range: ClosedRange<Double>, step: Double) -> some View {
        if (range.upperBound - range.lowerBound) / step <= 10 {
            Slider(value: value, in: range, step: step)
        } else {
            let snap = { (v: Double) in
                min(range.upperBound, max(range.lowerBound, ((v - range.lowerBound) / step).rounded() * step + range.lowerBound))
            }
            Slider(value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = snap($0) }), in: range)
                // Without a step, VoiceOver would move a tenth of the range at a time and skip most stops.
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: value.wrappedValue = snap(value.wrappedValue + step)
                    case .decrement: value.wrappedValue = snap(value.wrappedValue - step)
                    @unknown default: break
                    }
                }
        }
    }

    private func intSliderRow(_ title: String, _ detail: String, shown: String,
                              value: Binding<Int>, in range: ClosedRange<Double>, off: String? = nil) -> some View {
        sliderRow(title, detail, shown: shown, value: Binding(
            get: { Double(value.wrappedValue) },
            set: { value.wrappedValue = Int($0.rounded()) }
        ), in: range, step: 1, off: off)
    }

    private func segmented<Choice: SettingChoice>(_ title: String, _ selection: Binding<Choice>) -> some View {
        Picker(title, selection: selection) {
            ForEach(Choice.allCases) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(prefs.accent.color)
                    .frame(width: 5, height: 5)
                Text(title.uppercased())
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .tracking(1.4)
                    .foregroundStyle(Theme.textSecondary)
                    .accessibilityLabel(title)
                    .accessibilityAddTraits(.isHeader)
            }
            content()
        }
    }

    /// Rows that share one card, separated by rowDivider.
    private func group<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SettingsRowBackground())
    }

    private var rowDivider: some View {
        Divider().opacity(0.5).padding(.horizontal, 14)
    }

    /// Title and detail, with the control on the right. VoiceOver reads the row as its control,
    /// with the detail as the hint. A non-nil `off` greys the row out and says why underneath;
    /// a `note` says why it may not show right now and leaves the row as it is.
    private func row<Trailing: View>(title: String, detail: String, off: String? = nil, note: String? = nil,
                                     @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .center, spacing: 14) {
            rowText(title: title, detail: detail, off: off, note: note)
            Spacer(minLength: 8)
            trailing()
                .disabled(off != nil)
                .opacity(off == nil ? 1 : 0.5)
                .accessibilityLabel(title)
                .accessibilityHint(rowHint(detail, off ?? note))
        }
        .padding(14)
    }

    /// For controls that need the width (sliders, segmented choices): the control sits under the text,
    /// so the detail isn't squeezed into a narrow column. `value` shows at the end of the title line.
    private func wideRow<Control: View>(title: String, detail: String, value: String? = nil,
                                        off: String? = nil, note: String? = nil,
                                        @ViewBuilder control: () -> Control) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                rowText(title: title, detail: detail, off: off, note: note)
                Spacer(minLength: 8)
                if let value {
                    Text(value)
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .opacity(off == nil ? 1 : 0.5)
                        .accessibilityHidden(true)
                }
            }
            control()
                .disabled(off != nil)
                .opacity(off == nil ? 1 : 0.5)
                .accessibilityLabel(title)
                .accessibilityHint(rowHint(detail, off ?? note))
        }
        .padding(14)
    }

    private func rowText(title: String, detail: String, off: String?, note: String?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .medium))
                caption(detail)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .opacity(off == nil ? 1 : 0.5)
            if let reason = off ?? note { noteLine(reason) }
        }
        .accessibilityHidden(true)
    }

    private func noteLine(_ text: String) -> some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "info.circle")
        }
        .font(.system(size: 11))
        .foregroundStyle(Theme.textSecondary)
    }

    private func rowHint(_ detail: String, _ reason: String?) -> String {
        reason.map { "\(detail) \($0)" } ?? detail
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(Theme.textSecondary)
    }

    private func emptyNote(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(Theme.textSecondary)
    }

    private func removeButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(Theme.textSecondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func toggleRow(_ title: String, _ detail: String, _ isOn: Binding<Bool>, off: String? = nil,
                           note: String? = nil) -> some View {
        row(title: title, detail: detail, off: off, note: note) {
            Toggle(title, isOn: isOn)
                .labelsHidden().toggleStyle(.switch)
                .tint(prefs.accent.color)
        }
    }

    private func hotkeyRow(_ label: String, rows: [(String, HotkeyConfig.Slot)], detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 12) {
                Text(label)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 100, alignment: .leading)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(rows, id: \.1) { sub in
                        hotkeyBindingRow(row: label, label: sub.0, slot: sub.1)
                    }
                }
                Spacer()
            }
            if let detail {
                caption(detail)
                    .padding(.leading, 112)
            }
        }
    }

    private func hotkeyBindingRow(row: String, label: String, slot: HotkeyConfig.Slot) -> some View {
        let single = label == "Shortcut"
        let spoken = single ? "\(row) shortcut" : "\(row) \(label) shortcut"
        return HStack(spacing: 8) {
            caption(label)
                .frame(width: 76, alignment: .leading)
            KeyRecorderField(
                binding: model.bindings[slot],
                onCapture: { model.apply($0, to: slot) },
                onUnavailable: { model.recordingUnavailable() },
                accent: prefs.accent.color,
                accessibilityName: spoken
            )
            .frame(width: 150, height: 28)
            if model.bindings[slot] != nil {
                removeButton("Clear \(spoken)") { model.apply(nil, to: slot) }
                    .help(single ? "Clear shortcut" : "Clear \(label.lowercased()) shortcut")
            }
        }
        .frame(height: 28)
    }

    private func accentSwatch(_ choice: SwitchPreferences.AccentChoice) -> some View {
        let active = prefs.accent == choice
        return Button {
            prefs.accent = choice
        } label: {
            ZStack {
                Circle().fill(choice.color)
                if active {
                    Circle()
                        .stroke(Theme.text.opacity(0.9), lineWidth: 2)
                        .padding(-3)
                }
            }
            .frame(width: 26, height: 26)
        }
        .buttonStyle(.plain)
        .help(choice.label)
        .accessibilityLabel(choice.label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct AppOrderDropDelegate: DropDelegate {
    let item: String
    @Binding var current: String?
    let apps: [String]
    let commit: ([String]) -> Void

    func dropEntered(info: DropInfo) {
        guard let from = current, from != item,
              let src = apps.firstIndex(of: from),
              let dst = apps.firstIndex(of: item) else { return }
        var next = apps
        next.remove(at: src)
        next.insert(from, at: dst)
        commit(next)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        current = nil
        return true
    }
}

private extension View {
    /// A card the width of the window, so cards line up whatever their content.
    func settingsCard() -> some View {
        padding(14).frame(maxWidth: .infinity, alignment: .leading).background(SettingsRowBackground())
    }
}
