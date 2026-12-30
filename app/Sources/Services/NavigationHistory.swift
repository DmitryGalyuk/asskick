import Foundation

/// Isolated snapshot of the active contact list filters and sort state.
/// Task 034 can remove `searchText` here without changing history traversal logic.
struct ContactListFilterState: Equatable, Hashable, Sendable {
    var sidebarSelection: SidebarSelection
    var searchText: String
    var locationFilter: FilterSelection<String>
    var relationshipFilter: FilterSelection<RelationshipLevel>
    var stageFilter: FilterSelection<ContactStage>
    var interestFilter: FilterSelection<InterestQuickFilter>
    var hideDoNotDisturb: Bool
    var sortOption: ContactSortOption
    var sortAscending: Bool

    static let `default` = ContactListFilterState(
        sidebarSelection: .allContacts,
        searchText: "",
        locationFilter: .all,
        relationshipFilter: .all,
        stageFilter: .all,
        interestFilter: .all,
        hideDoNotDisturb: false,
        sortOption: .lastTouch,
        sortAscending: ContactSortOption.lastTouch.defaultAscending
    )

    /// Returns `true` when restoring `self` over `other` requires updating list filters/sort.
    func requiresListReload(comparedTo other: ContactListFilterState) -> Bool {
        self != other
    }
}

/// Immutable navigation state stored in `NavigationHistory`.
struct NavigationSnapshot: Equatable, Sendable {
    let inspectorContactId: Int64?
    let listAnchorContactId: Int64?
    let filterState: ContactListFilterState
    let openedFromSearch: Bool

    /// Compares destination identity and filter state, ignoring `openedFromSearch`.
    /// When consecutive snapshots share the same destination, `NavigationHistory.push`
    /// deduplicates them and updates `openedFromSearch` in place if it changed.
    func hasSameDestination(as other: NavigationSnapshot) -> Bool {
        inspectorContactId == other.inspectorContactId &&
        listAnchorContactId == other.listAnchorContactId &&
        filterState == other.filterState
    }
}

/// Bounded Back/Forward navigation history stack.
struct NavigationHistory: Sendable {
    static let defaultCapacity = 30

    let maxCapacity: Int
    private(set) var entries: [NavigationSnapshot] = []
    private(set) var currentIndex: Int?

    init(maxCapacity: Int = defaultCapacity) {
        self.maxCapacity = max(1, maxCapacity)
    }

    var currentSnapshot: NavigationSnapshot? {
        guard let currentIndex, entries.indices.contains(currentIndex) else {
            return nil
        }
        return entries[currentIndex]
    }

    var canGoBack: Bool {
        guard let currentIndex else { return false }
        return currentIndex > 0
    }

    var canGoForward: Bool {
        guard let currentIndex else { return false }
        return currentIndex < entries.count - 1
    }

    /// Pushes a snapshot at the current cursor.
    /// - Consecutive snapshots with the same `(inspectorContactId, listAnchorContactId, filterState)`
    ///   are deduplicated; if only `openedFromSearch` changed, the current entry is updated in place.
    /// - Pushing while behind the tip truncates the forward tail.
    /// - Drops oldest entries when exceeding `maxCapacity`.
    @discardableResult
    mutating func push(_ snapshot: NavigationSnapshot) -> Bool {
        if let index = currentIndex, entries.indices.contains(index) {
            let current = entries[index]
            if current.hasSameDestination(as: snapshot) {
                if current.openedFromSearch != snapshot.openedFromSearch {
                    entries[index] = snapshot
                }
                return false
            }
            if index < entries.count - 1 {
                entries.removeSubrange((index + 1)...)
            }
        }

        entries.append(snapshot)
        if entries.count > maxCapacity {
            let overflow = entries.count - maxCapacity
            entries.removeFirst(overflow)
        }
        currentIndex = entries.count - 1
        return true
    }

    /// Returns the nearest valid entry behind the cursor without mutating state.
    func candidateBack(
        where isValid: (NavigationSnapshot) -> Bool = { _ in true }
    ) -> (index: Int, snapshot: NavigationSnapshot)? {
        guard let currentIndex, currentIndex > 0 else { return nil }
        var index = currentIndex - 1
        while index >= 0 {
            let snapshot = entries[index]
            if isValid(snapshot) {
                return (index, snapshot)
            }
            index -= 1
        }
        return nil
    }

    /// Returns the nearest valid entry ahead of the cursor without mutating state.
    func candidateForward(
        where isValid: (NavigationSnapshot) -> Bool = { _ in true }
    ) -> (index: Int, snapshot: NavigationSnapshot)? {
        guard let currentIndex, currentIndex < entries.count - 1 else { return nil }
        var index = currentIndex + 1
        while index < entries.count {
            let snapshot = entries[index]
            if isValid(snapshot) {
                return (index, snapshot)
            }
            index += 1
        }
        return nil
    }

    mutating func move(to index: Int) {
        guard entries.indices.contains(index) else { return }
        currentIndex = index
    }

    @discardableResult
    mutating func goBack(
        where isValid: (NavigationSnapshot) -> Bool = { _ in true }
    ) -> NavigationSnapshot? {
        guard let candidate = candidateBack(where: isValid) else { return nil }
        currentIndex = candidate.index
        return candidate.snapshot
    }

    @discardableResult
    mutating func goForward(
        where isValid: (NavigationSnapshot) -> Bool = { _ in true }
    ) -> NavigationSnapshot? {
        guard let candidate = candidateForward(where: isValid) else { return nil }
        currentIndex = candidate.index
        return candidate.snapshot
    }

    mutating func clear() {
        entries.removeAll()
        currentIndex = nil
    }
}
