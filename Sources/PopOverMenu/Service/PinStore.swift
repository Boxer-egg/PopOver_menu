import Foundation

@MainActor
class PinStore {
    static let shared = PinStore()
    private let key = "PopOverMenu.pinnedKeys"
    private let legacyKey = "PopOverMenu.pinnedIDs"

    private var pinnedKeys: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: key) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: key) }
    }

    private init() {
        migrateLegacyPinsIfNeeded()
    }

    func isPinned(_ item: MenuBarItem) -> Bool {
        pinnedKeys.contains(item.pinKey) || pinnedKeys.contains(item.id)
    }

    func pin(item: MenuBarItem) {
        pinnedKeys.insert(item.pinKey)
    }

    func unpin(item: MenuBarItem) {
        pinnedKeys.remove(item.pinKey)
        pinnedKeys.remove(item.id)
    }

    private func migrateLegacyPinsIfNeeded() {
        guard UserDefaults.standard.object(forKey: legacyKey) != nil else { return }
        let legacyIDs = Set(UserDefaults.standard.stringArray(forKey: legacyKey) ?? [])
        guard !legacyIDs.isEmpty else {
            UserDefaults.standard.removeObject(forKey: legacyKey)
            return
        }

        pinnedKeys.formUnion(legacyIDs)
        UserDefaults.standard.removeObject(forKey: legacyKey)
    }
}
