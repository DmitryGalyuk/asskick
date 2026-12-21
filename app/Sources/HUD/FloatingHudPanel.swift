import AppKit
import Observation
import ScreenCaptureKit
import SwiftUI
import Vision

struct HudHandles: Equatable {
    var linkedin: String?
    var instagram: String?
    var telegram: String?
    var phone: String?
}

struct HudInteractionDraft: Identifiable {
    let id = UUID()
    var date: String
    var type: InteractionType
    var summary: String
    var isSelected: Bool = true
}

@MainActor
@Observable
final class FloatingHudController: NSObject, NSWindowDelegate {
    static let shared = FloatingHudController()

    private var panel: NSPanel?
    private(set) var isVisible = false

    func toggle(store: CRMStore) {
        if let panel {
            if panel.isVisible {
                panel.close()
                isVisible = false
            } else {
                panel.makeKeyAndOrderFront(nil)
                isVisible = true
            }
            return
        }

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 580),
            styleMask: [.titled, .closable, .resizable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = "Быстрый захват"
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 540, height: 440)
        panel.setContentSize(NSSize(width: 680, height: 580))
        panel.setFrameAutosaveName("AssKickQuickCaptureHUD")
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: FloatingHudView(store: store, controller: self))
        self.panel = panel
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        isVisible = true
    }

    func windowWillClose(_ notification: Notification) {
        isVisible = false
    }

    func panelForCapture() -> NSPanel? {
        panel
    }
}

@MainActor
@Observable
final class HudCaptureModel {
    enum CaptureMode: String, CaseIterable {
        case single = "Разовый кадр"
        case series = "Серия со скроллом"
    }

    let store: CRMStore
    var mode: CaptureMode = .single
    var quickType: InteractionType = .messageOut
    var capturedTexts: [String] = []
    var frameCount = 0
    var statusText = ""
    var source: InteractionSource = .manual
    var contactName = ""
    var dossierFacts = ""
    var interactions: [HudInteractionDraft] = []
    var handles = HudHandles()
    var selectedContactId: Int64?
    var isCreatingNewContact = false
    var suggestedStage: ContactStage?

    private var scrollMonitor: Any?

    init(store: CRMStore) {
        self.store = store
    }

    var matchingContacts: [ContactListItem] {
        let query = contactName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return store.allContacts.filter { $0.matches(searchText: query) }.prefix(8).map { $0 }
    }

    func select(_ contact: ContactListItem) {
        isCreatingNewContact = false
        selectedContactId = contact.id
        contactName = contact.displayName
    }

