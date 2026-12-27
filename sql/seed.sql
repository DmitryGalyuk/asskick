-- Idempotent enum lookup seed data for AssKick.
-- Lookup rows only; no user data and no starter smart lists.
-- Uses ON CONFLICT(code) DO NOTHING to preserve local customizations.

-- 1. relationship_levels
INSERT INTO relationship_levels (code, title, sort_order, is_active) VALUES
    ('unknown', 'Не знакомы', 0, 1),
    ('acquaintance', 'Шапочно', 1, 1),
    ('good_contact', 'Хороший контакт', 2, 1),
    ('close', 'Близкий', 3, 1)
ON CONFLICT(code) DO NOTHING;

-- 2. contact_stages
INSERT INTO contact_stages (code, title, sort_order, is_active) VALUES
    ('declined', 'Отказ', 0, 1),
    ('new', 'Новый', 1, 1),
    ('warming', 'Прогрев', 2, 1),
    ('need_found', 'Потребность', 3, 1),
    ('pitched', 'Предложение', 4, 1),
    ('client', 'Клиент', 5, 1),
    ('partner', 'Партнёр', 6, 1)
ON CONFLICT(code) DO NOTHING;

-- 3. interest_statuses
INSERT INTO interest_statuses (code, title, sort_order, is_active) VALUES
    ('none', 'Неизвестно', 0, 1),
    ('yes', 'Да', 1, 1),
    ('no', 'Нет', 2, 1)
ON CONFLICT(code) DO NOTHING;

-- 4. merge_suggestion_statuses
INSERT INTO merge_suggestion_statuses (code, title, sort_order, is_active) VALUES
    ('pending', 'На проверке', 0, 1),
    ('merged', 'Объединено', 1, 1),
    ('dismissed', 'Отклонено', 2, 1)
ON CONFLICT(code) DO NOTHING;

-- 5. event_types
INSERT INTO event_types (code, title, sort_order, is_active) VALUES
    ('webinar_meeting', 'Вебинар / Встреча', 0, 1),
    ('marathon', 'Марафон', 1, 1)
ON CONFLICT(code) DO NOTHING;

-- 6. event_formats
INSERT INTO event_formats (code, title, sort_order, is_active) VALUES
    ('online', 'Онлайн', 0, 1),
    ('offline', 'Оффлайн', 1, 1)
ON CONFLICT(code) DO NOTHING;

-- 7. participant_statuses
INSERT INTO participant_statuses (code, title, sort_order, is_active) VALUES
    ('candidate', 'Кандидат', 0, 1),
    ('invited', 'Приглашён', 1, 1),
    ('confirmed', 'Идёт', 2, 1),
    ('attended', 'Был', 3, 1),
    ('declined', 'Отказ', 4, 1)
ON CONFLICT(code) DO NOTHING;

-- 8. interaction_sources
INSERT INTO interaction_sources (code, title, sort_order, is_active) VALUES
    ('telegram', 'Telegram', 0, 1),
    ('whatsapp', 'WhatsApp', 1, 1),
    ('instagram', 'Instagram', 2, 1),
    ('facebook', 'Facebook', 3, 1),
    ('linkedin', 'LinkedIn', 4, 1),
    ('manual', 'Вручную', 5, 1),
    ('apple_notes', 'Apple Notes', 6, 1),
    ('excel', 'Excel', 7, 1),
    ('cc_api', 'Coral Club', 8, 1)
ON CONFLICT(code) DO NOTHING;

-- 9. interaction_types
INSERT INTO interaction_types (code, title, sort_order, is_active) VALUES
    ('message_in', 'Входящее', 0, 1),
    ('message_out', 'Исходящее', 1, 1),
    ('meeting', 'Встреча', 2, 1),
    ('note', 'Заметка', 3, 1)
ON CONFLICT(code) DO NOTHING;
