import SwiftUI
import Observation

/// Localized in the in-app language (FDAppLanguage), not the system
/// language: String(localized:) follows the system, so result/error
/// text stayed Chinese after switching the app to English.
func fdLocalized(_ key: String) -> String {
    let lang = UserDefaults.standard.string(forKey: "FDAppLanguage") ?? "zh-Hans"
    guard let path = Bundle.main.path(forResource: lang, ofType: "lproj"),
          let bundle = Bundle(path: path) else { return key }
    return bundle.localizedString(forKey: key, value: key, table: nil)
}

struct SDKVersion: Comparable, Hashable, Codable, CustomStringConvertible {
    var major: Int, minor: Int, patch: Int
    /// Current system version, e.g. 27.3.1.
    static var system: SDKVersion {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return SDKVersion(major: v.majorVersion, minor: v.minorVersion, patch: v.patchVersion)
    }
    /// User-chosen target, persisted; defaults to the current system version.
    static var target: SDKVersion {
        get {
            if let saved = UserDefaults.standard.string(forKey: "FDTargetSDK"),
               let parsed = SDKVersion(validating: saved) { return parsed }
            return system
        }
        set { UserDefaults.standard.set(newValue.description, forKey: "FDTargetSDK") }
    }
    /// Written when an app has to go back to the legacy interface but its real SDK is unknown.
    static let legacyFallback = SDKVersion(major: 26, minor: 0, patch: 0)

    static func < (a: SDKVersion, b: SDKVersion) -> Bool {
        (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch)
    }
    var description: String { patch == 0 ? "\(major).\(minor)" : "\(major).\(minor).\(patch)" }
    var triple: [NSNumber] { [major, minor, patch].map { NSNumber(value: $0) } }
}

extension SDKVersion {
    /// Parses "x.y" or "x.y.z" (digits only) and accepts only 27.0 through the
    /// current system version (dynamic upper bound, follows system upgrades);
    /// anything else is rejected, never written.
    init?(validating text: String) {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) && $0.count <= 2 }),
              let major = Int(parts[0]), let minor = Int(parts[1]) else { return nil }
        let patch = parts.count == 3 ? Int(parts[2])! : 0
        let value = SDKVersion(major: major, minor: minor, patch: patch)
        guard value >= SDKVersion(major: 27, minor: 0, patch: 0), value <= SDKVersion.system else { return nil }
        self = value
    }
}

struct InstalledApp: Identifiable, Hashable {
    let id: String
    let name: String
    let signer: String
    let storeSigned: Bool
    let sdk: SDKVersion
    let container: String

    init(_ r: FDAppRecord) {
        container = r.containerUUID
        id = r.bundleID
        name = r.name
        signer = r.signer
        storeSigned = r.storeSigned
        sdk = SDKVersion(major: r.sdkMajor, minor: r.sdkMinor, patch: r.sdkPatch)
    }
}

enum AppFilter: String, CaseIterable, Identifiable {
    case all = "All", legacy = "Legacy SDK", forced = "Enabled", native = "Up to date"
    var title: LocalizedStringKey { LocalizedStringKey(rawValue) }
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .all: "square.grid.2x2"
        case .legacy: "clock.arrow.circlepath"
        case .forced: "bolt.fill"
        case .native: "checkmark.seal"
        }
    }
}

/// The SDK an app had before it was forced. It is kept for as long as that install of the app
/// exists (same bundle container), so a revert can always be repeated.
struct OriginalSDK: Codable, Hashable {
    var sdk: SDKVersion
    /// Bundle container UUID of the install the value belongs to ("" = unknown, from older versions).
    var container: String
    /// True when the user marked the app as legacy and the real SDK was never seen.
    var guessed: Bool

    func matches(_ app: InstalledApp) -> Bool { container.isEmpty || container == app.container }
}

enum AppStatus {
    case native        // built with >= target SDK by its developer
    case forced        // we forced it and it's still forced
    case drifted       // we forced it but an update/rebuild reset it
    case revertPending // switched off, but the cache still (or again) holds the forced SDK
    case legacy        // old SDK, not forced

