import AppKit
import SwiftUI

extension ContactDetailEditor {
    // MARK: - Header Section

    var headerSection: some View {
        let channels = inspectorStore.channels
        let channelTypes = store.channelRegistry
        let existingTypeCodes = Set(channels.map(\.typeCode))
        let derivedChannels = channels
            .first(where: { $0.typeCode == "phone" })
            .map { channelTypes.strategy(for: "phone").derivedChips(from: $0, existingTypeCodes: existingTypeCodes) }
            ?? []

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .center, spacing: 6) {
                        Text(fullName.isEmpty ? "Имя контакта" : fullName)
                            .font(.title2.bold())
                            .lineLimit(1)
                            .padding(.trailing, 4)
                            .hidden()
                            .overlay(alignment: .leading) {
                                TextField("Имя контакта", text: $fullName)
                                    .font(.title2.bold())
                                    .textFieldStyle(.plain)
                                    .focused($isFullNameFocused)
                                    .onSubmit { persistContactChanges() }
                            }

                        Button {
                            copyFullName()
                        } label: {
                            Image(systemName: didCopyFullName ? "checkmark" : "doc.on.doc")
                                .font(.callout)
                                .foregroundStyle(didCopyFullName ? Color.green : Color.secondary)
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(didCopyFullName ? "Скопировано" : "Скопировать имя")
                        .accessibilityLabel("Скопировать имя контакта")
                        .disabled(trimmedFullName.isEmpty)
                    }



                    FlowLayout(spacing: 6) {
                        if let location = locationSummary {
                            summaryChip(location, systemImage: "mappin.and.ellipse")
                        }

                        ForEach(channels) { channel in channelChip(channel) }
                        ForEach(derivedChannels) { channel in derivedChannelChip(channel) }

                        Button {
                            resetChannelPopoverDraft()
                            activeChannelPopover = .header
                        } label: {
                            Image(systemName: "plus")
                                .font(.caption2.weight(.semibold))
                                .frame(width: 20, height: 20)
                                .background(Color.accentColor.opacity(0.12), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Добавить способ связи")
                        .popover(isPresented: channelPopoverBinding(for: .header), arrowEdge: .bottom) {
                            channelPopover
                        }
                    }
                }

                Spacer(minLength: 8)

                Button("Сохранить") {
                    persistContactChanges()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private func channelChip(_ channel: ContactChannel) -> some View {
        if let meta = store.channelRegistry.meta(for: channel.typeCode) {
            let strategy = store.channelRegistry.strategy(for: channel.typeCode)
            let url = strategy.openURL(for: channel, meta: meta)
            let fallbackURL = strategy.fallbackOpenURL(for: channel, meta: meta)
            Group {
                if let url {
                    Button {
                        openChannelURL(primary: url, fallback: fallbackURL)
                    } label: {
                        channelLabel(icon: meta.icon, title: strategy.displayTitle(for: channel, meta: meta), isPrimary: channel.isPrimary)
                    }
                    .buttonStyle(.plain)
                    .help(url.absoluteString)
                } else {
                    channelLabel(icon: meta.icon, title: strategy.displayTitle(for: channel, meta: meta), isPrimary: channel.isPrimary)
                        .help(strategy.copyValue(for: channel, meta: meta))
                }
            }
            .contextMenu {
                ForEach(strategy.commands(for: channel, meta: meta)) { command in
                    if command.id != "open" || url != nil {
                        Button(role: command.isDestructive ? .destructive : nil) {
                            perform(command.id, for: channel, strategy: strategy, meta: meta)
                        } label: {
                            Label(command.title, systemImage: command.symbolName)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    func channelDetailRow(_ channel: ContactChannel) -> some View {
        if let meta = store.channelRegistry.meta(for: channel.typeCode) {
            let strategy = store.channelRegistry.strategy(for: channel.typeCode)
            let url = strategy.openURL(for: channel, meta: meta)
            let fallbackURL = strategy.fallbackOpenURL(for: channel, meta: meta)
            let valueText = channelDetailValue(for: channel, strategy: strategy, meta: meta)
            HStack(spacing: 6) {
                if let url {
                    Button {
                        openChannelURL(primary: url, fallback: fallbackURL)
                    } label: {
                        channelLabel(icon: meta.icon, title: valueText, isPrimary: channel.isPrimary)
                    }
                    .buttonStyle(.plain)
                    .help(url.absoluteString)
                } else {
                    channelLabel(icon: meta.icon, title: valueText, isPrimary: channel.isPrimary)
                        .help(strategy.copyValue(for: channel, meta: meta))
                }
                Text(meta.title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .contextMenu {
                ForEach(strategy.commands(for: channel, meta: meta)) { command in
                    if command.id != "open" || url != nil {
                        Button(role: command.isDestructive ? .destructive : nil) {
                            perform(command.id, for: channel, strategy: strategy, meta: meta)
                        } label: {
                            Label(command.title, systemImage: command.symbolName)
                        }
                    }
                }
            }
        }
    }

    private func channelDetailValue(
        for channel: ContactChannel,
        strategy: any ContactChannelStrategy,
        meta: ContactChannelType
    ) -> String {
        switch channel.typeCode {
        case "phone", "whatsapp", "viber":
            return ChannelValidation.formattedPhoneLike(channel.value)
        case "telegram", "instagram", "threads", "tiktok", "linkedin":
            return channel.value.hasPrefix("@") ? channel.value : "@\(channel.value)"
        default:
            return strategy.copyValue(for: channel, meta: meta)
        }
    }

    func channelPopoverBinding(for anchor: ChannelPopoverAnchor) -> Binding<Bool> {
        Binding(
            get: { activeChannelPopover == anchor },
            set: { isPresented in
                if isPresented {
                    activeChannelPopover = anchor
                } else if activeChannelPopover == anchor {
                    activeChannelPopover = nil
                    resetChannelPopoverDraft()
                }
            }
        )
    }

    func resetChannelPopoverDraft() {
        channelInput = ""
        channelError = nil
        editingChannelID = nil
        editingChannelTypeCode = nil
    }

    @ViewBuilder
    private func derivedChannelChip(_ derived: DerivedChannelChip) -> some View {
        if let meta = store.channelRegistry.meta(for: derived.typeCode) {
            let channel = ContactChannel(contactId: contactId, typeCode: derived.typeCode, value: derived.value)
            let strategy = store.channelRegistry.strategy(for: derived.typeCode)
            if let url = strategy.openURL(for: channel, meta: meta) {
                let fallbackURL = strategy.fallbackOpenURL(for: channel, meta: meta)
                let copyURL = fallbackURL ?? url
                Button {
                    openChannelURL(primary: url, fallback: fallbackURL)
                } label: {
                    channelLabel(icon: meta.icon, title: derived.title)
                }
                .buttonStyle(.plain)
                .help(url.absoluteString)
                .contextMenu {
                    Button("Открыть") { openChannelURL(primary: url, fallback: fallbackURL) }
                    Button("Копировать ссылку") { copyToPasteboard(copyURL.absoluteString) }
                    Divider()
                    Button {
                        store.promoteChannelToPrimary(contactId: contactId, typeCode: derived.typeCode, value: derived.value)
                    } label: {
                        Label("Сделать основным", systemImage: "star")
                    }
                }
            }
        }
    }

    private func channelLabel(icon: String, title: String, isPrimary: Bool = false) -> some View {
        HStack(spacing: 4) {
            if icon.hasPrefix("monogram:") {
                Text(String(icon.dropFirst("monogram:".count)))
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 16, height: 16)
                    .background(Color.accentColor.opacity(0.14), in: Circle())
            } else {
                Image(systemName: icon.isEmpty ? "link" : icon)
                    .font(.caption2)
            }
            Text(title)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
            if isPrimary {
                Image(systemName: "star.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Color.accentColor.opacity(0.12), in: Capsule())
    }

    private var channelDetection: ChannelRegistryDetection {
        if let editingChannelTypeCode, let meta = store.channelRegistry.meta(for: editingChannelTypeCode) {
            switch store.channelRegistry.strategy(for: editingChannelTypeCode)
                .parseAndNormalize(channelInput, meta: meta) {
            case .success(let input): return .channel(input)
            case .failure(let error): return .error(error.localizedDescription)
            }
        }
        return store.channelRegistry.evaluate(channelInput)
    }

    var channelPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Телефон, почта, соцсеть или ссылка…", text: $channelInput)
                .textFieldStyle(.roundedBorder)
                .frame(width: 330)
                .focused($isChannelInputFocused)
                .onAppear { isChannelInputFocused = true }
                .onSubmit(saveDetectedChannel)
            switch channelDetection {
            case .channel(let input):
                let formattedValue = ["phone", "whatsapp", "viber"].contains(input.typeCode)
                    ? "+\(input.value)"
                    : input.value
                Text("\(store.channelRegistry.meta(for: input.typeCode)?.title ?? input.typeCode): \(formattedValue)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let channelError {
                    Text(channelError).font(.caption).foregroundStyle(.red)
                }
                HStack {
                    Spacer()
                    Button("Сохранить", action: saveDetectedChannel)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            case .ambiguous(let codes):
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92))], alignment: .leading, spacing: 6) {
                    ForEach(codes, id: \.self) { code in
                        Button(store.channelRegistry.meta(for: code)?.title ?? code) {
                            saveManualChannel(typeCode: code)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            case .error(let message):
                if !channelInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(channelError ?? message).font(.caption).foregroundStyle(.red)
                }
            }
        }
        .padding(12)
    }

    private func saveDetectedChannel() {
        guard case .channel(let input) = channelDetection else { return }
        let saved = editingChannelID.map {
            store.updateChannel(id: $0, input: input, contactId: contactId)
        } ?? store.addChannel(input, to: contactId)
        if saved {
            resetChannelPopoverDraft()
            activeChannelPopover = nil
        } else {
            channelError = store.lastErrorMessage ?? "Не удалось сохранить способ связи."
        }
    }

    private func saveManualChannel(typeCode: String) {
        guard let meta = store.channelRegistry.meta(for: typeCode) else { return }
        switch store.channelRegistry.strategy(for: typeCode).parseManualHandle(channelInput, meta: meta) {
        case .success(let input):
            let saved = editingChannelID.map {
                store.updateChannel(id: $0, input: input, contactId: contactId)
            } ?? store.addChannel(input, to: contactId)
            if saved {
                resetChannelPopoverDraft()
                activeChannelPopover = nil
            } else {
                channelError = store.lastErrorMessage ?? "Не удалось сохранить способ связи."
            }
        case .failure(let error):
            channelError = error.localizedDescription
        }
    }

    private func perform(
        _ action: String,
        for channel: ContactChannel,
        strategy: any ContactChannelStrategy,
        meta: ContactChannelType
    ) {
        switch action {
        case "open":
            if let url = strategy.openURL(for: channel, meta: meta) {
                openChannelURL(primary: url, fallback: strategy.fallbackOpenURL(for: channel, meta: meta))
            }
        case "copyValue":
            copyToPasteboard(strategy.copyValue(for: channel, meta: meta))
        case "copyURL":
            if let url = strategy.fallbackOpenURL(for: channel, meta: meta) ?? strategy.openURL(for: channel, meta: meta) {
                copyToPasteboard(url.absoluteString)
            }
        case "edit":
            channelInput = channel.value
            channelError = nil
            editingChannelID = channel.id
            editingChannelTypeCode = channel.typeCode
            activeChannelPopover = .header
        case "setPrimary":
            if let channelId = channel.id {
                store.setPrimaryChannel(channelId: channelId, contactId: channel.contactId)
            }
        case "delete":
            store.deleteChannel(channel)
        default:
            break
        }
    }

    private func openChannelURL(primary: URL, fallback: URL?) {
        if NSWorkspace.shared.urlForApplication(toOpen: primary) != nil {
            NSWorkspace.shared.open(primary)
        } else if let fallback {
            NSWorkspace.shared.open(fallback)
        } else {
            NSWorkspace.shared.open(primary)
        }
    }

    private func copyToPasteboard(_ value: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
    }
}
