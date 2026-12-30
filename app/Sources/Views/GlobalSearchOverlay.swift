import AppKit
import Observation
import SwiftUI

@Observable
final class GlobalSearchState {
    static let fieldWidth: CGFloat = 300
    static let resultsWidth: CGFloat = 360

    var query = ""
    var results: [GlobalSearchResult] = []
    var highlightedIndex = 0
    var isDropdownPresented = false
    var isSearching = false
    var isFieldFocused = false
    var fieldWindowFrame: CGRect = .zero
    var dropdownWindowFrame: CGRect = .zero
    var rootWindowFrame: CGRect = .zero

    @ObservationIgnored var searchTask: Task<Void, Never>?
    @ObservationIgnored weak var searchWindow: NSWindow?
    @ObservationIgnored var outsideClickMonitor: Any?

    var resultsTrailingInset: CGFloat {
        max(0, rootWindowFrame.maxX - fieldWindowFrame.maxX)
    }

    var resultsTopInset: CGFloat {
        max(6, rootWindowFrame.maxY - fieldWindowFrame.minY + 6)
    }

    func cancelSearch() {
        searchTask?.cancel()
        searchTask = nil
        isSearching = false
    }

    func clearSearch() {
        cancelSearch()
        query = ""
        results = []
        highlightedIndex = 0
        isDropdownPresented = false
        dropdownWindowFrame = .zero
    }

    func installOutsideClickMonitor(store: CRMStore) {
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, let window = self.searchWindow, event.window === window else {
                return event
            }
            guard self.isDropdownPresented || self.isFieldFocused || store.isGlobalSearchPresented else {
                return event
            }
            let point = event.locationInWindow
            guard !self.fieldWindowFrame.contains(point),
                !self.dropdownWindowFrame.contains(point) else {
                return event
            }
            self.isDropdownPresented = false
            self.resignSearchFocus()
            store.isGlobalSearchPresented = false
            return event
        }
    }


    func removeOutsideClickMonitor() {
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
        }
        outsideClickMonitor = nil
        dropdownWindowFrame = .zero
        cancelSearch()
    }

    func resignSearchFocus() {
        isFieldFocused = false
        guard let window = searchWindow ?? NSApp.keyWindow else { return }
        if window.firstResponder is NSTextView || window.firstResponder is NSTextField {
            window.makeFirstResponder(nil)
        }
    }

}

struct GlobalSearchField: View {
    @Bindable var store: CRMStore
    @Bindable var searchState: GlobalSearchState
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Поиск контактов…", text: $searchState.query)
                .textFieldStyle(.plain)
                .focused($isSearchFocused)
                .onSubmit(openHighlightedResult)
            if !searchState.query.isEmpty {
                Button {
                    searchState.clearSearch()
                    isSearchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Очистить поиск")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(minWidth: GlobalSearchState.fieldWidth, idealWidth: GlobalSearchState.fieldWidth,
               maxWidth: GlobalSearchState.fieldWidth)
        .fixedSize(horizontal: true, vertical: false)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
        }
        .background {
            WindowFrameReader { window, frame in
                searchState.searchWindow = window
                if searchState.fieldWindowFrame != frame {
                    searchState.fieldWindowFrame = frame
                }
            }
        }
        .onAppear {
            searchState.installOutsideClickMonitor(store: store)
            if store.isGlobalSearchPresented {
                isSearchFocused = true
            }
        }
        .onDisappear {
            searchState.removeOutsideClickMonitor()
        }
        .onChange(of: store.isGlobalSearchPresented) { _, isPresented in
            if isPresented {
                isSearchFocused = true
            }
        }
        .onChange(of: searchState.isFieldFocused) { _, isFocused in
            isSearchFocused = isFocused
        }
        .onChange(of: isSearchFocused) { _, isFocused in
            searchState.isFieldFocused = isFocused
            store.isGlobalSearchPresented = isFocused
            if isFocused && !searchState.query.isEmpty {
                searchState.isDropdownPresented = true
            }
        }
        .onChange(of: searchState.query) { _, newValue in
            updateResults(for: newValue)
        }
        .onKeyPress(.upArrow) {
            guard searchState.isDropdownPresented, !searchState.results.isEmpty else { return .ignored }
            searchState.highlightedIndex = max(0, searchState.highlightedIndex - 1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard searchState.isDropdownPresented, !searchState.results.isEmpty else { return .ignored }
            searchState.highlightedIndex = min(
                searchState.results.count - 1,
                searchState.highlightedIndex + 1
            )
            return .handled
        }
        .onKeyPress(.escape) {
            searchState.isDropdownPresented = false
            searchState.resignSearchFocus()
            isSearchFocused = false
            store.isGlobalSearchPresented = false
            return .handled
        }

        .accessibilityLabel("Поиск контактов")
    }

