import Foundation

/// サイドバーの絞り込みと検索条件をまとめたクエリ。
struct LibraryQuery: Equatable, Sendable {
    var filter: LibraryFilter = .all
    var searchText: String = ""
    var model: String?
    var seed: Int64?
    var loraName: String?
    var minimumRating: Int?

    init(
        filter: LibraryFilter = .all,
        searchText: String = "",
        model: String? = nil,
        seed: Int64? = nil,
        loraName: String? = nil,
        minimumRating: Int? = nil
    ) {
        self.filter = filter
        self.searchText = searchText
        self.model = model
        self.seed = seed
        self.loraName = loraName
        self.minimumRating = minimumRating
    }

    var normalizedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var normalizedModel: String? {
        normalize(model)
    }

    var normalizedLoraName: String? {
        normalize(loraName)
    }

    var effectiveMinimumRating: Int? {
        var rating = minimumRating.flatMap { value in
            value > 0 ? min(max(value, 0), 5) : nil
        }
        if case .ratingAtLeast(let filterRating) = filter {
            rating = max(rating ?? 0, filterRating)
        }
        return rating
    }

    var isActive: Bool {
        !normalizedSearchText.isEmpty
            || normalizedModel != nil
            || seed != nil
            || normalizedLoraName != nil
            || minimumRating != nil
    }

    var structuredFilterCount: Int {
        var count = 0
        if normalizedModel != nil { count += 1 }
        if seed != nil { count += 1 }
        if normalizedLoraName != nil { count += 1 }
        if minimumRating != nil { count += 1 }
        return count
    }

    private func normalize(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
