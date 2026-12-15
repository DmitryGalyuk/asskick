import Foundation
import GRDB

/// Depth of relationship with a contact.
enum RelationshipLevel: String, Codable, CaseIterable, Hashable, DatabaseValueConvertible {
    case unknown
    case acquaintance
    case goodContact = "good_contact"
    case close

    var localizedTitle: String {
        switch self {
        case .unknown: return "Не знакомы"
        case .acquaintance: return "Шапочно"
        case .goodContact: return "Хороший контакт"
        case .close: return "Близкий"
        }
    }
}

/// Sales / communication funnel stage for a contact.
enum ContactStage: String, Codable, CaseIterable, Hashable, DatabaseValueConvertible {
    case new
    case warming
    case needFound = "need_found"
    case pitched
    case thinking
    case client
    case partner
    case paused

    var localizedTitle: String {
        switch self {
        case .new: return "Новый"
        case .warming: return "Прогрев"
        case .needFound: return "Потребность"
        case .pitched: return "Предложение"
        case .thinking: return "Думает"
        case .client: return "Клиент"
        case .partner: return "Партнёр"
        case .paused: return "Пауза"
        }
    }
}

/// Interest toggle for product or business direction.
enum InterestStatus: String, Codable, CaseIterable, Hashable, DatabaseValueConvertible {
    case none
    case yes
    case no

    var localizedTitle: String {
        switch self {
        case .none: return "Неизвестно"
        case .yes: return "Да"
        case .no: return "Нет"
        }
    }
}

/// Reaction to a pitched offer.
enum OfferReaction: String, Codable, CaseIterable, Hashable, DatabaseValueConvertible {
    case positive
    case neutral
    case objection
    case noReply = "no_reply"

    var localizedTitle: String {
        switch self {
        case .positive: return "Позитив"
        case .neutral: return "Нейтрально"
        case .objection: return "Возражение"
        case .noReply: return "Нет ответа"
        }
    }
}

/// Event category.
enum EventType: String, Codable, CaseIterable, Hashable, DatabaseValueConvertible {
    case webinarMeeting = "webinar_meeting"
    case marathon

    var localizedTitle: String {
        switch self {
        case .webinarMeeting: return "Вебинар / Встреча"
        case .marathon: return "Марафон"
        }
    }
}

/// Event delivery format.
enum EventFormat: String, Codable, CaseIterable, Hashable, DatabaseValueConvertible {
    case online
    case offline

    var localizedTitle: String {
        switch self {
        case .online: return "Онлайн"
        case .offline: return "Оффлайн"
        }
    }
}

/// Common participant statuses for events and marathons.
enum ParticipantStatus: String, Codable, CaseIterable, Hashable {
    case candidate
    case invited
    case confirmed
    case attended
    case declined

    var localizedTitle: String {
        switch self {
        case .candidate: return "Кандидат"
        case .invited: return "Приглашён"
        case .confirmed: return "Идёт"
        case .attended: return "Был"
        case .declined: return "Отказ"
        }
    }
}

/// Resolution state of a potential duplicate pair.
enum MergeSuggestionStatus: String, Codable, CaseIterable, Hashable, DatabaseValueConvertible {
    case pending
    case merged
    case dismissed
}

/// Known sources for interactions.
enum InteractionSource: String, Codable, CaseIterable, Hashable {
    case telegram
    case whatsapp
    case instagram
    case facebook
    case manual
    case appleNotes = "apple_notes"
    case excel
    case ccApi = "cc_api"

    var localizedTitle: String {
        switch self {
        case .telegram: return "Telegram"
        case .whatsapp: return "WhatsApp"
        case .instagram: return "Instagram"
        case .facebook: return "Facebook"
        case .manual: return "Вручную"
        case .appleNotes: return "Apple Notes"
        case .excel: return "Excel"
        case .ccApi: return "Coral Club"
        }
    }
}

/// Known types for interactions.
enum InteractionType: String, Codable, CaseIterable, Hashable {
    case messageIn = "message_in"
    case messageOut = "message_out"
    case likeComment = "like_comment"
    case call
    case meeting
    case note
    case orderEvent = "order_event"

    var localizedTitle: String {
        switch self {
        case .messageIn: return "Входящее"
        case .messageOut: return "Исходящее"
        case .likeComment: return "Лайк / Коммент"
        case .call: return "Звонок"
        case .meeting: return "Встреча"
        case .note: return "Заметка"
        case .orderEvent: return "Заказ"
        }
    }
}