    private func updateResults(for newQuery: String) {
        searchState.searchTask?.cancel()
        let trimmedQuery = newQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else {
            searchState.clearSearch()
            return
        }

        searchState.isDropdownPresented = true
        searchState.isSearching = true
        let cachedContacts = store.allContacts
        let cachedChannels = store.channelsByContactId
        let databaseManager = store.databaseManager

        searchState.searchTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(150))
                try Task.checkCancellation()
                let searchOperation = Task.detached(priority: .userInitiated) {
                    try databaseManager.dbWriter.read { db in
                        try databaseManager.searchGlobalContacts(
                            query: trimmedQuery,
                            cachedContacts: cachedContacts,
                            cachedChannels: cachedChannels,
                            in: db
                        )
                    }
                }
                let results = try await withTaskCancellationHandler {
                    try await searchOperation.value
                } onCancel: {
                    searchOperation.cancel()
                }
                try Task.checkCancellation()
                guard searchState.query.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedQuery else {
                    return
                }
                searchState.results = results
                searchState.highlightedIndex = 0
                searchState.isSearching = false
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled,
                      searchState.query.trimmingCharacters(in: .whitespacesAndNewlines) == trimmedQuery else {
                    return
                }
                searchState.isSearching = false
                store.lastErrorMessage = error.localizedDescription
            }
        }
    }

    private func openHighlightedResult() {
        guard searchState.isDropdownPresented,
              searchState.results.indices.contains(searchState.highlightedIndex) else {
            return
        }
        open(searchState.results[searchState.highlightedIndex])
    }

    private func open(_ result: GlobalSearchResult) {
        store.openContactPreservingListAnchor(result.id, openedFromSearch: true)
        searchState.clearSearch()
        searchState.resignSearchFocus()
        isSearchFocused = false
        store.isGlobalSearchPresented = false
    }

}

struct GlobalSearchResultsPanel: View {
    @Bindable var searchState: GlobalSearchState
    let onSelect: (GlobalSearchResult) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if searchState.isSearching {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }

            if searchState.results.isEmpty {
                if !searchState.isSearching {
                    Text("Никого не найдено")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(searchState.results) { result in
                                searchRow(result, isHighlighted: isHighlighted(result))
                                    .onTapGesture {
                                        onSelect(result)
                                    }
                                    .id(result.id)
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 300)
                    .disabled(searchState.isSearching)
                    .onChange(of: searchState.highlightedIndex) { _, index in
                        guard searchState.results.indices.contains(index) else { return }
                        proxy.scrollTo(searchState.results[index].id, anchor: .center)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
        .background {
            WindowFrameReader { _, frame in
                if searchState.dropdownWindowFrame != frame {
                    searchState.dropdownWindowFrame = frame
                }
            }
        }
    }

    @ViewBuilder
    private func searchRow(_ result: GlobalSearchResult, isHighlighted: Bool) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(result.displayName)
                    .font(.body.weight(isHighlighted ? .semibold : .regular))
                if let secondary = result.secondaryIdentifier {
                    Text(secondary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            isHighlighted ? Color.accentColor.opacity(0.16) : Color.clear,
            in: RoundedRectangle(cornerRadius: 7)
        )
        .contentShape(Rectangle())
    }

    private func isHighlighted(_ result: GlobalSearchResult) -> Bool {
        searchState.results.indices.contains(searchState.highlightedIndex) &&
            searchState.results[searchState.highlightedIndex].id == result.id
    }
}

struct WindowFrameReader: NSViewRepresentable {
    let onFrameChange: (NSWindow, CGRect) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = ReportingView()
        view.onFrameChange = onFrameChange
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? ReportingView)?.onFrameChange = onFrameChange
    }

    private final class ReportingView: NSView {
        var onFrameChange: ((NSWindow, CGRect) -> Void)?

        override func layout() {
            super.layout()
            guard let window else { return }
            let frame = convert(bounds, to: nil)
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window else { return }
                self.onFrameChange?(window, frame)
            }
        }
    }
}
