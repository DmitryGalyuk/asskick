import SwiftUI

extension ContactsTableView {
    // MARK: - Filter Header & Quick Filters

    var filterHeader: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Поиск по имени, нику, телефону, досье или чатам (FTS5)...", text: Bindable(store).listSearchText)
                        .textFieldStyle(.plain)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                )

                if hasActiveFilters {
                    Button {
                        let baseSQL: String?
                        if case .smartList(let listId) = store.sidebarSelection {
                            baseSQL = store.smartLists.first(where: { $0.id == listId })?.sqlQuery
                        } else {
                            baseSQL = nil
                        }
                        let sql = SmartListSQLService.buildFilterSQL(
                            sidebarSelection: store.sidebarSelection,
                            baseSmartListSQL: baseSQL,
                            searchText: searchText,
                            hideDoNotDisturb: hideDoNotDisturb,
                            locationSelection: locationFilter,
                            relationshipSelection: relationshipFilter,
                            stageSelection: stageFilter,
                            interestSelection: interestFilter
                        )
                        saveAsSmartListDraft = SmartListDraftPayload(sql: sql)
                    } label: {
                        Label("Сохранить как список", systemImage: "folder.badge.plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            HStack(spacing: 8) {
                Picker("Сортировка", selection: Binding(
                    get: { store.sortOption },
                    set: { store.sortOption = $0 }
                )) {
                    ForEach(ContactSortOption.allCases) { option in
                        Text(option.localizedTitle).tag(option)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    store.sortAscending.toggle()
                } label: {
                    Image(systemName: store.sortAscending ? "arrow.up" : "arrow.down")
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(store.sortAscending ? "По возрастанию" : "По убыванию")
            }

            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(orderedFilterKinds, id: \.self) { kind in
                            filterControl(for: kind)
                        }
                    }
                }
                .frame(maxWidth: .infinity)

                Button("Сбросить все") {
                    resetFilters()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!hasActiveFilters)
                .help("Сбросить поиск и все фильтры")
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.4))
    }

    func refreshFilterOptionsCacheIfNeeded() {
        let revision = store.contactListRevision
        guard cachedFilterOptions.revision != revision else { return }
        cachedFilterOptions = buildFilterOptionsCache(for: store.allContacts, revision: revision)
    }

    private func buildFilterOptionsCache(for contacts: [ContactListItem], revision: Int) -> ContactFilterOptionsCache {
        var locationCounts: [String: Int] = [:]
        var locationBlankCount = 0
        var relationshipCounts: [RelationshipLevel: Int] = [:]
        var stageCounts: [ContactStage: Int] = [:]
        var interestBlankCount = 0
        var interestCounts: [InterestQuickFilter: Int] = [:]
        let interestCases = InterestQuickFilter.allCases.filter { $0 != .all }

        for contact in contacts {
            if let location = formattedLocation(country: contact.countryCode, city: contact.city) {
                locationCounts[location, default: 0] += 1
            } else {
                locationBlankCount += 1
            }
            relationshipCounts[contact.relationshipLevel, default: 0] += 1
            stageCounts[contact.stage, default: 0] += 1
            if contact.interestProduct == .none && contact.interestBusiness == .none {
                interestBlankCount += 1
            }
            for filter in interestCases where interestFilterMatches(filter, contact: contact) {
                interestCounts[filter, default: 0] += 1
            }
        }

        let locationOptions = [FilterOption(value: .blank, title: "(Пусто)", count: locationBlankCount)] +
            locationCounts.keys.sorted().map { location in
                FilterOption(
                    value: .value(location),
                    title: locationOptionTitle(for: location),
                    count: locationCounts[location, default: 0]
                )
            }

        let relationshipOptions = [FilterOption(value: .blank, title: "(Пусто)", count: 0)] +
            RelationshipLevel.allCases.map { level in
                FilterOption(value: .value(level), title: level.localizedTitle, count: relationshipCounts[level, default: 0])
            }

        let stageOptions = [FilterOption(value: .blank, title: "(Пусто)", count: 0)] +
            ContactStage.allCases.map { stage in
                FilterOption(value: .value(stage), title: stage.localizedTitle, count: stageCounts[stage, default: 0])
            }

        let interestOptions = [FilterOption(value: .blank, title: "(Пусто)", count: interestBlankCount)] +
            interestCases.map { filter in
                FilterOption(value: .value(filter), title: filter.title, count: interestCounts[filter, default: 0])
            }

        return ContactFilterOptionsCache(
            revision: revision,
            locationOptions: locationOptions,
            knownLocationValues: Set(locationCounts.keys),
            relationshipOptions: relationshipOptions,
            stageOptions: stageOptions,
            interestOptions: interestOptions
        )
    }

    private func locationOptionTitle(for location: String) -> String {
        let components = location.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let countryCode = components.first
        let cityName = components.count > 1 ? components.dropFirst().joined(separator: ", ") : nil
        var title = location
        if let countryCode, let entry = CountryCatalog.entry(for: countryCode) {
            title = entry.flag + " " + entry.nameRU
            if let cityName, !cityName.isEmpty {
                title += ", " + CityCatalog.displayName(for: cityName, countryCode: countryCode)
            }
        } else if let cityName {
            title = CityCatalog.displayName(for: cityName, countryCode: nil)
        }
        return title
    }

    private var locationFilterOptions: [FilterOption<String>] {
        let baseOptions = cachedFilterOptions.locationOptions
        guard case .subset(let selected) = locationFilter else {
            return baseOptions
        }
        var missingLocations: [String] = []
        for value in selected {
            if case .value(let location) = value,
               !cachedFilterOptions.knownLocationValues.contains(location) {
                missingLocations.append(location)
            }
        }
        guard !missingLocations.isEmpty else {
            return baseOptions
        }
        var merged = Array(baseOptions.dropFirst())
        for location in missingLocations {
            merged.append(FilterOption(value: .value(location), title: locationOptionTitle(for: location), count: 0))
        }
        merged.sort { lhs, rhs in
            guard case .value(let lhsKey) = lhs.value,
                  case .value(let rhsKey) = rhs.value else {
                return false
            }
            return lhsKey < rhsKey
        }
        return (baseOptions.first.map { [$0] } ?? []) + merged
    }

    private var relationshipFilterOptions: [FilterOption<RelationshipLevel>] {
        cachedFilterOptions.relationshipOptions
    }

    private var stageFilterOptions: [FilterOption<ContactStage>] {
        cachedFilterOptions.stageOptions
    }

    private var interestFilterOptions: [FilterOption<InterestQuickFilter>] {
        cachedFilterOptions.interestOptions
    }

    private var orderedFilterKinds: [ContactFilterKind] {
        if let filterOrderWhilePopoverOpen {
            return filterOrderWhilePopoverOpen
        }
        return ContactFilterKind.allCases.sorted { lhs, rhs in
            let lhsIsActive = isFilterActive(lhs)
            let rhsIsActive = isFilterActive(rhs)
            return lhsIsActive == rhsIsActive ? lhs.rawValue < rhs.rawValue : lhsIsActive
        }
    }

    @ViewBuilder
    private func filterControl(for kind: ContactFilterKind) -> some View {
        switch kind {
        case .location:
            let options = locationFilterOptions
            QuickFilterChip(
                title: "Город",
                label: selectionLabel(locationFilter, title: "Город", options: options),
                selection: Bindable(store).locationFilter,
                options: options,
                isActive: locationFilter != .all,
                isPopoverPresented: popoverBinding(for: .location)
            )
        case .relationship:
            let options = relationshipFilterOptions
            QuickFilterChip(
                title: "Глубина отношений",
                label: selectionLabel(relationshipFilter, title: "Глубина", options: options),
                selection: Bindable(store).relationshipFilter,
                options: options,
                isActive: relationshipFilter != .all,
                isPopoverPresented: popoverBinding(for: .relationship)
            )
        case .stage:
            let options = stageFilterOptions
            QuickFilterChip(
                title: "Этап",
                label: selectionLabel(stageFilter, title: "Этап", options: options),
                selection: Bindable(store).stageFilter,
                options: options,
                isActive: stageFilter != .all,
                isPopoverPresented: popoverBinding(for: .stage)
            )
        case .interest:
            let options = interestFilterOptions
            QuickFilterChip(
                title: "Интерес",
                label: selectionLabel(interestFilter, title: "Интерес", options: options),
                selection: Bindable(store).interestFilter,
                options: options,
                isActive: interestFilter != .all,
                isPopoverPresented: popoverBinding(for: .interest)
            )
        case .doNotDisturb:
            Toggle("Скрыть сложные", isOn: Bindable(store).hideDoNotDisturb)
                .toggleStyle(.checkbox)
                .font(.caption.weight(hideDoNotDisturb ? .semibold : .regular))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    hideDoNotDisturb ? Color.accentColor.opacity(0.12) : Color.clear,
                    in: Capsule()
                )
                .overlay {
                    Capsule()
                        .stroke(
                            hideDoNotDisturb ? Color.accentColor : Color.secondary.opacity(0.25),
                            lineWidth: 1
                        )
                }
        }
    }

    private func selectionLabel<Value: Hashable & Sendable>(
        _ selection: FilterSelection<Value>,
        title: String,
        options: [FilterOption<Value>]
    ) -> String {
        switch selection {
        case .all:
            return title
        case .subset(let selected):
            guard !selected.isEmpty else { return "\(title) (0)" }
            guard selected.count == 1, let value = selected.first else {
                return "\(title) (\(selected.count))"
            }
            let selectedTitle = options.first(where: { $0.value == value })?.title ?? "(Пусто)"
            return "\(title): \(selectedTitle)"
        }
    }

    private func popoverBinding(for kind: ContactFilterKind) -> Binding<Bool> {
        Binding(
            get: { openFilterPopover == kind },
            set: { isPresented in
                if isPresented {
                    if filterOrderWhilePopoverOpen == nil {
                        filterOrderWhilePopoverOpen = orderedFilterKinds
                    }
                    openFilterPopover = kind
                } else if openFilterPopover == kind {
                    openFilterPopover = nil
                    filterOrderWhilePopoverOpen = nil
                }
            }
        )
    }

    private func isFilterActive(_ kind: ContactFilterKind) -> Bool {
        switch kind {
        case .location: return locationFilter != .all
        case .relationship: return relationshipFilter != .all
        case .stage: return stageFilter != .all
        case .interest: return interestFilter != .all
        case .doNotDisturb: return hideDoNotDisturb
        }
    }

    private func interestFilterMatches(_ filter: InterestQuickFilter, contact: ContactListItem) -> Bool {
        switch filter {
        case .all: return true
        case .productYes: return contact.interestProduct == .yes
        case .businessYes: return contact.interestBusiness == .yes
        case .eitherYes:
            return contact.interestProduct == .yes || contact.interestBusiness == .yes
        }
    }

    var hasActiveFilters: Bool {
        !searchText.isEmpty ||
        locationFilter != .all ||
        relationshipFilter != .all ||
        stageFilter != .all ||
        interestFilter != .all ||
        hideDoNotDisturb
    }

    func resetFilters() {
        searchText = ""
        locationFilter = .all
        relationshipFilter = .all
        stageFilter = .all
        interestFilter = .all
        hideDoNotDisturb = false
    }
}

