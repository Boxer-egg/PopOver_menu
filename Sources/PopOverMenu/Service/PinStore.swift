import Foundation

@MainActor
class PinStore {
    static let shared = PinStore()
    private let key = "PopOverMenu.pinnedIDs"
    private var pinnedIDs: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: key) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: key) }
    }

    private init() {}

    func isPinned(_ id: String) -> Bool {
        pinnedIDs.contains(id)
    }

    func pin(item: MenuBarItem) {
        pinnedIDs.insert(item.id)
    }

    func unpin(item: MenuBarItem) {
        pinnedIDs.remove(item.id)
    }
}
