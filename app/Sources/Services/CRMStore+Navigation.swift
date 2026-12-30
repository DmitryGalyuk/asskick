import Foundation
import GRDB

extension CRMStore {
    // MARK: - Navigation Derived State

    /// Active contact displayed in `InspectorStore` / `ContactInspectorView`.
    var inspectorContactId: Int64? {
        inspectorStore.selectedContactId
    }

    /// Backwards-compatible alias for the active inspector contact ID.
    var selectedContactId: Int64? {
        inspectorStore.selectedContactId
    }

    /// Snapshot of the active list filters and sort state.
    var listFilterState: ContactListFilterState {
        ContactListFilterState(
            sidebarSelection: sidebarSelection,
            searchText: listSearchText,
            locationFilter: locationFilter,
            relationshipFilter: relationshipFilter,
            stageFilter: stageFilter,
            interestFilter: interestFilter,
            hideDoNotDisturb: hideDoNotDisturb,
            sortOption: sortOption,
            sortAscending: sortAscending
        )
    }

    var isViewingSearchResult: Bool {
        navigationHistory.currentSnapshot?.openedFromSearch == true
    }

    var canGoBack: Bool {
        navigationHistory.canGoBack
    }

    var canGoForward: Bool {
        navigationHistory.canGoForward
    }

    var isListAnchorDetached: Bool {
        guard let anchorId = listAnchorContactId else { return false }
        return inspectorContactId != anchorId
    }

    // MARK: - Selection & Navigation

    /// Normal list selection: syncs both `listAnchorContactId` and `inspectorContactId`,
    /// and pushes a navigation snapshot with `openedFromSearch = false`.
    func selectContact(_ id: Int64?) {
        guard inspectorContactId != id || listAnchorContactId != id || isViewingSearchResult else {
            return
        }
        guard !inspectorStore.hasUnsavedContactChanges else {
            inspectorStore.requestContactSelection(
                id,
                listAnchorContactId: id,
                filterState: listFilterState,
                openedFromSearch: false,
                historyTargetIndex: nil,
                recordsHistory: true
            )
            return
        }
        applySelection(
            inspectorContactId: id,
            listAnchorContactId: id,
            openedFromSearch: false,
            recordsHistory: true
        )
    }

    /// Preserved-anchor jump API (seam for task 034 global search):
    /// opens `contactId` in the inspector without altering filters, sort, scroll position,
    /// or `listAnchorContactId`.
    func openContactPreservingListAnchor(_ contactId: Int64, openedFromSearch: Bool = true) {
        let targetAnchor = listAnchorContactId
        if inspectorContactId == contactId && isViewingSearchResult == openedFromSearch {
            return
        }
        guard !inspectorStore.hasUnsavedContactChanges else {
            inspectorStore.requestContactSelection(
                contactId,
                listAnchorContactId: targetAnchor,
                filterState: listFilterState,
                openedFromSearch: openedFromSearch,
                historyTargetIndex: nil,
                recordsHistory: true
            )
            return
        }
        applySelection(
            inspectorContactId: contactId,
            listAnchorContactId: targetAnchor,
            openedFromSearch: openedFromSearch,
            recordsHistory: true
        )
    }

    /// Returns the inspector to the currently anchored list row without altering filters or scroll.
    func returnToListAnchor() {
        guard let anchorId = listAnchorContactId else { return }
        selectContact(anchorId)
    }

    /// Steps backward in navigation history, skipping entries whose target contact no longer exists.
    func goBack() {
        guard let candidate = navigationHistory.candidateBack(where: isSnapshotTargetAvailable) else {
            return
        }
        navigateToHistoryCandidate(index: candidate.index, snapshot: candidate.snapshot)
    }

    /// Steps forward in navigation history, skipping entries whose target contact no longer exists.
    func goForward() {
        guard let candidate = navigationHistory.candidateForward(where: isSnapshotTargetAvailable) else {
            return
        }
        navigateToHistoryCandidate(index: candidate.index, snapshot: candidate.snapshot)
    }

    @discardableResult
    func completePendingContactSelection(
        saveChanges: Bool = false,
        contact: Contact? = nil
    ) -> Bool {
        guard let request = inspectorStore.takePendingContactSelection() else { return false }
        if saveChanges {
            guard let contact, updateContact(contact) else { return false }
        }
        inspectorStore.hasUnsavedContactChanges = false
        if let historyIndex = request.historyTargetIndex {
            navigationHistory.move(to: historyIndex)
            if let filterState = request.filterState {
                applyFilterStateIfNeeded(filterState)
            }
            let sanitizedAnchor = sanitizeListAnchor(request.listAnchorContactId)
            listAnchorContactId = sanitizedAnchor
            inspectorStore.selectContact(request.contactId)
            emitListScrollRequest(for: sanitizedAnchor)
            AppLog.debug(
                "Completed pending history navigation: historyIndex=\(historyIndex) inspectorContactId=\(request.contactId ?? -1) listAnchorContactId=\(sanitizedAnchor ?? -1) openedFromSearch=\(request.openedFromSearch)",
                category: .app
            )
            return true
        }
        if let filterState = request.filterState {
            applyFilterStateIfNeeded(filterState)
        }
        applySelection(
            inspectorContactId: request.contactId,
            listAnchorContactId: request.listAnchorContactId,
            openedFromSearch: request.openedFromSearch,
            recordsHistory: request.recordsHistory
        )
        return true
    }