struct ContactListFilterRequest: Hashable, Sendable {
    let revision: Int
    let sidebarSelection: SidebarSelection
    let searchText: String
    let locationFilter: FilterSelection<String>
    let relationshipFilter: FilterSelection<RelationshipLevel>
    let stageFilter: FilterSelection<ContactStage>
    let interestFilter: FilterSelection<InterestQuickFilter>
    let hideDoNotDisturb: Bool
    let sortOption: ContactSortOption
    let sortAscending: Bool
    let birthdayContactIDs: Set<Int64>
    let smartListContactIDs: Set<Int64>
}

enum ContactListFiltering {
    static func filter(
        _ contacts: [ContactListItem],
        request: ContactListFilterRequest
    ) -> [ContactListItem]? {
        let queryTokens = SearchNormalizer.queryTokens(from: request.searchText)
        if request.sidebarSelection == .allContacts,
           queryTokens.isEmpty,
           request.locationFilter == .all,
           request.relationshipFilter == .all,
           request.stageFilter == .all,
           request.interestFilter == .all,
           !request.hideDoNotDisturb {
            return CRMStore.sortedContacts(
                contacts,
                option: request.sortOption,
                ascending: request.sortAscending
            )
        }

        var result: [ContactListItem] = []
        result.reserveCapacity(contacts.count)

        for (index, contact) in contacts.enumerated() {
            if index.isMultiple(of: 128), Task.isCancelled {
                return nil
            }

            switch request.sidebarSelection {
            case .upcomingBirthdays where !request.birthdayContactIDs.contains(contact.id):
                continue
            case .smartList where !request.smartListContactIDs.contains(contact.id):
                continue
            default:
                break
            }

            if !queryTokens.allSatisfy({ contact.searchBlob.contains($0) }) {
                continue
            }

            let location = Self.formattedLocation(country: contact.countryCode, city: contact.city)
            let locationValue = location.map(FilterValue.value) ?? .blank
            if !Self.includes(request.locationFilter, value: locationValue) {
                continue
            }

            if !Self.includes(request.relationshipFilter, value: .value(contact.relationshipLevel)) {
                continue
            }
            if !Self.includes(request.stageFilter, value: .value(contact.stage)) {
                continue
            }
            if request.hideDoNotDisturb && contact.doNotDisturb {
                continue
            }

            if !Self.includesInterest(request.interestFilter, contact: contact) {
                continue
            }

            result.append(contact)
        }
        return CRMStore.sortedContacts(
            result,
            option: request.sortOption,
            ascending: request.sortAscending
        )
    }