    var label: LocalizedStringKey {
        switch self {
        case .native: "Native"
        case .forced: "Forced"
        case .drifted: "Re-apply needed"
        case .revertPending: "Restorable"
        case .legacy: "Legacy SDK"
        }
    }
    var tint: Color {
        switch self {
        case .native: .secondary
        case .forced: .green
        case .drifted: .orange
        case .revertPending: .orange
        case .legacy: .blue
        }
    }
}

/// Force Duo's own bookkeeping, kept in UserDefaults and mirrored in the keychain. The keychain
/// copy outlives deleting and reinstalling the app, which is when the defaults copy is lost.
private struct SavedState: Codable {
    var forced: [String]
    var originals: [String: OriginalSDK]
}

private enum StateStore {
    private static let service = "ForceDuo.state"
    private static let account = "v2"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private static func keychainLoad() -> SavedState? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(SavedState.self, from: data)
    }

    private static func keychainSave(_ data: Data) {
        let attributes: [String: Any] = [kSecValueData as String: data,
                                         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        if SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecItemNotFound {
            SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
        }
    }

    static func load() -> SavedState {
        let defaults = UserDefaults.standard
        var state = SavedState(forced: [], originals: [:])
        var hadDefaults = false
        if let data = defaults.data(forKey: "state.v2"), let saved = try? JSONDecoder().decode(SavedState.self, from: data) {
            state = saved
            hadDefaults = true
        } else {
            // Format of the first releases: "forced" + "originals" ([bundle ID: SDK]).
            if let list = defaults.stringArray(forKey: "forced") { state.forced = list; hadDefaults = true }
            if let data = defaults.data(forKey: "originals"),
               let old = try? JSONDecoder().decode([String: SDKVersion].self, from: data) {
                state.originals = old.mapValues { OriginalSDK(sdk: $0, container: "", guessed: false) }
                hadDefaults = true
            }
        }
        if let kept = keychainLoad() {
            // Originals are never lost by merging; the on/off list of a fresh install comes from the keychain.
            for (id, original) in kept.originals where state.originals[id] == nil { state.originals[id] = original }
            if !hadDefaults { state.forced = kept.forced }
        }
        return state
    }

    static func save(_ state: SavedState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        UserDefaults.standard.set(data, forKey: "state.v2")
        keychainSave(data)
    }
}

@MainActor
@Observable
final class AppCatalog {
    var apps: [InstalledApp] = [] {
        didSet { refreshDerived() }
    }
    var loading = false
    var applying = false
    var errorMessage: String?
    var resultMessage: String?
    var storePath: String?
    var engineLog = ""
    var icons: [String: UIImage] = [:]

    /// What the user wants enabled (UI toggles). Until the user edits it,
    /// this mirrors `forced` exactly: a forced app's switch is on, an
    /// unforced app's is off, and there is nothing pending by default.
    var selection: Set<String> = [] {
        didSet { refreshDerived() }
    }
    /// Apps the user has switched on, as persisted after a successful apply.
    private(set) var forced: Set<String> {
        didSet { refreshDerived() }
    }
    /// Original SDK of each app before we touched it. Never dropped while that install exists.
    private(set) var originals: [String: OriginalSDK] {
        didSet { refreshDerived() }
    }

    private var scannedBackups = ""
    /// True once the user has flipped a switch (or select/deselect-all)
    /// since the last load/apply. While false, selection is re-synced
    /// from `forced` on every reload so the two can never drift apart
    /// (the desync that showed 0 selected / 21 pending by default).
    private var selectionEdited = false
    private var editedIDs: Set<String> = []

    /// Observable mirror of SDKVersion.target so the UI refreshes on change.
    var targetSDK: SDKVersion = .target {
        didSet {
            SDKVersion.target = targetSDK
            refreshDerived()
        }
    }

    // Derived values, recomputed once when their inputs change (apps, selection,
    // forced, originals, target) instead of on every view render. Views only read.
    /// bundleID -> desired SDK for every record that has to change.
    private(set) var pendingChanges: [String: SDKVersion] = [:]
    private(set) var unknownTargetApps: [InstalledApp] = []
    private var filterCounts: [AppFilter: Int] = [:]

    private func refreshDerived() {
        pendingChanges = computePendingChanges()
        unknownTargetApps = apps.filter(canMarkLegacy)
        filterCounts = Dictionary(uniqueKeysWithValues: AppFilter.allCases.map {
            ($0, apps(for: $0, search: "").count)
        })
    }