    func cancelPendingContactSelection() {
        inspectorStore.cancelPendingContactSelection()
    }

    func recordCurrentNavigationSnapshot(openedFromSearch: Bool) {
        let snapshot = NavigationSnapshot(
            inspectorContactId: inspectorContactId,
            listAnchorContactId: listAnchorContactId,
            filterState: listFilterState,
            openedFromSearch: openedFromSearch
        )
        navigationHistory.push(snapshot)
    }

    func clearStaleListAnchorIfNeeded(deletedContactId: Int64) {
        if listAnchorContactId == deletedContactId {
            listAnchorContactId = nil
        }
    }

    // MARK: - Navigation Helpers

    private func navigateToHistoryCandidate(index: Int, snapshot: NavigationSnapshot) {
        let sanitizedAnchor = sanitizeListAnchor(snapshot.listAnchorContactId)
        guard !inspectorStore.hasUnsavedContactChanges else {
            inspectorStore.requestContactSelection(
                snapshot.inspectorContactId,
                listAnchorContactId: sanitizedAnchor,
                filterState: snapshot.filterState,
                openedFromSearch: snapshot.openedFromSearch,
                historyTargetIndex: index,
                recordsHistory: false
            )
            return
        }
        navigationHistory.move(to: index)
        applyFilterStateIfNeeded(snapshot.filterState)
        listAnchorContactId = sanitizedAnchor
        inspectorStore.selectContact(snapshot.inspectorContactId)
        emitListScrollRequest(for: sanitizedAnchor)
        AppLog.debug(
            "History navigation: historyIndex=\(index) inspectorContactId=\(snapshot.inspectorContactId ?? -1) listAnchorContactId=\(sanitizedAnchor ?? -1) openedFromSearch=\(snapshot.openedFromSearch)",
            category: .app
        )
    }

    private func emitListScrollRequest(for anchorId: Int64?) {
        guard let anchorId else { return }
        nextListScrollRequestToken &+= 1
        listScrollRequest = ListScrollRequest(
            contactId: anchorId,
            token: nextListScrollRequestToken
        )
    }

    private func applySelection(
        inspectorContactId: Int64?,
        listAnchorContactId anchorId: Int64?,
        openedFromSearch: Bool,
        recordsHistory: Bool
    ) {
        listAnchorContactId = anchorId
        inspectorStore.selectContact(inspectorContactId)
        if recordsHistory {
            recordCurrentNavigationSnapshot(openedFromSearch: openedFromSearch)
        }
    }

    private func applyFilterStateIfNeeded(_ target: ContactListFilterState) {
        guard target.requiresListReload(comparedTo: listFilterState) else { return }
        isRestoringNavigationSnapshot = true
        defer { isRestoringNavigationSnapshot = false }
        if sidebarSelection != target.sidebarSelection {
            sidebarSelection = target.sidebarSelection
        }
        if listSearchText != target.searchText {
            listSearchText = target.searchText
        }
        if locationFilter != target.locationFilter {
            locationFilter = target.locationFilter
        }
        if relationshipFilter != target.relationshipFilter {
            relationshipFilter = target.relationshipFilter
        }
        if stageFilter != target.stageFilter {
            stageFilter = target.stageFilter
        }
        if interestFilter != target.interestFilter {
            interestFilter = target.interestFilter
        }
        if hideDoNotDisturb != target.hideDoNotDisturb {
            hideDoNotDisturb = target.hideDoNotDisturb
        }
        if sortOption != target.sortOption {
            sortOption = target.sortOption
        }
        if sortAscending != target.sortAscending {
            sortAscending = target.sortAscending
        }
    }

    private func isSnapshotTargetAvailable(_ snapshot: NavigationSnapshot) -> Bool {
        guard let contactId = snapshot.inspectorContactId else { return true }
        return contactExistsInDatabase(id: contactId)
    }

    private func sanitizeListAnchor(_ anchorId: Int64?) -> Int64? {
        guard let anchorId else { return nil }
        return contactExistsInDatabase(id: anchorId) ? anchorId : nil
    }

    private func contactExistsInDatabase(id: Int64) -> Bool {
        if allContacts.contains(where: { $0.id == id }) {
            return true
        }
        return (try? databaseManager.dbWriter.read { db in
            try Contact.exists(db, key: id)
        }) ?? false
    }
}
