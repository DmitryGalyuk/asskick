import AppKit
import Foundation

/// Generates RFC 5545 `.ics` calendar events for reminders and opens them in Apple Calendar.
enum CalendarExportService {
    /// Default event duration when exporting a reminder (30 minutes).
    static let defaultDurationSeconds: TimeInterval = 30 * 60

    /// Generates RFC 5545 iCalendar content for a reminder and associated contact.
    static func makeICSContent(
        reminder: Reminder,
        contact: Contact,
        channels: [ContactChannel] = [],
        channelTitles: [String: String] = [:],
        timeZone: TimeZone = .current,
        now: Date = Date()
    ) -> String {
        let startDate = Date(timeIntervalSince1970: TimeInterval(reminder.dueAt))
        let endDate = startDate.addingTimeInterval(defaultDurationSeconds)
        let reminderIdentifier = reminder.id.map(String.init) ?? UUID().uuidString

        let summary = "\(reminder.title) — \(contact.fullName)"

        var descriptionLines: [String] = []
        descriptionLines.append("Контакт: \(contact.fullName)")
        if let defaultChannel = channels.sorted(by: {
            if $0.isPrimary != $1.isPrimary { return $0.isPrimary }
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            return ($0.id ?? 0) < ($1.id ?? 0)
        }).first {
            let value: String
            if ["phone", "whatsapp", "viber"].contains(defaultChannel.typeCode) {
                value = ChannelValidation.formattedPhoneLike(defaultChannel.value)
            } else {
                value = defaultChannel.value
            }
            let title = channelTitles[defaultChannel.typeCode] ?? defaultChannel.typeCode
            descriptionLines.append("Способ связи: \(title) — \(value)")
        }
        if let city = Normalization.nilIfBlank(contact.city) {
            let location = [contact.countryCode, city].compactMap { Normalization.nilIfBlank($0) }.joined(separator: ", ")
            descriptionLines.append("Локация: \(location)")
        }
        if let dossier = Normalization.nilIfBlank(contact.dossierSummary) {
            descriptionLines.append("Досье: \(dossier)")
        }
        let descriptionText = descriptionLines.joined(separator: "\n")

        let utcFormatter = DateFormatter()
        utcFormatter.locale = Locale(identifier: "en_US_POSIX")
        utcFormatter.timeZone = TimeZone(secondsFromGMT: 0)
        utcFormatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"

        let localFormatter = DateFormatter()
        localFormatter.locale = Locale(identifier: "en_US_POSIX")
        localFormatter.timeZone = timeZone
        localFormatter.dateFormat = "yyyyMMdd'T'HHmmss"

        let dtStamp = utcFormatter.string(from: now)
        let dtStart = localFormatter.string(from: startDate)
        let dtEnd = localFormatter.string(from: endDate)
        let tzid = timeZone.identifier

        let lines = [
            "BEGIN:VCALENDAR",
            "VERSION:2.0",
            "PRODID:-//AssKick//Personal CRM//RU",
            "CALSCALE:GREGORIAN",
            "METHOD:PUBLISH",
            "BEGIN:VEVENT",
            "UID:asskick-reminder-\(reminderIdentifier)@asskick.local",
            "DTSTAMP:\(dtStamp)",
            "DTSTART;TZID=\(tzid):\(dtStart)",
            "DTEND;TZID=\(tzid):\(dtEnd)",
            "SUMMARY:\(escapeICSText(summary))",
            "DESCRIPTION:\(escapeICSText(descriptionText))",
            "BEGIN:VALARM",
            "ACTION:DISPLAY",
            "DESCRIPTION:\(escapeICSText(summary))",
            "TRIGGER:-PT15M",
            "END:VALARM",
            "END:VEVENT",
            "END:VCALENDAR",
            ""
        ]

        return lines.joined(separator: "\r\n")
    }

    /// Writes `/tmp/asskick_reminder_<id>.ics` (or into `directory`) and optionally opens it in Apple Calendar.
    @discardableResult
    static func exportReminder(
        _ reminder: Reminder,
        contact: Contact,
        channels: [ContactChannel] = [],
        channelTitles: [String: String] = [:],
        directory: URL = URL(fileURLWithPath: "/tmp", isDirectory: true),
        openInCalendar: Bool = true
    ) throws -> URL {
        let idPart = reminder.id.map(String.init) ?? UUID().uuidString
        let fileURL = directory.appendingPathComponent("asskick_reminder_\(idPart).ics")
        let content = makeICSContent(
            reminder: reminder,
            contact: contact,
            channels: channels,
            channelTitles: channelTitles
        )
        try content.write(to: fileURL, atomically: true, encoding: .utf8)

        if openInCalendar {
            NSWorkspace.shared.open(fileURL)
        }
        return fileURL
    }

    private static func escapeICSText(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
    }
}
