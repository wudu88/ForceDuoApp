import SwiftUI

/// Developer builds: test output goes to stderr and to Library/fd-report.txt (readable over SSH).
private func fdReport(_ text: String) {
    FileHandle.standardError.write(Data(text.utf8))
    try? text.write(toFile: NSHomeDirectory() + "/Library/fd-report.txt", atomically: true, encoding: .utf8)
}

@main
struct ForceDuoApp: App {
    @State private var catalog = AppCatalog()

    init() {
        // Test switches exist in developer builds only.
        let args = FDEngine.verbose ? FDArguments() : []
        if args.contains("--fd-rescan") { UserDefaults.standard.removeObject(forKey: "FDStoreDirectory") }
        if let arg = args.first(where: { $0.hasPrefix("--fd-dryrun=") }) {
            let id = String(arg.dropFirst("--fd-dryrun=".count))
            DispatchQueue.global().async {
                let text: String
                do {
                    text = try FDEngine.shared.applyVersions([id: SDKVersion.target.triple], dryRun: true)
                } catch {
                    text = "FAILED: \(error.localizedDescription)"
                }
                fdReport((("FD_REPORT\n" + text + "\n" + FDEngine.shared.lastLog + "\nEND_FD_REPORT\n")))
                exit(0)
            }
        }
        if let arg = args.first(where: { $0.hasPrefix("--fd-apply=") }) {
            // --fd-apply=<bundle id>=<major>.<minor>.<patch>: real write, developer builds only.
            let parts = arg.dropFirst("--fd-apply=".count).split(separator: "=")
            let triple = parts.count == 2 ? parts[1].split(separator: ".").compactMap { Int($0) } : []
            DispatchQueue.global().async {
                var text = "FAILED: bad --fd-apply argument"
                if triple.count == 3 {
                    do {
                        text = try FDEngine.shared.applyVersions([String(parts[0]): triple.map { NSNumber(value: $0) }], dryRun: false)
                    } catch {
                        text = "FAILED: \(error.localizedDescription)"
                    }
                }
                fdReport("FD_REPORT\n" + text + "\n" + FDEngine.shared.lastLog + "\nEND_FD_REPORT\n")
                exit(0)
            }
        }
        if let arg = args.first(where: { $0.hasPrefix("--fd-probe=") }) {
            let path = String(arg.dropFirst("--fd-probe=".count))
            var method: NSString?
            let handle = FDGrantAccess(path, &method)
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: path).count) ?? -1
            let text = "group=\(FDResolvedAppGroup() ?? "nil") handle=\(handle) method=\(method ?? "-") entries=\(entries)\n" + FDLastGrantDiagnostic()
            fdReport((("FD_REPORT\n" + text + "\nEND_FD_REPORT\n")))
            exit(0)
        }
        if args.contains("--fd-reloadtest") {
            DispatchQueue.global().async {
                let text: String
                do { text = try FDEngine.shared.reloadLaunchServices() } catch { text = "FAILED: \(error.localizedDescription)" }
                fdReport((("FD_REPORT\n" + text + "\n" + FDEngine.shared.lastLog + "\nEND_FD_REPORT\n")))
                exit(0)
            }
        }
        if args.contains("--fd-dump") {
            DispatchQueue.global().async {
                let text: String
                do { text = try FDEngine.shared.exportDiagnostics() } catch {
                    text = "FAILED: \(error.localizedDescription)\n\(FDEngine.shared.lastLog)"
                }
                fdReport((("FD_REPORT\n" + text + "\nEND_FD_REPORT\n")))
                exit(0)
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(catalog)
                .task {
                    let debugRun = FDEngine.verbose && FDArguments().contains { $0.hasPrefix("--fd-dryrun=") || $0 == "--fd-dump" || $0 == "--fd-reloadtest" || $0.hasPrefix("--fd-probe=") || $0.hasPrefix("--fd-apply=") }
                    if !debugRun { await catalog.reload() }
                }
        }
    }
}