    init() {
        let state = StateStore.load()
        forced = Set(state.forced)
        originals = state.originals
        selection = forced
    }

    private func original(of app: InstalledApp) -> OriginalSDK? {
        guard let record = originals[app.id], record.matches(app) else { return nil }
        return record
    }

    /// Actually forced right now, whoever forced it: in our forced set, or
    /// sitting above a real (non-guessed) recorded original -- e.g. forced
    /// by SDKShift, which never lands in our `forced` record. Switch
    /// defaults and pending math follow this, not just our own record.
    func isActuallyForced(_ app: InstalledApp) -> Bool {
        if forced.contains(app.id) { return true }
        guard let record = original(of: app), !record.guessed else { return false }
        return app.sdk > record.sdk
    }

    func status(of app: InstalledApp) -> AppStatus {
        if original(of: app) != nil || forced.contains(app.id) {
            if app.sdk == targetSDK { return isActuallyForced(app) ? .forced : .revertPending }
            if app.sdk < targetSDK { return isActuallyForced(app) ? .drifted : .legacy }
            return .native
        }
        return app.sdk >= targetSDK ? .native : .legacy
    }

    func canToggle(_ app: InstalledApp) -> Bool {
        status(of: app) != .native
    }

    /// An app that sits exactly on the forced SDK with no record of ours: either really built with
    /// it, or forced by a copy of Force Duo whose data is gone. Only the user can tell.
    func canMarkLegacy(_ app: InstalledApp) -> Bool {
        app.sdk == targetSDK && original(of: app) == nil && !forced.contains(app.id)
    }

    /// True for an app the user marked by hand and that has not been written back yet.
    func canUnmarkLegacy(_ app: InstalledApp) -> Bool {
        app.sdk == targetSDK && original(of: app)?.guessed == true && !forced.contains(app.id)
    }

    func markLegacy(_ list: [InstalledApp]) {
        for app in list where canMarkLegacy(app) {
            originals[app.id] = OriginalSDK(sdk: .legacyFallback, container: app.container, guessed: true)
            selectionEdited = true
            selection.remove(app.id)
        }
        persist()
    }

    func unmarkLegacy(_ app: InstalledApp) {
        guard canUnmarkLegacy(app) else { return }
        originals[app.id] = nil
        persist()
    }

    func apps(for filter: AppFilter, search: String) -> [InstalledApp] {
        apps.filter { app in
            let s = status(of: app)
            let passes: Bool = switch filter {
            case .all: true
            case .legacy: s == .legacy || s == .drifted
            case .forced: s == .forced || s == .drifted || s == .revertPending
            case .native: s == .native
            }
            guard passes else { return false }
            guard !search.isEmpty else { return true }
            return app.name.localizedCaseInsensitiveContains(search) || app.id.localizedCaseInsensitiveContains(search)
        }
    }

    func count(_ filter: AppFilter) -> Int { filterCounts[filter] ?? 0 }

    private func computePendingChanges() -> [String: SDKVersion] {
        var changes: [String: SDKVersion] = [:]
        for app in apps {
            let wanted = selection.contains(app.id)
            if wanted, app.sdk < targetSDK {
                // Switch on but below target always needs a write: newly
                // switched on, or drifted after an app update reset it
                // (switch auto-on, "Re-apply needed"). One truth for the
                // badge, the count, the pending list and Apply.
                changes[app.id] = targetSDK
            } else if !wanted, let record = original(of: app), app.sdk != record.sdk, isActuallyForced(app) || app.sdk == targetSDK {
                changes[app.id] = record.sdk
            } else if !wanted, app.sdk == targetSDK, forced.contains(app.id), original(of: app) == nil {
                changes[app.id] = .legacyFallback     // switched on by us, original never recorded
            }
            // No record and sitting on target (unknown): never pending by
            // default -- only the explicit mark-legacy action queues it.
        }
        return changes
    }

    func binding(for app: InstalledApp) -> Binding<Bool> {
        Binding(
            get: { self.selection.contains(app.id) },
            set: { on in
                self.selectionEdited = true
                self.editedIDs.insert(app.id)
                if on { self.selection.insert(app.id) } else { self.selection.remove(app.id) }
            })
    }

