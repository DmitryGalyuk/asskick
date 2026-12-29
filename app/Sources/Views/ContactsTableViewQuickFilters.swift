import SwiftUI

enum FilterValue<Value: Hashable & Sendable>: Hashable, Sendable {
    case blank
    case value(Value)
}

enum FilterSelection<Value: Hashable & Sendable>: Hashable, Sendable {
    case all
    case subset(Set<FilterValue<Value>>)
}

struct FilterOption<Value: Hashable & Sendable>: Identifiable {
    let value: FilterValue<Value>
    let title: String
    let count: Int

    var id: FilterValue<Value> { value }
}

struct QuickFilterChip<Value: Hashable & Sendable>: View {
    let title: String
    let label: String
    @Binding var selection: FilterSelection<Value>
    let options: [FilterOption<Value>]
    let isActive: Bool
    @Binding var isPopoverPresented: Bool

    var body: some View {
        Button {
            isPopoverPresented = true
        } label: {
            HStack(spacing: 5) {
                Text(label)
                    .font(.caption.weight(isActive ? .semibold : .regular))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(isActive ? Color.accentColor : Color.primary)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                isActive ? Color.accentColor.opacity(0.12) : Color.clear,
                in: Capsule()
            )
            .overlay {
                Capsule()
                    .stroke(
                        isActive ? Color.accentColor : Color.secondary.opacity(0.25),
                        lineWidth: 1
                    )
            }
        }
        .buttonStyle(.plain)
        .popover(isPresented: $isPopoverPresented) {
            QuickFilterPopover(
                title: title,
                selection: $selection,
                options: options
            )
        }
    }
}

private struct QuickFilterPopover<Value: Hashable & Sendable>: View {
    let title: String
    @Binding var selection: FilterSelection<Value>
    let options: [FilterOption<Value>]

    @State private var searchText = ""
    @State private var showSelectedOnly = false
    @FocusState private var searchIsFocused: Bool

    private var selectedValues: Set<FilterValue<Value>> {
        switch selection {
        case .all: return Set(options.map(\.value))
        case .subset(let values): return values
        }
    }

    private var visibleOptions: [FilterOption<Value>] {
        options.filter { option in
            let matchesSearch = searchText.isEmpty ||
                option.title.localizedCaseInsensitiveContains(searchText)
            let matchesSelection = !showSelectedOnly || selectedValues.contains(option.value)
            return matchesSearch && matchesSelection
        }
    }

    var body: some View {
        VStack(spacing: 9) {
            Text("Фильтр «\(title)»")
                .font(.headline)

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Поиск", text: $searchText)
                    .textFieldStyle(.plain)
                    .focused($searchIsFocused)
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
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .stroke(searchIsFocused ? Color.accentColor : Color.secondary.opacity(0.35), lineWidth: 2)
            }

            HStack {
                Button(selectionIsAll ? "Снять все" : "Выбрать все") {
                    if selectionIsAll {
                        selection = .subset([])
                    } else {
                        selection = .all
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)

                Spacer()

                Button("Только выбранные") {
                    showSelectedOnly.toggle()
                }
                .buttonStyle(.plain)
                .foregroundStyle(showSelectedOnly ? Color.accentColor : Color.secondary)
            }
            .font(.callout)

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(visibleOptions) { option in
                        Button {
                            toggle(option.value)
                        } label: {
                            HStack(spacing: 9) {
                                Image(systemName: selectedValues.contains(option.value) ? "checkmark.square.fill" : "square")
                                    .font(.system(size: 18))
                                    .foregroundStyle(selectedValues.contains(option.value) ? Color.accentColor : Color.secondary)
                                    .frame(width: 20)
                                Text(option.title)
                                    .lineLimit(1)
                                Spacer(minLength: 12)
                                Text(option.count.formatted())
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)

                        if option.id != visibleOptions.last?.id {
                            Divider()
                        }
                    }
                }
            }
            .frame(maxHeight: 340)
        }
        .padding(14)
        .frame(width: 330)
    }

    private var selectionIsAll: Bool {
        if case .all = selection { return true }
        return false
    }

    private func toggle(_ value: FilterValue<Value>) {
        var values = selectedValues
        if !values.insert(value).inserted {
            values.remove(value)
        }
        let allValues = Set(options.map(\.value))
        selection = values == allValues ? .all : .subset(values)
    }
}