struct RootView: View {
    @Environment(AppCatalog.self) private var catalog
    @AppStorage("FDAppLanguage") private var language = "zh-Hans"
    @State private var filter: AppFilter = .legacy
    @State private var tab = 0
    @State private var respringAfterResultDismissal = false

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack {
                AppListView(filter: $filter, language: $language)
            }
            .tabItem { Label("Apps", systemImage: "square.grid.2x2") }
            .tag(0)
            NavigationStack {
                OverviewView(filter: $filter, tab: $tab, language: $language)
            }
            .tabItem { Label("About", systemImage: "info.circle") }
            .tag(1)
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 60)
                .onEnded { value in
                    guard abs(value.translation.width) > abs(value.translation.height) * 2 else { return }
                    if value.translation.width < -60 { tab = min(tab + 1, 1) }
                    if value.translation.width > 60 { tab = max(tab - 1, 0) }
                }
        )
        .alert("Error", isPresented: Binding(get: { catalog.errorMessage != nil }, set: { if !$0 { catalog.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(catalog.errorMessage ?? "")
        }
        .sheet(isPresented: Binding(get: { catalog.resultMessage != nil }, set: { if !$0 { catalog.resultMessage = nil } }), onDismiss: {
            guard respringAfterResultDismissal else { return }
            respringAfterResultDismissal = false
            // Present from the root only after the result sheet has fully
            // dismissed: presenting from the sheet itself could silently
            // no-op (tap did nothing, no black respring page), while the
            // Overview button presenting from the root worked.
            LiveApplySection.respring {
                catalog.errorMessage = fdLocalized("Could not open the respring page. Use Respring in About instead.")
            }
        }) {
            ResultSheet(message: catalog.resultMessage ?? "") {
                respringAfterResultDismissal = true
                catalog.resultMessage = nil
            }
                .environment(\.locale, Locale(identifier: language))
        }
        .environment(\.locale, Locale(identifier: language))
        .id(language)
    }
}


/// Language switcher, styled after YueDu's import bar button
/// (MakeImportBarItem): plain, no background, globe + text, fixed
/// 76x36 so the system keeps it in the title row. Shared by both tabs.
struct LanguageMenuButton: View {
    @Binding var language: String
    var body: some View {
        Menu {
            Picker("Language", selection: $language) {
                Text(verbatim: "简体中文").tag("zh-Hans")
                Text(verbatim: "English").tag("en")
                Text(verbatim: "Tiếng Việt").tag("vi")
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "globe")
                Text(verbatim: language == "zh-Hans" ? "中文" : language == "vi" ? "VI" : "EN")
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .frame(width: 76, height: 36)
            .contentShape(Rectangle())
            .fixedSize()
        }
        .buttonStyle(.plain)
        .labelStyle(.titleAndIcon)
    }
}

// MARK: - About tab

struct OverviewView: View {
    @Environment(AppCatalog.self) private var catalog
    @Binding var filter: AppFilter
    @Binding var tab: Int
    @Binding var language: String
    @State private var showTargetPicker = false

    var body: some View {
        List {
            Section {
                HeaderCard(filter: $filter, tab: $tab)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            Section("Device") {
                LabeledContent("Model", value: FDEngine.deviceModel())
                LabeledContent("iOS", value: UIDevice.current.systemVersion)
                LabeledContent("Target SDK") {
                    Button {
                        showTargetPicker = true
                    } label: {
                        HStack(spacing: 4) {
                            Text(catalog.targetSDK.description).foregroundStyle(.blue)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .popover(isPresented: $showTargetPicker,
                             attachmentAnchor: .rect(.bounds),
                             arrowEdge: .trailing) {
                        TargetSDKPicker(current: catalog.targetSDK) { value in
                            if let valid = SDKVersion(validating: value.description) {
                                catalog.targetSDK = valid
                            }
                        }
                        .presentationCompactAdaptation(.popover)
                    }
                }
                NavigationLink("Report for the developer") { LogView() }
                NavigationLink("Apply without restarting") {
                    ScrollView { LiveApplySection().padding() }.navigationTitle("Without restarting")
                }
            }
            Section("My Homepage") {
                HomeLinkRow(icon: "github-mark", title: "GitHub Repository", value: "wudu88/ForceDuoApp",
                            url: "https://github.com/wudu88/ForceDuoApp")
                HomeLinkRow(icon: "coolapk-icon", title: "Coolapk Profile", value: "我要De飞翔",
                            url: "http://www.coolapk.com/u/35623996")
            }
            Section("Credits") {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "hotd0g").font(.subheadline.monospaced().weight(.semibold))
                    Text("Sandbox escape for iOS 15.0 – 27.3 by Simon Münch (lostfnm), licensed under GPL-3.0.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "worse_query").font(.subheadline.monospaced().weight(.semibold))
                    Text("Sandbox extension PoC by Taj C (forcequit), licensed under GPL-3.0.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "NeoSpring").font(.subheadline.monospaced().weight(.semibold))
                    Text(verbatim: "WebKit respring technique by neonmodder123, skadz108 and rooootdev; page from GestaltX / Ketamine (GPL-3.0).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Force Duo")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { LanguageMenuButton(language: $language) }
                .sharedBackgroundVisibility(.hidden)
        }
    }
}

struct HomeLinkRow: View {
    let icon: String
    let title: LocalizedStringKey
    let value: String
    let url: String
    var body: some View {
        Link(destination: URL(string: url)!) {
            HStack(spacing: 12) {
                Group {
                    if icon == "github-mark" {
                        // Transparent template mark: primary renders black in
                        // light mode and white in dark mode automatically.
                        Image(icon)
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                            .foregroundStyle(.primary)
                    } else {
                        Image(icon)
                            .resizable()
                            .scaledToFit()
                    }
                }
                .frame(width: 30, height: 30)
                .clipShape(.rect(cornerRadius: 8))
                Text(title).foregroundStyle(.green)
                Spacer()
                Text(verbatim: value)
                    .foregroundStyle(.blue)
                    .lineLimit(1)
                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.blue)
            }
            .contentShape(Rectangle())
        }
    }
}

/// Pick a target SDK from the real release sequence, 27.0 through the
/// current system version. Known point releases are listed; the upper
/// bound and the x.y steps are generated from the running system, so
/// a system upgrade extends the list automatically.
struct TargetSDKPicker: View {
    let current: SDKVersion
    let onPick: (SDKVersion) -> Void
    @Environment(\.dismiss) private var dismiss

    static var choices: [SDKVersion] {
        let system = SDKVersion.system
        var set: Set<SDKVersion> = [
            SDKVersion(major: 27, minor: 0, patch: 0),
            SDKVersion(major: 27, minor: 1, patch: 0),
            SDKVersion(major: 27, minor: 2, patch: 0),
            SDKVersion(major: 27, minor: 2, patch: 1),
            SDKVersion(major: 27, minor: 3, patch: 0),
            SDKVersion(major: 27, minor: 3, patch: 1),
        ]
        if system.major >= 27 {
            for minor in 0...max(system.minor, 0) {
                set.insert(SDKVersion(major: system.major, minor: minor, patch: 0))
            }
            if system.patch > 0 {
                for patch in 1...system.patch {
                    set.insert(SDKVersion(major: system.major, minor: system.minor, patch: patch))
                }
            }
            set.insert(system)
        }
        return set.filter { $0 >= SDKVersion(major: 27, minor: 0, patch: 0) && $0 <= system }.sorted()
    }

    // Compact popover table copied from YingKu's site switcher
    // (SitePopoverVC): 38pt rows, 24pt left inset, 15pt text, blue
    // semibold checkmark at the right for the current item, tap to
    // pick and dismiss. No title, no footer.
    var body: some View {
        List {
            ForEach(Self.choices, id: \.self) { version in
                Button {
                    dismiss()
                    onPick(version)
                } label: {
                    HStack(spacing: 0) {
                        Text(verbatim: version.description)
                            .font(.system(size: 15))
                            .foregroundStyle(.primary)
                        Spacer()
                        if version == current {
                            Image(systemName: "checkmark")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.blue)
                                .frame(width: 20)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets(top: 0, leading: 24, bottom: 0, trailing: 12))
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollDisabled(true)
        .environment(\.defaultMinListRowHeight, 38)
        .frame(width: 200, height: 38 * CGFloat(Self.choices.count))
    }
}

struct HeaderCard: View {
    @Environment(AppCatalog.self) private var catalog
    @Binding var filter: AppFilter
    @Binding var tab: Int

    private func open(_ item: AppFilter) {
        filter = item
        tab = 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "iphone.gen3.radiowaves.left.and.right")
                    .font(.title2)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading) {
                    Text("The iOS 27 look for every app").font(.headline)
                    Text("Force SDK \(catalog.targetSDK.description) for apps built with an older one").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 8) {
                StatPill(value: catalog.count(.all), title: AppFilter.all.title, tint: .primary) { open(.all) }
                StatPill(value: catalog.count(.legacy), title: AppFilter.legacy.title, tint: .blue) { open(.legacy) }
                StatPill(value: catalog.count(.forced), title: AppFilter.forced.title, tint: .green) { open(.forced) }
                StatPill(value: catalog.count(.native), title: AppFilter.native.title, tint: .secondary) { open(.native) }
            }
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
        .padding(.top, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .contentShape(.rect(cornerRadius: 24))
        .onTapGesture { tab = 0 }
        .padding(.vertical, 6)
    }
}

struct StatPill: View {
    let value: Int, title: LocalizedStringKey, tint: Color
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text("\(value)").font(.title3.bold().monospacedDigit()).foregroundStyle(tint)
                Text(title).font(.caption2).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .glassEffect(.regular.tint(tint.opacity(0.12)), in: .rect(cornerRadius: 14))
            .contentShape(.rect(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - App list

/// Search placement by form. Always-drawer forms pass the placement
/// explicitly; wide portrait passes none, keeping the system default
/// (automatic) behaviour exactly as before round 15: explicit
/// .automatic there left neither field nor button after scrolling
/// (round 19 screenshot), default placement collapses correctly.
private struct SearchableByForm: ViewModifier {
    @Binding var search: String
    @Binding var presented: Bool
    let alwaysDrawer: Bool
    func body(content: Content) -> some View {
        if alwaysDrawer {
            content.searchable(text: $search, isPresented: $presented,
                               placement: .navigationBarDrawer(displayMode: .always),
                               prompt: Text("Search apps or bundle IDs"))
        } else {
            content.searchable(text: $search, isPresented: $presented,
                               prompt: Text("Search apps or bundle IDs"))
        }
    }
}

struct AppListView: View {
    @Environment(AppCatalog.self) private var catalog
    @Binding var filter: AppFilter
    @Binding var language: String
    @State private var search = ""
    @State private var searchPresented = false
    @State private var scrolledPastSearchField = false
    @State private var viewSize = CGSize.zero
    @State private var confirm = false
    @State private var confirmStuck = false
    @State private var trailingSafeInset: CGFloat = 0

    /// Wide portrait = inner screen upright (iPad-like width), the
    /// one form where the system collapses the search field into
    /// its own toolbar button.
    private var isWidePortrait: Bool {
        viewSize.height > viewSize.width && viewSize.width >= 600
    }
    /// Outer screen and inner landscape: drawer-always, so the field
    /// is expanded by default on open instead of folded away until
    /// pull-down (device screenshot round 21). Inner portrait keeps
    /// automatic: drawer-always there stayed pinned as a floating
    /// layer over the scrolled list (probe round 18).
    private var usesAlwaysDrawer: Bool { !isWidePortrait }
    /// Drawer-always does not collapse on scroll: the field stays
    /// visible, so a custom magnifier would duplicate it. The only
    /// automatic form (wide portrait) collapses into the system's
    /// own toolbar button. So no form needs the custom button now;
    /// the gate stays explicit in case placement rules change.
    private var showsCustomSearchButton: Bool {
        return scrolledPastSearchField && !searchPresented && !isWidePortrait
            && !usesAlwaysDrawer
    }

    var body: some View {
        let items = catalog.apps(for: filter, search: search)
        List {
            Section {
                FilterCapsule(filter: $filter)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                    .listRowSeparator(.hidden)
            }
            if catalog.loading && catalog.apps.isEmpty {
                HStack { Spacer(); ProgressView("Reading the app list…"); Spacer() }
                    .listRowBackground(Color.clear)
            } else if items.isEmpty {
                ContentUnavailableView(search.isEmpty ? LocalizedStringKey("No apps") : LocalizedStringKey("No results"),
                                       systemImage: filter.symbol,
                                       description: Text(catalog.apps.isEmpty ? LocalizedStringKey("The app list could not be read yet.") : LocalizedStringKey("Try another filter.")))
                    .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(items) { app in
                        AppRow(app: app)
                    }
                } footer: {
                    Text("Turn an app on to force SDK \(catalog.targetSDK.description). Turn a forced app off to restore its original SDK. Touch and hold an app that is stuck on SDK \(catalog.targetSDK.description) to send it back to the legacy SDK.")
                }
            }
        }
        .contentMargins(.bottom, 90, for: .scrollContent)
        .listSectionSpacing(16)
        .navigationTitle("Apps")
        // Placement by form, one geometry truth (isWidePortrait):
        // outer / inner landscape drawer-always so the field is
        // expanded on open (automatic folded it until pull-down,
        // round 21 screenshot); inner portrait system default
        // (automatic), where always pinned the field over the
        // scrolled list (probe round 18). No title display mode.
        .modifier(SearchableByForm(search: $search,
                                   presented: $searchPresented,
                                   alwaysDrawer: usesAlwaysDrawer))
        .onScrollGeometryChange(for: Bool.self) { g in
            g.contentOffset.y + g.contentInsets.top > 72
        } action: { _, v in
            scrolledPastSearchField = v
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { viewSize = $0 }
        .refreshable { await catalog.reload() }
        .toolbar {
            // Trailing, not leading: with a large title, SwiftUI puts
            // leading items on their own row above the title, outside
            // the title bar. YueDu's import button lives in the title
            // row on the trailing side; the fixed wide frame keeps it
            // there instead of sinking into the Duo right rail.
            ToolbarItem(placement: .topBarTrailing) { LanguageMenuButton(language: $language) }
            .sharedBackgroundVisibility(.hidden)
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
            if showsCustomSearchButton {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        searchPresented = true
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if !catalog.unknownTargetApps.isEmpty {
                        Button("Revert apps stuck on SDK \(catalog.targetSDK.description)…", systemImage: "clock.arrow.circlepath") { confirmStuck = true }
                        Divider()
                    }
                    Button("Reload", systemImage: "arrow.clockwise") { Task { await catalog.reload() } }
                    if FDEngine.verbose {
                        Button("Export diagnostics", systemImage: "stethoscope") {
                            Task.detached { _ = try? FDEngine.shared.exportDiagnostics() }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
            }
        }
        // Floating bar only: inset 10pt from the list card edges.
        // List and strip margins untouched.
        .background {
            GeometryReader { geo in
                Color.clear
                    .onAppear { trailingSafeInset = geo.safeAreaInsets.trailing }
                    .onChange(of: geo.safeAreaInsets) { _, v in trailingSafeInset = v.trailing }
            }
        }
        .overlay(alignment: .bottom) {
            ApplyBar(confirm: $confirm)
                // Inset 10pt from the list card edges on both sides.
                // Overlay already sits inside the safe area (right rail
                // excluded), so trailing is just the 10pt inset on the
                // outer screen; elsewhere card margin 20 + 10.
                .padding(.leading, 30)
                .padding(.trailing, trailingSafeInset > 40 ? 10 : 30)
                .padding(.bottom, 8)
        }
        .confirmationDialog("Revert apps stuck on SDK \(catalog.targetSDK.description)?", isPresented: $confirmStuck, titleVisibility: .visible) {
            Button("Mark \(catalog.unknownTargetApps.count) apps as legacy") { catalog.markLegacy(catalog.unknownTargetApps) }
        } message: {
            Text("Force Duo has no record of these apps, so it cannot tell a forced app from one really built with this SDK. They will be set to SDK \(SDKVersion.legacyFallback.description) on the next Apply. To do this for one app only, touch and hold it in the list.")
        }
        .sensoryFeedback(.success, trigger: catalog.forced)
    }
}

/// Category capsule sized like the duan top capsule: 40 total, 36 inner, spacing 0.
struct FilterCapsule: View {
    @Binding var filter: AppFilter
    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppFilter.allCases) { item in
                Button {
                    filter = item
                } label: {
                    Text(item.title)
                        .font(.subheadline.weight(filter == item ? .semibold : .regular))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(filter == item ? Color.secondary.opacity(0.35) : Color.clear, in: .capsule)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .frame(height: 40)
        .glassEffect(.regular, in: .capsule)
    }
}

struct AppRow: View {
    @Environment(AppCatalog.self) private var catalog
    let app: InstalledApp

    var body: some View {
        let status = catalog.status(of: app)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                AppIcon(id: app.id, name: app.name)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name).font(.body.weight(.medium)).lineLimit(1)
                    Text(app.id).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: catalog.binding(for: app))
                    .labelsHidden()
                    .disabled(!catalog.canToggle(app))
            }
            HStack(spacing: 6) {
                if !app.storeSigned { Tag(text: Text("Sideload"), tint: .purple) }
                Tag(text: Text(verbatim: "SDK \(app.sdk)"), tint: .secondary)
                Tag(text: Text(status.label), tint: status.tint)
                // Direction tag only when a change is queued, showing
                // the exact version that will be written (pendingChanges
                // is the single truth): target when enabling, the
                // recorded original when restoring -- marked guessed
                // when that original was never really seen.
                if let desired = catalog.pendingChanges[app.id] {
                    let guessed = desired != catalog.targetSDK && catalog.restoreIsGuessed(app)
                    Tag(text: desired == catalog.targetSDK ? Text(verbatim: "→ \(desired)")
                              : guessed ? Text("→ guessed") + Text(verbatim: " \(desired)")
                              : Text("→ original") + Text(verbatim: " \(desired)"),
                        tint: desired == catalog.targetSDK ? .green : .red)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.vertical, 2)
        .contentShape(.rect)
        .onTapGesture {
            guard catalog.canToggle(app) else { return }
            catalog.binding(for: app).wrappedValue.toggle()
        }
        .contextMenu {
            if catalog.canMarkLegacy(app) {
                Button("Revert to legacy SDK", systemImage: "clock.arrow.circlepath") { catalog.markLegacy([app]) }
            }
            if catalog.canUnmarkLegacy(app) {
                Button("Keep SDK \(catalog.targetSDK.description)", systemImage: "checkmark.seal") { catalog.unmarkLegacy(app) }
            }
        }
    }
}

struct Tag: View {
    let text: Text, tint: Color
    var body: some View {
        text
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(tint)
            .background(tint.opacity(0.14), in: .capsule)
    }
}

struct AppIcon: View {
    @Environment(AppCatalog.self) private var catalog
    let id: String, name: String
    var body: some View {
        Group {
            if let image = catalog.icons[id] {
                Image(uiImage: image).resizable()
            } else {
                ZStack {
                    LinearGradient(colors: [.blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Text(String(name.prefix(1)).uppercased()).font(.title3.bold()).foregroundStyle(.white)
                }
            }
        }
        .frame(width: 44, height: 44)
        .clipShape(.rect(cornerRadius: 10, style: .continuous))
    }
}

struct ApplyBar: View {
    @Environment(AppCatalog.self) private var catalog
    @Binding var confirm: Bool
    @State private var showPending = false

    var body: some View {
        let pending = catalog.pendingChanges
        HStack(spacing: 8) {
            // Left text counts queued changes, not the selection:
            // untouched = 0, switching a legacy app on or a forced
            // app off each adds one. Tapping it opens the queue.
            Button { showPending = true } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(pending.isEmpty ? LocalizedStringKey("No changes") : LocalizedStringKey("\(pending.count) pending changes"))
                        .font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                    Text("\(pending.count) apps selected").font(.caption).lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(.secondary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .sheet(isPresented: $showPending) { PendingSheet() }
            Spacer(minLength: 4)
            // Select-all lives here, not buried in the more menu.
            // Same spec as Apply: glass capsule, headline
            // semibold, 48pt tall -- measured system round-button
            // diameter. Apply is the prominent variant.
            Menu {
                Button("Select all legacy apps", systemImage: "checklist") { catalog.selectAllLegacy() }
                Button("Deselect all", systemImage: "xmark.circle") { catalog.deselectAll() }
            } label: {
                // Explicit Text: Label's title did not pick up the
                // in-app locale inside Menu (showed "Select" in zh).
                // Frame lives on the label with glassEffect applied
                // to it: .glass buttonStyle ignores an outer frame,
                // so the capsule never reached 48pt.
                HStack(spacing: 6) {
                    Image(systemName: "checklist")
                    Text("Select")
                }
                .font(.headline.weight(.semibold))
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 18)
                .frame(height: 48)
                .glassEffect(.regular.interactive(), in: .capsule)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            Button {
                confirm = true
            } label: {
                Group {
                    if catalog.applying {
                        ProgressView()
                    } else {
                        HStack(spacing: 6) {
                            Image(systemName: "bolt.fill")
                            Text("Apply")
                        }
                    }
                }
                .font(.headline.weight(.semibold))
                .foregroundStyle(pending.isEmpty || catalog.applying || catalog.loading ? Color.secondary : Color.white)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 18)
                .frame(height: 48)
                .glassEffect(.regular.tint(pending.isEmpty || catalog.applying || catalog.loading ? Color.gray.opacity(0.25) : Color.blue).interactive(), in: .capsule)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .disabled(pending.isEmpty || catalog.applying || catalog.loading)
            // Anchored to the Apply button itself so the popover
            // rises from the floating bar; attached to the list it
            // anchored at the top of the screen instead.
            .confirmationDialog("Apply the changes?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Apply \(catalog.pendingChanges.count) changes") { Task { await catalog.apply() } }
            } message: {
                Text("A backup is kept inside Force Duo first. Afterwards only the Home Screen is restarted (respring), not the phone.")
            }
        }
        // Buttons sit 7pt from the bar's top, bottom and right
        // edges alike; only the text side keeps a wider inset.
        .padding(.leading, 16).padding(.trailing, 7).padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .glassEffect(.regular, in: .capsule)
    }
}

/// Queued changes, grouped restore vs enable, each removable
/// (removing reverts that switch intent to the actual state).
struct PendingSheet: View {
    @AppStorage("FDAppLanguage") private var language = "zh-Hans"
    @Environment(AppCatalog.self) private var catalog
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let items = catalog.pendingItems
        let restores = items.filter(\.isRestore)
        let enables = items.filter { !$0.isRestore }
        NavigationStack {
            Group {
                if items.isEmpty {
                    ContentUnavailableView("No changes", systemImage: "checkmark.circle")
                } else {
                    List {
                        if !restores.isEmpty {
                            Section("To restore") { rows(restores) }
                        }
                        if !enables.isEmpty {
                            Section("To enable") { rows(enables) }
                        }
                    }
                }
            }
            .navigationTitle("Pending changes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // Separate items with a fixed spacer: one
                // ToolbarItemGroup merges both into a single
                // glass capsule on Duo.
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Remove All", role: .destructive) { catalog.removeAllPending() }
                        .disabled(items.isEmpty)
                }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .environment(\.locale, Locale(identifier: language))
    }

    @ViewBuilder
    private func rows(_ items: [AppCatalog.PendingItem]) -> some View {
        ForEach(items) { item in
            HStack(spacing: 12) {
                AppIcon(id: item.app.id, name: item.app.name)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.app.name).lineLimit(1)
                    (!item.isRestore ? Text(verbatim: "SDK \(item.app.sdk) → \(item.desired)")
                     : item.guessed ? Text(verbatim: "SDK \(item.app.sdk) ") + Text("→ guessed") + Text(verbatim: " \(item.desired)")
                     : Text(verbatim: "SDK \(item.app.sdk) ") + Text("→ original") + Text(verbatim: " \(item.desired)"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Remove", role: .destructive) { catalog.removePending(item.app) }
                    .buttonStyle(.bordered)
            }
        }
    }
}

struct ResultSheet: View {
    @AppStorage("FDAppLanguage") private var language = "zh-Hans"
    let message: String
    let onRespring: () -> Void
    @Environment(AppCatalog.self) private var catalog
    @Environment(\.dismiss) private var dismiss
    // Layout follows Duyue reader sheets (BookmarkVC /
    // ManageGroupVC in liuyue main.m): no NavigationStack /
    // toolbar at all -- on Duo the nav bar squeezes bar items
    // into the right rail (probe: leading X landed x 405..430).
    // Instead a content row pinned to the sheet's own bounds,
    // 16pt each side, both buttons 48pt, same row. Sheet width
    // itself stops at the usable-area edge (x 8..382); margins
    // are measured inside the sheet, like Duyue.
    var body: some View {
        NavigationStack {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Label("Done", systemImage: "checkmark.seal.fill")
                        .font(.title2.bold()).foregroundStyle(.green)
                    Text(message).textSelection(.enabled)
                    if !catalog.reloadSucceeded {
                        LiveApplySection()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .padding(.top, 64)
            }
        }
        // Manual top row from the sheet's own top edge (Duyue
        // BookmarkVC: frame y=16), not below the nav safe area.
        .ignoresSafeArea(.container, edges: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .close) { dismiss() }
            }
        }
        }
        .overlay(alignment: .topLeading) {
          Group {
        if catalog.reloadSucceeded {
            Button {
                onRespring()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                    Text("Respring")
                }
                .font(.body.weight(.semibold))
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 18)
                .frame(height: 34)
                .contentShape(.capsule)
            }
            // Same system prominent button as Overview's working
            // Respring button. The previous plain button with an
            // interactive glass label had a different hit area /
            // layering in the sheet and taps could do nothing.
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
        }
          }
          .padding(.leading, 16)
          .padding(.top, 16)
        }
        .environment(\.locale, Locale(identifier: language))
        .presentationDetents([.medium, .large])
    }
}

/// Experimental route that avoids the restart: reload lsd, then restart SpringBoard.
struct LiveApplySection: View {
    @Environment(AppCatalog.self) private var catalog

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            Text("Without restarting (experimental)").font(.headline)
            Text("Step 1 loads the change. Step 2 restarts the Home Screen (respring); the phone may briefly show the Lock Screen.")
                .font(.footnote).foregroundStyle(.secondary)
            Button {
                Task { await catalog.reloadLaunchServices() }
            } label: {
                if catalog.reloading { ProgressView() } else { Label("1. Load the change", systemImage: "arrow.triangle.2.circlepath") }
            }
            .buttonStyle(.bordered)
            .disabled(catalog.reloading)
            if let text = catalog.reloadMessage {
                Text(text).font(.footnote).foregroundStyle(catalog.reloadSucceeded ? .green : .orange).textSelection(.enabled)
            }
            Button {
                LiveApplySection.respring {
                    catalog.errorMessage = fdLocalized("Could not open the respring page. Use Respring in About instead.")
                }
            } label: {
                Label("2. Respring", systemImage: "sparkles")
            }
            .buttonStyle(.borderedProminent)
            .disabled(catalog.reloading)
        }
    }

    static func respring(onFailure: @escaping () -> Void = {}) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        // Always present from the root view controller, the same path as
        // Overview. Never walk to the topmost presented controller: from
        // the result sheet that presentation could silently do nothing.
        guard let host = scene?.windows.first(where: \.isKeyWindow)?.rootViewController ?? scene?.windows.first?.rootViewController,
              host.presentedViewController == nil else {
            onFailure()
            return
        }
        respring_present(host) { presented in
            if !presented { onFailure() }
        }
    }
}

struct LogView: View {
    @Environment(AppCatalog.self) private var catalog
    private var report: String {
        "Force Duo \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") · iOS \(UIDevice.current.systemVersion) · \(FDEngine.deviceModel())\n" + catalog.engineLog
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("If something does not work, send this text to the developer. It contains short codes only, no personal data.")
                    .font(.footnote).foregroundStyle(.secondary)
                Text(catalog.engineLog.isEmpty ? fdLocalized("No log yet.") : report)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle("Report")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { ShareLink(item: report) }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = report }
            }
        }
    }
}