    func selectAllLegacy() {
        selectionEdited = true
        for app in apps where status(of: app) == .legacy || status(of: app) == .drifted {
            selection.insert(app.id); editedIDs.insert(app.id)
        }
    }

    func deselectAll() {
        selectionEdited = true
        editedIDs.formUnion(selection)
        selection.removeAll()
    }

    /// One queued change for the pending list: desired == target means
    /// enable/change, anything lower means restore to the original.
    struct PendingItem: Identifiable {
        let app: InstalledApp
        let desired: SDKVersion
        let isRestore: Bool
        /// Restore target is a guess, not a recorded original.
        let guessed: Bool
        var id: String { app.id }
    }

    /// True when restoring this app would write a guessed legacy
    /// fallback: hand-marked with no real original seen, or forced
    /// by us with the original never recorded.
    func restoreIsGuessed(_ app: InstalledApp) -> Bool {
        if let record = original(of: app) { return record.guessed }
        return forced.contains(app.id)
    }

    var pendingItems: [PendingItem] {
        pendingChanges.compactMap { id, desired in
            apps.first { $0.id == id }.map {
                PendingItem(app: $0, desired: desired, isRestore: desired != targetSDK,
                            guessed: desired != targetSDK && restoreIsGuessed($0))
            }
        }.sorted { $0.app.name < $1.app.name }
    }

    /// Remove one queued change: the switch intent goes back to the
    /// app's actual state, so it drops out of pending and the count
    /// follows. A hand-marked unknown app is unmarked instead.
    func removePending(_ app: InstalledApp) {
        if canUnmarkLegacy(app) { unmarkLegacy(app) }
        editedIDs.remove(app.id)
        if pendingChanges[app.id] == targetSDK {
            // Cancelling an enable/re-apply: switch off. For a drifted
            // app that also means accepting its current SDK as the
            // original and dropping the forced record, otherwise
            // switching off would just queue a restore instead.
            selection.remove(app.id)
            if isActuallyForced(app) {
                forced.remove(app.id)
                originals[app.id] = OriginalSDK(sdk: app.sdk, container: app.container, guessed: false)
                persist()
            }
        } else if isActuallyForced(app) {
            selection.insert(app.id)
        } else {
            selection.remove(app.id)
        }
        if pendingChanges.isEmpty { selectionEdited = false }
    }

    /// Clear the whole queue: every switch intent goes back to the
    /// app's actual state, so pending empties and the count is 0.
    func removeAllPending() {
        for item in pendingItems { removePending(item.app) }
        selectionEdited = false
    }

    func reload() async {
        loading = true
        errorMessage = nil
        defer { loading = false }
        let result: Result<[InstalledApp], Error> = await Task.detached {
            do {
                return .success(try FDEngine.shared.loadApps()
                    .filter { !($0.signer.isEmpty && $0.bundleID.hasPrefix("com.apple.")) }
                    .map(InstalledApp.init))
            } catch {
                return .failure(error)
            }
        }.value
        engineLog = FDEngine.shared.lastLog
        storePath = FDEngine.shared.storePath
        switch result {
        case .success(let list):
            apps = list
            reconcile()
            await recoverFromBackups()
            if !selectionEdited { selection = Set(apps.filter(isActuallyForced).map(\.id)); editedIDs = [] }
            await loadIcons()
        case .failure(let error):
            errorMessage = error.localizedDescription
        }
    }

