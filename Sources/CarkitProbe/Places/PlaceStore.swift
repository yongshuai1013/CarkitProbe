import CoreLocation
import Foundation

/// 清單 3：收藏與歷史的資料層（照 wloc AppModel 形）。
///
/// 收藏與歷史都是 [LocationTarget]，以 JSON 存 UserDefaults
/// （key 與 wloc 同名：favouriteLocations／locationHistory）。
/// wloc 的「備註」就是收藏條目的顯示名（name）——改備註即改名，
/// 座標不動。歷史在每次套用目標時寫入，同座標去重、上限 50 筆。
final class PlaceStore: ObservableObject {
    @Published private(set) var favourites: [LocationTarget] = []
    @Published private(set) var history: [LocationTarget] = []

    private static let favouritesKey = "favouriteLocations"
    private static let historyKey = "locationHistory"
    private static let historyLimit = 50

    init() {
        favourites = Self.load(forKey: Self.favouritesKey)
        history = Self.load(forKey: Self.historyKey)
    }

    // MARK: - 收藏

    func isFavourite(_ target: LocationTarget) -> Bool {
        favourites.contains { $0.id == target.id }
    }

    func addFavourite(_ target: LocationTarget) {
        guard !isFavourite(target) else { return }
        favourites.append(target)
        persistFavourites()
    }

    func removeFavourite(_ target: LocationTarget) {
        favourites.removeAll { $0.id == target.id }
        persistFavourites()
    }

    @discardableResult
    func toggleFavourite(_ target: LocationTarget) -> Bool {
        if isFavourite(target) {
            removeFavourite(target)
            return false
        }
        addFavourite(target)
        return true
    }

    /// 改備註（即改顯示名）。名稱trim 後為空則不動。
    func renameFavourite(_ target: LocationTarget, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = favourites.firstIndex(where: { $0.id == target.id })
        else { return }
        let old = favourites[index]
        favourites[index] = LocationTarget(
            name: trimmed,
            subtitle: old.subtitle,
            latitude: old.latitude,
            longitude: old.longitude
        )
        persistFavourites()
    }

    // MARK: - 歷史

    func addToHistory(_ target: LocationTarget) {
        history.removeAll {
            abs($0.latitude - target.latitude) < 1e-6
                && abs($0.longitude - target.longitude) < 1e-6
        }
        history.insert(target, at: 0)
        if history.count > Self.historyLimit {
            history = Array(history.prefix(Self.historyLimit))
        }
        persistHistory()
    }

    func clearHistory() {
        history = []
        persistHistory()
    }

    // MARK: - 按名找收藏（快捷指令／URL Scheme 用，照 wloc selectFavourite 語意）

    enum NameMatch {
        case found(LocationTarget)
        case notFound(message: String)
    }

    /// 名字容許大小寫、音調、全半角與首尾空格差異；完全對不上退一步做包含匹配；
    /// 再對不上回報訊息並把現有收藏列出（照 wloc 形，省一次回 App 翻查）。
    func matchFavourite(named requested: String) -> NameMatch {
        let needle = requested.trimmingCharacters(in: .whitespacesAndNewlines)
        let options: String.CompareOptions = [
            .caseInsensitive, .diacriticInsensitive, .widthInsensitive,
        ]
        let exact = favourites.first {
            $0.name.compare(needle, options: options) == .orderedSame
        }
        let fuzzy = favourites.first {
            !needle.isEmpty && $0.name.range(of: needle, options: options) != nil
        }
        if let match = exact ?? fuzzy {
            return .found(match)
        }
        return .notFound(message: Self.notFoundMessage(needle, among: favourites))
    }

    private static func notFoundMessage(_ requested: String, among favourites: [LocationTarget]) -> String {
        guard !favourites.isEmpty else {
            return "收藏還是空的。先在 App 裡收藏幾個地點，再用快捷指令按名字呼叫。"
        }
        let shown = 12
        let names = favourites.prefix(shown).map { "「\($0.name)」" }.joined(separator: "、")
        let more = favourites.count > shown ? "，共 \(favourites.count) 個" : ""
        return "找不到收藏「\(requested)」。現有收藏：\(names)\(more)。"
    }

    // MARK: - 持久化

    private func persistFavourites() {
        Self.save(favourites, forKey: Self.favouritesKey)
    }

    private func persistHistory() {
        Self.save(history, forKey: Self.historyKey)
    }

    private static func load(forKey key: String) -> [LocationTarget] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([LocationTarget].self, from: data)
        else { return [] }
        return decoded
    }

    private static func save(_ value: [LocationTarget], forKey key: String) {
        if let data = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