    private static func includes<Value: Hashable & Sendable>(
        _ selection: FilterSelection<Value>,
        value: FilterValue<Value>
    ) -> Bool {
        switch selection {
        case .all: return true
        case .subset(let values): return values.contains(value)
        }
    }

    private static func includesInterest(
        _ selection: FilterSelection<InterestQuickFilter>,
        contact: ContactListItem
    ) -> Bool {
        switch selection {
        case .all:
            return true
        case .subset(let selected):
            if selected.contains(.blank),
               contact.interestProduct == .none && contact.interestBusiness == .none {
                return true
            }
            return selected.contains { value in
                guard case .value(let filter) = value else { return false }
                switch filter {
                case .all: return true
                case .productYes: return contact.interestProduct == .yes
                case .businessYes: return contact.interestBusiness == .yes
                case .eitherYes:
                    return contact.interestProduct == .yes || contact.interestBusiness == .yes
                }
            }
        }
    }

    private static func formattedLocation(country: String?, city: String?) -> String? {
        let parts = [country, city].compactMap { Normalization.nilIfBlank($0) }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

struct ContactFilterOptionsCache {
    var revision: Int?
    var locationOptions: [FilterOption<String>] = [FilterOption(value: .blank, title: "(Пусто)", count: 0)]
    var knownLocationValues: Set<String> = []
    var relationshipOptions: [FilterOption<RelationshipLevel>] =
        [FilterOption(value: .blank, title: "(Пусто)", count: 0)] +
        RelationshipLevel.allCases.map { FilterOption(value: .value($0), title: $0.localizedTitle, count: 0) }
    var stageOptions: [FilterOption<ContactStage>] =
        [FilterOption(value: .blank, title: "(Пусто)", count: 0)] +
        ContactStage.allCases.map { FilterOption(value: .value($0), title: $0.localizedTitle, count: 0) }
    var interestOptions: [FilterOption<InterestQuickFilter>] =
        [FilterOption(value: .blank, title: "(Пусто)", count: 0)] +
        InterestQuickFilter.allCases.filter { $0 != .all }.map { FilterOption(value: .value($0), title: $0.title, count: 0) }
}

enum ContactFilterKind: Int, CaseIterable, Hashable {
    case location
    case relationship
    case stage
    case interest
    case doNotDisturb
}
