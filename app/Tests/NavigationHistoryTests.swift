import XCTest
import GRDB
@testable import AssKick

final class NavigationHistoryTests: XCTestCase {
    private var dbManager: DatabaseManager!

    override func setUpWithError() throws {
        dbManager = try DatabaseManager.inMemory()
    }

    override func tearDownWithError() throws {
        dbManager = nil
    }

    private func makeContact(_ name: String) throws -> Int64 {
        let dedup = DeduplicationService(databaseManager: dbManager)
        guard case .created(let contact) = try dedup.saveOrMerge(draft: ContactDraft(fullName: name)),
              let id = contact.id else {
            throw NSError(domain: "NavigationHistoryTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create contact"])
        }
        return id
    }

    private func snapshot(
        inspector: Int64?,
        anchor: Int64? = nil,
        filter: ContactListFilterState = .default,
        fromSearch: Bool = false
    ) -> NavigationSnapshot {
        NavigationSnapshot(
            inspectorContactId: inspector,
            listAnchorContactId: anchor ?? inspector,
            filterState: filter,
            openedFromSearch: fromSearch
        )
    }

    // MARK: - NavigationHistory Value Type

    func testHistoryPushDedupTraversalAndTruncation() {
        var history = NavigationHistory(maxCapacity: 30)
        XCTAssertFalse(history.canGoBack)
        XCTAssertFalse(history.canGoForward)
        XCTAssertNil(history.currentSnapshot)

        XCTAssertTrue(history.push(snapshot(inspector: 1)))
        // Identical duplicate is ignored.
        XCTAssertFalse(history.push(snapshot(inspector: 1)))
        XCTAssertEqual(history.entries.count, 1)

        // Same destination with different openedFromSearch updates tip in place without pushing.
        XCTAssertFalse(history.push(snapshot(inspector: 1, fromSearch: true)))
        XCTAssertEqual(history.entries.count, 1)
        XCTAssertEqual(history.currentSnapshot?.openedFromSearch, true)

        XCTAssertTrue(history.push(snapshot(inspector: 2)))
        XCTAssertTrue(history.push(snapshot(inspector: 3)))
        XCTAssertTrue(history.canGoBack)
        XCTAssertFalse(history.canGoForward)

        let backTo2 = history.goBack()
        XCTAssertEqual(backTo2?.inspectorContactId, 2)
        XCTAssertTrue(history.canGoBack)
        XCTAssertTrue(history.canGoForward)

        let backTo1 = history.goBack()
        XCTAssertEqual(backTo1?.inspectorContactId, 1)
        XCTAssertEqual(backTo1?.openedFromSearch, true)
        XCTAssertFalse(history.canGoBack)
        XCTAssertTrue(history.canGoForward)

        let forwardTo2 = history.goForward()
        XCTAssertEqual(forwardTo2?.inspectorContactId, 2)

        // Pushing from behind tip truncates forward tail (entry 3).
        XCTAssertTrue(history.push(snapshot(inspector: 4)))
        XCTAssertFalse(history.canGoForward)
        XCTAssertEqual(history.entries.map(\.inspectorContactId), [1, 2, 4])
    }

    func testHistoryRespectsMaxCapacity() {
        var history = NavigationHistory(maxCapacity: 3)
        history.push(snapshot(inspector: 1))
        history.push(snapshot(inspector: 2))
        history.push(snapshot(inspector: 3))
        history.push(snapshot(inspector: 4))
        history.push(snapshot(inspector: 5))

        XCTAssertEqual(history.entries.count, 3)
        XCTAssertEqual(history.entries.map(\.inspectorContactId), [3, 4, 5])
        XCTAssertEqual(history.currentSnapshot?.inspectorContactId, 5)
    }

    // MARK: - CRMStore Preserved Anchor & History

    @MainActor
    func testOpenContactPreservingListAnchorKeepsFilterAndAnchor() throws {
        let anchorId = try makeContact("Anchor")
        let searchId = try makeContact("Search Result")
        let store = CRMStore(databaseManager: dbManager)

        store.stageFilter = .subset([.value(.warming)])
        store.listSearchText = "anc"
        store.selectContact(anchorId)

        let filterBefore = store.listFilterState
        XCTAssertEqual(store.listAnchorContactId, anchorId)
        XCTAssertEqual(store.inspectorContactId, anchorId)
        XCTAssertFalse(store.isViewingSearchResult)
        XCTAssertFalse(store.isListAnchorDetached)

        store.openContactPreservingListAnchor(searchId, openedFromSearch: true)

        XCTAssertEqual(store.listAnchorContactId, anchorId)
        XCTAssertEqual(store.inspectorContactId, searchId)
        XCTAssertEqual(store.listFilterState, filterBefore)
        XCTAssertTrue(store.isViewingSearchResult)
        XCTAssertTrue(store.isListAnchorDetached)

        // Going back restores previous snapshot and clears openedFromSearch.
        store.goBack()
        XCTAssertEqual(store.listAnchorContactId, anchorId)
        XCTAssertEqual(store.inspectorContactId, anchorId)
        XCTAssertEqual(store.listFilterState, filterBefore)
        XCTAssertFalse(store.isViewingSearchResult)
        XCTAssertFalse(store.isListAnchorDetached)

        // Forward restores the search jump including openedFromSearch = true.
        store.goForward()
        XCTAssertEqual(store.listAnchorContactId, anchorId)
        XCTAssertEqual(store.inspectorContactId, searchId)
        XCTAssertTrue(store.isViewingSearchResult)
        XCTAssertTrue(store.isListAnchorDetached)

        // Normal click on anchored row syncs both IDs and clears openedFromSearch.
        store.selectContact(anchorId)
        XCTAssertEqual(store.listAnchorContactId, anchorId)
        XCTAssertEqual(store.inspectorContactId, anchorId)
        XCTAssertFalse(store.isViewingSearchResult)
        XCTAssertFalse(store.isListAnchorDetached)
    }

    @MainActor
    func testGoBackAndForwardSkipDeletedContactsAndClearStaleAnchor() throws {
        let idA = try makeContact("Alice")
        let idB = try makeContact("Bob")
        let idC = try makeContact("Charlie")
        let store = CRMStore(databaseManager: dbManager)

        store.selectContact(idA)
        store.openContactPreservingListAnchor(idB, openedFromSearch: true)
        store.openContactPreservingListAnchor(idC, openedFromSearch: false)

        // Delete B (middle entry) and verify Back skips B and lands on A.
        try dbManager.deleteContact(id: idB)
        store.refreshAllContacts()

        store.goBack()
        XCTAssertEqual(store.inspectorContactId, idA)
        XCTAssertEqual(store.listAnchorContactId, idA)
        XCTAssertFalse(store.isViewingSearchResult)

        // Forward skips deleted B and lands on C.
        store.goForward()
        XCTAssertEqual(store.inspectorContactId, idC)
        XCTAssertEqual(store.listAnchorContactId, idA)

        // Now delete A (used as anchor for C and target of the earliest contact entry).
        // Going back from C skips deleted B and A and lands on the initial empty snapshot.
        try dbManager.deleteContact(id: idA)
        store.refreshAllContacts()
        store.goBack()
        XCTAssertNil(store.inspectorContactId)
        XCTAssertNil(store.listAnchorContactId)

        // Forward skips deleted A and B and lands on C, clearing its stale anchor A.
        store.goForward()
        XCTAssertEqual(store.inspectorContactId, idC)
        XCTAssertNil(store.listAnchorContactId)

        // Going forward/back between D and C also keeps C's stale anchor cleared.
        let idD = try makeContact("Diana")
        store.openContactPreservingListAnchor(idD, openedFromSearch: true)
        store.goBack()
        XCTAssertEqual(store.inspectorContactId, idC)
        XCTAssertNil(store.listAnchorContactId)
    }

    @MainActor
    func testGoBackRestoresFilterStateAcrossSmartListAndFilters() throws {
        let contactId = try makeContact("Filter Contact")
        let store = CRMStore(databaseManager: dbManager)

        store.selectContact(contactId)
        store.stageFilter = .subset([.value(.client)])
        store.sidebarSelection = .upcomingBirthdays
        store.hideDoNotDisturb = true

        store.goBack()
        XCTAssertFalse(store.hideDoNotDisturb)
        XCTAssertEqual(store.sidebarSelection, .upcomingBirthdays)
        XCTAssertEqual(store.stageFilter, .subset([.value(.client)]))

        store.goBack()
        XCTAssertEqual(store.sidebarSelection, .allContacts)
        XCTAssertEqual(store.stageFilter, .subset([.value(.client)]))

        store.goBack()
        XCTAssertEqual(store.sidebarSelection, .allContacts)
        XCTAssertEqual(store.stageFilter, .all)
    }

    @MainActor
    func testCancelPendingUnsavedChangesLeavesHistoryCursorUnchanged() throws {
        let idA = try makeContact("Unsaved A")
        let idB = try makeContact("Unsaved B")
        let store = CRMStore(databaseManager: dbManager)

        store.selectContact(idA)
        store.selectContact(idB)
        XCTAssertEqual(store.inspectorContactId, idB)

        store.inspectorStore.hasUnsavedContactChanges = true
        store.goBack()

        XCTAssertTrue(store.inspectorStore.isContactSelectionPending)
        XCTAssertEqual(store.inspectorContactId, idB)
        XCTAssertTrue(store.canGoBack)
        XCTAssertFalse(store.canGoForward)

        store.cancelPendingContactSelection()
        XCTAssertFalse(store.inspectorStore.isContactSelectionPending)
        XCTAssertEqual(store.inspectorContactId, idB)
        XCTAssertEqual(store.navigationHistory.currentSnapshot?.inspectorContactId, idB)
        XCTAssertTrue(store.canGoBack)
        XCTAssertFalse(store.canGoForward)
    }

    @MainActor
    func testReturningToSameAnchoredContactClearsViewingSearchResultFlag() throws {
        let id = try makeContact("Echo")
        let store = CRMStore(databaseManager: dbManager)

        // Re-select same contact via selectContact(_:) while viewing as search result.
        store.selectContact(id)
        store.openContactPreservingListAnchor(id, openedFromSearch: true)
        XCTAssertEqual(store.inspectorContactId, id)
        XCTAssertEqual(store.listAnchorContactId, id)
        XCTAssertTrue(store.isViewingSearchResult)

        store.selectContact(id)
        XCTAssertEqual(store.inspectorContactId, id)
        XCTAssertEqual(store.listAnchorContactId, id)
        XCTAssertFalse(store.isViewingSearchResult)

        // Repeat using returnToListAnchor().
        store.openContactPreservingListAnchor(id, openedFromSearch: true)
        XCTAssertTrue(store.isViewingSearchResult)

        store.returnToListAnchor()
        XCTAssertEqual(store.inspectorContactId, id)
        XCTAssertEqual(store.listAnchorContactId, id)
        XCTAssertFalse(store.isViewingSearchResult)
    }

    @MainActor
    func testHistoryRestorePreservesNonDefaultSortWithoutOverwritingUserDefaults() throws {
        let optionKey = "contacts.sortOption"
        let ascendingKey = "contacts.sortAscending"
        let defaults = UserDefaults.standard
        let savedOption = defaults.object(forKey: optionKey)
        let savedAscending = defaults.object(forKey: ascendingKey)
        defer {
            if let savedOption {
                defaults.set(savedOption, forKey: optionKey)
            } else {
                defaults.removeObject(forKey: optionKey)
            }
            if let savedAscending {
                defaults.set(savedAscending, forKey: ascendingKey)
            } else {
                defaults.removeObject(forKey: ascendingKey)
            }
        }

        let idA = try makeContact("Frank")
        let idB = try makeContact("Grace")
        let store = CRMStore(databaseManager: dbManager)

        // Configure a different sortOption with non-default sortAscending.
        let initialOption: ContactSortOption = .name
        let nonDefaultAscending = !initialOption.defaultAscending
        store.sortOption = initialOption
        store.sortAscending = nonDefaultAscending
        store.selectContact(idA)

        // Change sort and persist a new user preference.
        let currentOption: ContactSortOption = .createdAt
        let currentAscending = currentOption.defaultAscending
        store.sortOption = currentOption
        store.sortAscending = currentAscending
        store.selectContact(idB)

        let expectedOptionRaw = defaults.string(forKey: optionKey)
        let expectedAscending = defaults.object(forKey: ascendingKey) as? Bool

        // Going Back restores snapshot's sortOption and non-default sortAscending
        // without clobbering sortAscending or overwriting UserDefaults.
        store.goBack()
        XCTAssertEqual(store.sortOption, initialOption)
        XCTAssertEqual(store.sortAscending, nonDefaultAscending)
        XCTAssertEqual(defaults.string(forKey: optionKey), expectedOptionRaw)
        XCTAssertEqual(defaults.object(forKey: ascendingKey) as? Bool, expectedAscending)

        // Going Forward restores current sort without touching UserDefaults either.
        store.goForward()
        XCTAssertEqual(store.sortOption, currentOption)
        XCTAssertEqual(store.sortAscending, currentAscending)
        XCTAssertEqual(defaults.string(forKey: optionKey), expectedOptionRaw)
        XCTAssertEqual(defaults.object(forKey: ascendingKey) as? Bool, expectedAscending)
    }

    @MainActor
    func testSwitchingSidebarAwayFromAllContactsAllowsGoBackToAllContacts() {
        let store = CRMStore(databaseManager: dbManager)
        XCTAssertEqual(store.sidebarSelection, .allContacts)
        XCTAssertFalse(store.canGoBack)
        XCTAssertEqual(store.navigationHistory.entries.count, 1)

        store.sidebarSelection = .todayTasks
        XCTAssertTrue(store.canGoBack)

        store.goBack()
        XCTAssertEqual(store.sidebarSelection, .allContacts)
        XCTAssertFalse(store.canGoBack)
        XCTAssertTrue(store.canGoForward)
    }

    // MARK: - List Scroll Request

    @MainActor
    func testGoBackAndForwardEmitScrollRequestTargetingAnchor() throws {
        let anchorId = try makeContact("Hannah")
        let searchId = try makeContact("Ivan")
        let store = CRMStore(databaseManager: dbManager)

        XCTAssertNil(store.listScrollRequest)
        store.selectContact(anchorId)
        XCTAssertNil(store.listScrollRequest)

        // Preserved-anchor jump from search keeps anchorId and does not emit a scroll request.
        store.openContactPreservingListAnchor(searchId, openedFromSearch: true)
        XCTAssertNil(store.listScrollRequest)

        store.goBack()
        let firstScroll = try XCTUnwrap(store.listScrollRequest)
        XCTAssertEqual(firstScroll.contactId, anchorId)

        // Forward to the search-result snapshot still targets listAnchorContactId (not inspectorContactId).
        store.goForward()
        let secondScroll = try XCTUnwrap(store.listScrollRequest)
        XCTAssertEqual(secondScroll.contactId, anchorId)
        XCTAssertGreaterThan(secondScroll.token, firstScroll.token)
    }

    @MainActor
    func testPendingUnsavedChangesDefersScrollRequestUntilConfirmed() throws {
        let idA = try makeContact("Julia")
        let idB = try makeContact("Kevin")
        let store = CRMStore(databaseManager: dbManager)

        store.selectContact(idA)
        store.selectContact(idB)
        XCTAssertNil(store.listScrollRequest)

        store.inspectorStore.hasUnsavedContactChanges = true
        store.goBack()
        XCTAssertTrue(store.inspectorStore.isContactSelectionPending)
        XCTAssertNil(store.listScrollRequest)

        // Cancelling leaves listScrollRequest unchanged.
        store.cancelPendingContactSelection()
        XCTAssertNil(store.listScrollRequest)

        // Confirming emits listScrollRequest for the restored anchor.
        store.inspectorStore.hasUnsavedContactChanges = true
        store.goBack()
        XCTAssertNil(store.listScrollRequest)
        XCTAssertTrue(store.completePendingContactSelection(saveChanges: false))
        let scroll = try XCTUnwrap(store.listScrollRequest)
        XCTAssertEqual(scroll.contactId, idA)
    }

    @MainActor
    func testNavigatingToNilOrDeletedAnchorDoesNotEmitScrollRequest() throws {
        let idA = try makeContact("Laura")
        let idB = try makeContact("Mike")
        let store = CRMStore(databaseManager: dbManager)

        store.selectContact(idA)
        store.openContactPreservingListAnchor(idB, openedFromSearch: true)

        // First Back to A emits a valid scroll request.
        store.goBack()
        let previousScroll = try XCTUnwrap(store.listScrollRequest)
        XCTAssertEqual(previousScroll.contactId, idA)

        // Back to the initial empty snapshot (anchor == nil) must NOT emit a new request.
        store.goBack()
        XCTAssertNil(store.listAnchorContactId)
        XCTAssertEqual(store.listScrollRequest, previousScroll)

        // Delete A so B's anchor becomes stale, then Forward to B must NOT emit a new request.
        try dbManager.deleteContact(id: idA)
        store.refreshAllContacts()
        store.goForward()
        XCTAssertEqual(store.inspectorContactId, idB)
        XCTAssertNil(store.listAnchorContactId)
        XCTAssertEqual(store.listScrollRequest, previousScroll)
    }
}