    func setMode(_ mode: CaptureMode) {
        self.mode = mode
        scrollMonitor.map { monitor in
            NSEvent.removeMonitor(monitor)
            return ()
        }
        scrollMonitor = nil
        if mode == .series {
            scrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                let ended = event.momentumPhase == .ended || event.phase == .ended
                if ended {
                    Task { @MainActor [weak self] in
                        await self?.captureFrame(autoParse: false)
                    }
                }
            }
        }
    }

    func resetSeries() {
        capturedTexts.removeAll()
        frameCount = 0
        interactions.removeAll()
        statusText = ""
    }

    func captureFrame(autoParse: Bool = true) async {
        guard CGPreflightScreenCaptureAccess() else {
            statusText = "Нужен доступ к записи экрана"
            _ = CGRequestScreenCaptureAccess()
            return
        }

        guard let target = await findTargetWindow() else {
            statusText = "Окно над прицелом не найдено"
            return
        }

        source = sourceFor(target)
        do {
            let filter = SCContentFilter(desktopIndependentWindow: target)
            let image = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<CGImage, Error>) in
                SCScreenshotManager.captureImage(
                    contentFilter: filter,
                    configuration: SCStreamConfiguration(),
                    completionHandler: { image, error in
                        if let image {
                            continuation.resume(returning: image)
                        } else {
                            continuation.resume(throwing: error ?? NSError(
                                domain: "AssKickHUD",
                                code: -1,
                                userInfo: [NSLocalizedDescriptionKey: "Экран не удалось снять"]
                            ))
                        }
                    }
                )
            }
            let text = try await recognizeText(in: image)
            capturedTexts.append(text)
            frameCount = capturedTexts.count
            statusText = "Кадр \(frameCount) распознан"
            if mode == .single && autoParse {
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    statusText = "На кадре не найден текст"
                } else {
                    await parseThroughFM()
                    if interactions.isEmpty {
                        let formatter = DateFormatter()
                        formatter.calendar = Calendar(identifier: .gregorian)
                        formatter.locale = Locale(identifier: "en_US_POSIX")
                        formatter.timeZone = TimeZone.current
                        formatter.dateFormat = "yyyy-MM-dd"
                        interactions = [HudInteractionDraft(
                            date: formatter.string(from: Date()),
                            type: quickType,
                            summary: text
                        )]
                    }
                }
            }
        } catch {
            statusText = "Ошибка захвата: \(error.localizedDescription)"
        }
    }

    func parseThroughFM() async {
        guard !capturedTexts.isEmpty else {
            statusText = "Нет распознанного текста"
            return
        }

        statusText = "Разбор через fm..."
        let combined = capturedTexts.enumerated().map { index, text in
            "Кадр \(index + 1):\n\(text)"
        }.joined(separator: "\n\n")

        let isoFormatter = DateFormatter()
        isoFormatter.dateFormat = "yyyy-MM-dd"
        isoFormatter.locale = Locale(identifier: "en_US_POSIX")
        isoFormatter.timeZone = TimeZone.current
        let date = isoFormatter.string(from: Date())

        let instructions = """
        Верни строго валидный JSON без Markdown. Сегодня \(date).
        Целевое приложение/source: \(source.rawValue). Владельцы CRM: Дмитрий Галюк, Dmitry Galyuk.
        Схема: {"contact_name":"...","handles":{"linkedin":null,"instagram":null,"telegram":null,"phone":null},"dossier_facts":"...","suggested_stage":"warm|need|offered|thinking|pause|dnd|null","interactions":[{"date":"YYYY-MM-DD","type":"message_out|message_in|meeting|note","summary":"..."}]}.
        Склеивай дубли на стыках кадров. Один непрерывный диалог объединяй в эпизод, но разделяй при паузе 2–3 дня или смене темы.
        Переводи Вчера, Среда и относительные даты в точную дату YYYY-MM-DD.
        """

        do {
            let output = try await runFM(prompt: combined, instructions: instructions)
            guard let data = extractJSON(output).data(using: .utf8),
                  let parsed = try? JSONDecoder().decode(FMParseResult.self, from: data) else {
                statusText = "fm вернул невалидный JSON"
                return
            }
            applyParsedResult(parsed)
            statusText = "Разбор завершён"
        } catch {
            statusText = "fm недоступен: \(error.localizedDescription)"
        }
    }

    private func applyParsedResult(_ result: FMParseResult) {
        if let name = Normalization.nilIfBlank(result.contactName) {
            contactName = name
        }
        if let facts = Normalization.nilIfBlank(result.dossierFacts) {
            dossierFacts = facts
        }
        handles = HudHandles(
            linkedin: Normalization.nilIfBlank(result.handles.linkedin),
            instagram: Normalization.nilIfBlank(result.handles.instagram),
            telegram: Normalization.nilIfBlank(result.handles.telegram),
            phone: Normalization.nilIfBlank(result.handles.phone)
        )
        suggestedStage = mapSuggestedStage(result.suggestedStage)
        interactions = result.interactions.map { item in
            HudInteractionDraft(
                date: item.date,
                type: InteractionType(rawValue: item.type) ?? .note,
                summary: item.summary
            )
        }
    }

    private func mapSuggestedStage(_ value: String?) -> ContactStage? {
        switch value {
        case "warm": return .warming
        case "need": return .needFound
        case "offered": return .pitched
        case "thinking": return .thinking
        case "pause": return .paused
        default: return nil
        }
    }

    func save() {
        do {
            try store.saveQuickCapture(
                contactId: isCreatingNewContact ? nil : selectedContactId,
                newName: isCreatingNewContact ? Normalization.nilIfBlank(contactName) : nil,
                handles: handles,
                dossierFacts: dossierFacts,
                suggestedStage: suggestedStage,
                interactions: interactions,
                source: source.rawValue
            )
            capturedTexts.removeAll()
            frameCount = 0
            interactions.removeAll()
            dossierFacts = ""
            statusText = "Сохранено"
        } catch {
            statusText = "Ошибка сохранения: \(error.localizedDescription)"
        }
    }

    private func runFM(prompt: String, instructions: String) async throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/fm")
        process.arguments = ["respond", "--no-stream", "--instructions", instructions]
        let input = Pipe()
        let output = Pipe()
        let errorPipe = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errorPipe
        try process.run()
        input.fileHandleForWriting.write(prompt.data(using: .utf8)!)
        try input.fileHandleForWriting.close()
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                process.waitUntilExit()
                let data = output.fileHandleForReading.readDataToEndOfFile()
                let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
                if process.terminationStatus == 0 {
                    continuation.resume(returning: String(data: data, encoding: .utf8) ?? "")
                } else {
                    let message = String(data: errorData, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(throwing: NSError(
                        domain: "AssKickFM",
                        code: Int(process.terminationStatus),
                        userInfo: [NSLocalizedDescriptionKey: message?.isEmpty == false ? message! : "fm завершился с ошибкой"]
                    ))
                }
            }
        }
    }

    private func extractJSON(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("```") {
            let lines = trimmed.components(separatedBy: .newlines)
            let inner = lines.dropFirst().dropLast().joined(separator: "\n")
            return inner
        }
        if let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}") {
            return String(trimmed[start...end])
        }
        return trimmed
    }

    private func recognizeText(in image: CGImage) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["ru-RU", "en-US", "pl-PL"]
            request.usesLanguageCorrection = true
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            do {
                try handler.perform([request])
                let observations = (request.results ?? [])
                    .sorted { lhs, rhs in
                        lhs.boundingBox.maxY > rhs.boundingBox.maxY
                    }
                var lines: [String] = []
                for observation in observations {
                    guard let candidate = observation.topCandidates(1).first else { continue }
                    let x = (observation.boundingBox.minX * 100).rounded() / 100
                    lines.append(String(format: "[x=%.2f] %@", x, candidate.string))
                }
                continuation.resume(returning: lines.joined(separator: "\n"))
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    private func findTargetWindow() async -> SCWindow? {
        guard let panel = FloatingHudController.shared.panelForCapture() else { return nil }
        guard let windowInfo = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        let cocoaFrame = panel.frame
        var quartzY = NSScreen.main?.frame.height ?? 0
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: cocoaFrame.midX, y: cocoaFrame.midY) ) }) {
            quartzY = screen.frame.height - (cocoaFrame.maxY - screen.frame.minY) - 12
        } else {
            quartzY -= cocoaFrame.maxY
            quartzY -= 12
        }
        let targetPoint = CGPoint(x: cocoaFrame.midX, y: quartzY)

        var windowNumber: Int?
        for info in windowInfo {
            guard let number = info[kCGWindowNumber as String] as? Int,
                  number != panel.windowNumber,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let x = bounds["X"] as? CGFloat,
                  let y = bounds["Y"] as? CGFloat,
                  let width = bounds["Width"] as? CGFloat,
                  let height = bounds["Height"] as? CGFloat else { continue }
            if CGRect(x: x, y: y, width: width, height: height).contains(targetPoint) {
                windowNumber = number
                break
            }
        }
        guard let windowNumber else { return nil }
        let content = try? await SCShareableContent.current
        return content?.windows.first { $0.windowID == CGWindowID(windowNumber) }
    }

    private func sourceFor(_ window: SCWindow) -> InteractionSource {
        let bundle = window.owningApplication?.bundleIdentifier.lowercased() ?? ""
        if bundle.contains("notes") { return .appleNotes }
        if bundle.contains("telegram") { return .telegram }
        if bundle.contains("whatsapp") { return .whatsapp }
        if bundle.contains("instagram") { return .instagram }
        if bundle.contains("safari") || bundle.contains("chrome") || bundle.contains("firefox") ||
            bundle.contains("chromium") || bundle.contains("arc") || bundle.contains("edge") {
            return .linkedin
        }
        return .manual
    }
}

