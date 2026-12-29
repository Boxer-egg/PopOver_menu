import Foundation

/// 纯函数：把旧版 `pinnedKeys`（形如 `bundle:com.xxx` 或 `name:...`）迁移为 bundleID 集合。
func migratedBundleIDs(existing: [String], legacyPinnedKeys: [String]) -> Set<String> {
    var result = Set(existing)
    for key in legacyPinnedKeys {
        if key.hasPrefix("bundle:") {
            result.insert(String(key.dropFirst("bundle:".count)))
        }
    }
    return result
}

/// 偏好与布局持久化存储（UserDefaults）。
@MainActor
final class PinStore {
    static let shared = PinStore()

    private let defaults = UserDefaults.standard
    private let pinnedKey = "PopOverMenu.pinnedBundleIDs"
    private let legacyPinnedKey = "PopOverMenu.pinnedKeys"
    private let orderKey = "PopOverMenu.customOrderV2"
    private let knownKey = "PopOverMenu.knownBundles"
    private let collapsedKey = "PopOverMenu.isCollapsed"
    private let onboardedKey = "PopOverMenu.hasOnboardedV2"
    private let hotkeyKey = "PopOverMenu.hotkeyEnabled"

    private init() {
        migrateIfNeeded()
    }

    private func migrateIfNeeded() {
        let legacy = defaults.stringArray(forKey: legacyPinnedKey) ?? []
        guard !legacy.isEmpty else { return }
        let merged = migratedBundleIDs(existing: defaults.stringArray(forKey: pinnedKey) ?? [], legacyPinnedKeys: legacy)
        defaults.set(merged.sorted(), forKey: pinnedKey)
        defaults.removeObject(forKey: legacyPinnedKey)
    }

    var pinnedBundleIDs: Set<String> {
        get { Set(defaults.stringArray(forKey: pinnedKey) ?? []) }
        set { defaults.set(Array(newValue).sorted(), forKey: pinnedKey) }
    }

    var customOrder: [String] {
        get { defaults.stringArray(forKey: orderKey) ?? [] }
        set { defaults.set(newValue, forKey: orderKey) }
    }

    var knownBundleIDs: Set<String> {
        get { Set(defaults.stringArray(forKey: knownKey) ?? []) }
        set { defaults.set(Array(newValue).sorted(), forKey: knownKey) }
    }

    var isCollapsed: Bool {
        get { defaults.bool(forKey: collapsedKey) }
        set { defaults.set(newValue, forKey: collapsedKey) }
    }

    var hasCompletedOnboarding: Bool {
        get { defaults.bool(forKey: onboardedKey) }
        set { defaults.set(newValue, forKey: onboardedKey) }
    }

    var hotkeyEnabled: Bool {
        get { defaults.object(forKey: hotkeyKey) == nil ? true : defaults.bool(forKey: hotkeyKey) }
        set { defaults.set(newValue, forKey: hotkeyKey) }
    }

    func isPinned(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return pinnedBundleIDs.contains(bundleID)
    }

    func setPinned(_ pinned: Bool, bundleID: String) {
        var current = pinnedBundleIDs
        if pinned { current.insert(bundleID) } else { current.remove(bundleID) }
        pinnedBundleIDs = current
    }
}
