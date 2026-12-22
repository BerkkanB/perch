import SwiftUI

/// The panes of the Settings window.
enum SettingsTab: CaseIterable, Identifiable {
    case general, notch, agents, standby, stayAwake, shortcuts, data, permissions

    var id: Self { self }

    /// As the sidebar groups them: your agents, how Perch looks, what it does, and the rest.
    static let groups: [[SettingsTab]] = [[.agents], [.general, .notch], [.standby, .stayAwake], [.shortcuts, .data], [.permissions]]

    var title: String {
        switch self {
        case .general: "General"
        case .notch: "Notch"
        case .agents: "Agents"
        case .standby: "StandBy"
        case .stayAwake: "Stay Awake"
        case .shortcuts: "Shortcuts"
        case .data: "Network Data"
        case .permissions: "Permissions"
        }
    }

    /// What else finds the pane, besides its title.
    private var keywords: String {
        switch self {
        case .general: "update version check github login startup menu bar tour debug log troubleshooting"
        case .notch: "width wide narrow owl character always hide show camera hover message badge icon text light glow line pills"
        case .agents: "claude code connect hooks sort order session list approval permission request sound"
        case .standby: "clock lock touch id password idle screen keyboard gestures"
        case .stayAwake: "sleep battery heat lid awake server script"
        case .shortcuts: "keyboard hotkey keys allow deny later approval permission request"
        case .data: "traffic internet usage alert limit wifi"
        case .permissions: "accessibility notifications password sudo admin tour"
        }
    }

    func matches(_ search: String) -> Bool {
        let words = search.lowercased().split(separator: " ")
        let text = (title + " " + keywords).lowercased()
        return words.allSatisfy { text.contains($0) }
    }

    @MainActor @ViewBuilder
    var view: some View {
        switch self {
        case .general: GeneralSettings()
        case .notch: NotchSettings()
        case .agents: AgentSettings()
        case .standby: StandBySettings()
        case .stayAwake: StayAwakeSettings()
        case .shortcuts: ShortcutSettings()
        case .data: DataSettings()
        case .permissions: PermissionSettings()
        }
    }
}

/// Which pane shows, and the ones before and after it for the back and forward buttons.
@MainActor
@Observable
final class SettingsNavigation {
    private(set) var tab = SettingsTab.general
    private var back: [SettingsTab] = []
    private var forward: [SettingsTab] = []
    var search = ""

    /// The groups with a pane the search finds.
    var shownGroups: [[SettingsTab]] {
        SettingsTab.groups.map { $0.filter { search.isEmpty || $0.matches(search) } }.filter { !$0.isEmpty }
    }

    /// The pane `step` rows further down the sidebar, for the arrow keys.
    func move(_ step: Int) {
        let shown = Array(shownGroups.joined())
        guard let index = shown.firstIndex(of: tab), shown.indices.contains(index + step) else { return }
        go(to: shown[index + step])
    }

    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }

    func go(to tab: SettingsTab) {
        guard tab != self.tab else { return }
        back.append(self.tab)
        forward = []
        self.tab = tab
    }

    func goBack() {
        guard let previous = back.popLast() else { return }
        forward.append(tab)
        tab = previous
    }

    func goForward() {
        guard let next = forward.popLast() else { return }
        back.append(tab)
        tab = next
    }
}

struct SettingsRoot: View {
    @Environment(AppModel.self) private var app
    @Bindable var navigation: SettingsNavigation

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            // Every pane fits in the smallest window, so it needn't scroll; a scroll view would
            // leave the title bar's room twice.
            Group {
                VStack(spacing: 14) {
                    SidebarSearch(text: $navigation.search)
                    if navigation.shownGroups.isEmpty {
                        Text("No Results").foregroundStyle(.secondary).padding(.top, 20)
                    }
                    ForEach(navigation.shownGroups, id: \.first) { group in
                        VStack(spacing: 1) {
                            ForEach(group) { tab in
                                SidebarRow(tab: tab, isSelected: tab == navigation.tab) { navigation.go(to: tab) }
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    // To General, where updates are.
                    Button { navigation.go(to: .general) } label: {
                        Text("Perch \(app.updates.current)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .frame(maxHeight: .infinity, alignment: .top)
            }
            .focusable()
            .focusEffectDisabled()
            .onMoveCommand { direction in
                if direction == .down { navigation.move(1) } else if direction == .up { navigation.move(-1) }
            }
            .frame(minWidth: 205)
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(min: 205, ideal: 215, max: 260)
        } detail: {
            navigation.tab.view
                .id(navigation.tab)
                .navigationTitle(navigation.tab.title)
                .toolbar {
                    ToolbarItemGroup(placement: .navigation) {
                        Button("Back", systemImage: "chevron.backward") { navigation.goBack() }
                            .disabled(!navigation.canGoBack)
                        Button("Forward", systemImage: "chevron.forward") { navigation.goForward() }
                            .disabled(!navigation.canGoForward)
                    }
                }
        }
    }
}

/// The system's own sidebar search field only shows above a `List`, whose rows can't have this
/// sidebar's spacing and selection.
private struct SidebarSearch: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search Settings", text: $text)
                .textFieldStyle(.plain)
                .onExitCommand { text = "" }
            if !text.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { text = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(.primary.opacity(0.07), in: Capsule())
    }
}

/// A row of the sidebar. The picked one has a quiet gray behind it: the accent color would drown
/// the icons.
private struct SidebarRow: View {
    let tab: SettingsTab
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                PaneIcon(tab: tab)
                Text(tab.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
            .background(.primary.opacity(isSelected ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The gray note under a group.
struct Footnote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsPage<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        Form { content }
            .formStyle(.grouped)
            // Perch's own orange, whatever accent the Mac has.
            .tint(Palette.stayAwake)
    }
}

/// The first card of a pane: what it's about in a line, with its main switch or button. What
/// belongs to it, such as a drawing, goes in the same section below it.
struct PaneHeader<Control: View>: View {
    let tab: SettingsTab
    let text: String
    @ViewBuilder var control: Control

    var body: some View {
        HStack(spacing: 12) {
            PaneIcon(tab: tab, scale: 1.8)
            VStack(alignment: .leading, spacing: 2) {
                Text(tab.title).font(.headline)
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 16)
            control
        }
        .padding(.vertical, 4)
    }
}
