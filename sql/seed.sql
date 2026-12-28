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

-- 10. contact_channel_types
INSERT INTO contact_channel_types (code, title, icon, url_template, match_regex, sort_order, is_active) VALUES
    ('phone', 'Телефон', 'phone', 'tel:+{value}', NULL, 10, 1),
    ('email', 'Почта', 'envelope', 'mailto:{value}', '^[^@\s]+@[^@\s]+\.[^\s]+$', 20, 1),
    ('telegram', 'Telegram', 'paperplane', 'https://t.me/{value}', '(?:^|/)(?:t\\.me|telegram\\.me)/', 30, 1),
    ('whatsapp', 'WhatsApp', 'message', 'https://wa.me/{value}', '(?:wa\\.me|api\\.whatsapp\\.com)', 40, 1),
    ('viber', 'Viber', 'message', 'viber://chat/?number=%2B{value}', '^viber://', 50, 1),
    ('instagram', 'Instagram', 'camera', 'https://www.instagram.com/{value}/', 'instagram\\.com/', 60, 1),
    ('threads', 'Threads', 'at', 'https://www.threads.net/@{value}', 'threads\\.(?:net|com)/', 70, 1),
    ('youtube', 'YouTube', 'play.rectangle', '{value}', '(?:youtube\\.com|youtu\\.be)/', 80, 1),
    ('tiktok', 'TikTok', 'monogram:TT', 'https://www.tiktok.com/@{value}', 'tiktok\\.com/', 90, 1),
    ('linkedin', 'LinkedIn', 'monogram:in', 'https://www.linkedin.com/in/{value}/', 'linkedin\\.com/in/', 100, 1),
    ('facebook', 'Facebook', 'monogram:f', 'https://www.facebook.com/{value}', '(?:facebook\\.com|fb\\.com)/', 110, 1),
    ('link', 'Ссылка', 'link', '{value}', NULL, 999, 1)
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