    /// Keep the bookkeeping in line with what is installed now.
    private func reconcile() {
        let byID = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })
        for (id, record) in originals {
            guard let app = byID[id] else { originals[id] = nil; continue }
            if !record.matches(app) {
                // Updated or reinstalled: the record was rebuilt from the new binary.
                originals[id] = nil
                if app.sdk >= targetSDK { forced.remove(id); selection.remove(id) }
            } else if record.container.isEmpty {
                originals[id]?.container = app.container
            }
        }
        forced = forced.filter { byID[$0] != nil }
        for app in apps where app.sdk < targetSDK {
            // A legacy value on disk is the truth for this install.
            if forced.contains(app.id) || (originals[app.id] != nil && originals[app.id]?.guessed == false) {
                // A value above the recorded original is our own earlier force
                // (target raised since); keep the real original for revert.
                if let existing = originals[app.id], app.sdk > existing.sdk, forced.contains(app.id) {
                    // keep existing
                } else {
                    originals[app.id] = OriginalSDK(sdk: app.sdk, container: app.container, guessed: false)
                }
            }
        }
        selection = selection.filter { byID[$0] != nil }
        persist()
    }

    /// Apps on the forced SDK that we hold no record for (state lost by an older version or a
    /// reinstall): the backups taken before each write still know what they were.
    private func recoverFromBackups() async {
        let unknown = apps.filter { $0.sdk == targetSDK && original(of: $0) == nil }
        guard !unknown.isEmpty else { return }
        let containers = Dictionary(uniqueKeysWithValues: unknown.map { ($0.id, $0.container) })
        // Directory listing off the main actor; the scan below already runs detached.
        let backupSignature = await Task.detached { FDEngine.shared.backupSignature() }.value
        let signature = backupSignature + "|" + containers.keys.sorted().joined(separator: ",")
        guard signature != scannedBackups else { return }
        scannedBackups = signature
        let found = await Task.detached { FDEngine.shared.backupSDKs(forContainers: containers) }.value
        var recovered = 0
        for app in unknown {
            guard let triple = found[app.id], triple.count == 3 else { continue }
            let sdk = SDKVersion(major: triple[0].intValue, minor: triple[1].intValue, patch: triple[2].intValue)
            guard sdk < targetSDK else { continue }
            originals[app.id] = OriginalSDK(sdk: sdk, container: app.container, guessed: false)
            forced.insert(app.id)       // it is on the forced SDK right now
            selection.insert(app.id)
            recovered += 1
        }
        if recovered > 0 {
            engineLog += "bk=\(recovered)\n"
            persist()
        }
    }

    func apply() async {
        let changes = pendingChanges
        guard !changes.isEmpty else { return }
        applying = true
        defer { applying = false }
        // Record originals before the first force.
        for app in apps where changes[app.id] == targetSDK && original(of: app) == nil {
            originals[app.id] = OriginalSDK(sdk: app.sdk, container: app.container, guessed: false)
        }
        persist()
        let payload = changes.mapValues { $0.triple }
        let result: Result<String, Error> = await Task.detached {
            do { return .success(try FDEngine.shared.applyVersions(payload, dryRun: false)) } catch { return .failure(error) }
        }.value
        engineLog = FDEngine.shared.lastLog
        switch result {
        case .success(let summary):
            // The originals stay: lsd can write its own copy over the cache before the restart,
            // and the revert (or the force) then has to be applied again.
            for (id, version) in changes where version != targetSDK { forced.remove(id) }
            for (id, version) in changes where version == targetSDK { forced.insert(id) }
            selectionEdited = false
            editedIDs = []
            selection = Set(apps.filter(isActuallyForced).map(\.id))
            persist()
            // Make lsd load the written cache right away; only SpringBoard is left to restart.
            await reloadLaunchServices()
            let applyLog = engineLog
            if reloadSucceeded {
                resultMessage = summary + "\n" + fdLocalized("Tap Respring so apps load the new interface. No restart is needed.")
            } else {
                resultMessage = summary + "\n" + (reloadMessage ?? "") + "\n"
                    + fdLocalized("Restart the iPhone Duo so apps reload the new interface.")
                    + "\n" + fdLocalized("If an app has not changed after the restart, open Force Duo and apply again.")
            }
            engineLog = applyLog
        case .failure(let error):
            errorMessage = error.localizedDescription
        }
        await reload()
    }

    /// Experimental: make lsd load the patched cache now. SpringBoard must be restarted afterwards.
    var reloading = false
    var reloadMessage: String?
    var reloadSucceeded = false

    func reloadLaunchServices() async {
        reloading = true
        defer { reloading = false }
        let result: Result<String, Error> = await Task.detached {
            do { return .success(try FDEngine.shared.reloadLaunchServices()) } catch { return .failure(error) }
        }.value
        engineLog += FDEngine.shared.lastLog
        switch result {
        case .success(let text): reloadMessage = text; reloadSucceeded = true
        case .failure(let error): reloadMessage = error.localizedDescription; reloadSucceeded = false
        }
    }

    private func persist() {
        StateStore.save(SavedState(forced: forced.sorted(), originals: originals))
    }
}