private struct FMParseResult: Decodable {
    struct Handles: Decodable {
        var linkedin: String?
        var instagram: String?
        var telegram: String?
        var phone: String?
    }
    struct Interaction: Decodable {
        var date: String
        var type: String
        var summary: String
    }
    var contactName: String?
    var handles: Handles
    var dossierFacts: String?
    var suggestedStage: String?
    var interactions: [Interaction]

    enum CodingKeys: String, CodingKey {
        case contactName = "contact_name"
        case handles
        case dossierFacts = "dossier_facts"
        case suggestedStage = "suggested_stage"
        case interactions
    }
}

struct FloatingHudView: View {
    let store: CRMStore
    @Bindable var controller: FloatingHudController
    @State private var model: HudCaptureModel

    init(store: CRMStore, controller: FloatingHudController) {
        self.store = store
        self.controller = controller
        _model = State(initialValue: HudCaptureModel(store: store))
    }

    private var matchingContactButtons: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(model.matchingContacts) { contact in
                    contactButton(contact)
                }
            }
        }
    }

    private func contactButton(_ contact: ContactListItem) -> some View {
        return Button(contact.displayName) {
            model.select(contact)
        }
        .buttonStyle(.bordered)
    }

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 10) {
                Spacer().frame(height: 10)
                Picker("Режим", selection: Binding(
                    get: { model.mode },
                    set: { model.setMode($0) }
                )) {
                    ForEach(HudCaptureModel.CaptureMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                HStack {
                    Text(model.source.localizedTitle)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if model.mode == .single {
                        HStack {
                            Button("Исходящее") { model.quickType = .messageOut }
                            Button("Входящее") { model.quickType = .messageIn }
                            Button("Встреча") { model.quickType = .meeting }
                            Button("Заметка") { model.quickType = .note }
                        }
                        .buttonStyle(.bordered)
                    } else {
                        Text("Кадров: \(model.frameCount)")
                        Button("Сбросить серию") { model.resetSeries() }
                    }
                }

                HStack {
                    TextField("Имя контакта", text: $model.contactName)
                    Toggle("Создать новый", isOn: $model.isCreatingNewContact)
                }
                if !model.matchingContacts.isEmpty {
                    matchingContactButtons
                }

                TextField("Краткие факты досье", text: $model.dossierFacts)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(model.interactions.indices, id: \.self) { index in
                            HStack(alignment: .top) {
                                Toggle("", isOn: $model.interactions[index].isSelected)
                                    .labelsHidden()
                                TextField("Дата", text: $model.interactions[index].date)
                                    .frame(width: 100)
                                Picker("", selection: $model.interactions[index].type) {
                                    ForEach(InteractionType.allCases, id: \.self) { type in
                                        Text(type.localizedTitle).tag(type)
                                    }
                                }
                                .frame(width: 150)
                                TextField("Содержание", text: $model.interactions[index].summary)
                            }
                        }
                    }
                }
                .frame(maxHeight: .infinity)

                HStack {
                    Button("Снять кадр") {
                        Task { await model.captureFrame() }
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Разобрать через fm") {
                        Task { await model.parseThroughFM() }
                    }
                    Spacer()
                    Text(model.statusText)
                        .foregroundStyle(.secondary)
                    Button("Сохранить") { model.save() }
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(12)

            Image(systemName: "chevron.up")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
                .padding(4)
                .background(Color.accentColor, in: Capsule())
                .offset(y: -7)
        }
    }
}
