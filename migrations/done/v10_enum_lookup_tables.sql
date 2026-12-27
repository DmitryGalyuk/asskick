-- Standalone migration: v10_enum_lookup_tables
-- Moves all 9 enum domains into lookup tables with FOREIGN KEY ... ON UPDATE CASCADE,
-- creates schema_migrations, copies grdb_migrations history in numeric order,
-- and records 'v10_enum_lookup_tables'.
--
-- Usage:
--   sqlite3 -bail <db_path> < migrations/pending/v10_enum_lookup_tables.sql
--
-- NOTE: PRAGMA foreign_keys = OFF MUST remain outside BEGIN TRANSACTION.

PRAGMA foreign_keys = OFF;

BEGIN TRANSACTION;

-- 1. Temp helper table for fail-closed assertions (aborts sqlite3 -bail and rolls back on ok != 1).
CREATE TEMP TABLE _mig_check (
    name TEXT PRIMARY KEY,
    ok INTEGER NOT NULL CHECK (ok = 1)
);

-- 2. Create schema_migrations metadata table.
CREATE TABLE IF NOT EXISTS schema_migrations (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    identifier TEXT NOT NULL UNIQUE,
    applied_at INTEGER NOT NULL
);

-- 3. Create all 9 enum lookup tables.
CREATE TABLE IF NOT EXISTS relationship_levels (
    code TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    sort_order INTEGER NOT NULL DEFAULT 0,
    is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1))
);

CREATE TABLE IF NOT EXISTS contact_stages (
    code TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    sort_order INTEGER NOT NULL DEFAULT 0,
    is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1))
);

CREATE TABLE IF NOT EXISTS interest_statuses (
    code TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    sort_order INTEGER NOT NULL DEFAULT 0,
    is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1))
);

CREATE TABLE IF NOT EXISTS merge_suggestion_statuses (
    code TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    sort_order INTEGER NOT NULL DEFAULT 0,
    is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1))
);

CREATE TABLE IF NOT EXISTS event_types (
    code TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    sort_order INTEGER NOT NULL DEFAULT 0,
    is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1))
);

CREATE TABLE IF NOT EXISTS event_formats (
    code TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    sort_order INTEGER NOT NULL DEFAULT 0,
    is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1))
);

CREATE TABLE IF NOT EXISTS participant_statuses (
    code TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    sort_order INTEGER NOT NULL DEFAULT 0,
    is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1))
);

CREATE TABLE IF NOT EXISTS interaction_sources (
    code TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    sort_order INTEGER NOT NULL DEFAULT 0,
    is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1))
);

CREATE TABLE IF NOT EXISTS interaction_types (
    code TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    sort_order INTEGER NOT NULL DEFAULT 0,
    is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1))
);

-- 4. Seed all 9 enum lookup tables idempotently (embedded verbatim for self-contained history).
INSERT INTO relationship_levels (code, title, sort_order, is_active) VALUES
    ('unknown', 'Не знакомы', 0, 1),
    ('acquaintance', 'Шапочно', 1, 1),
    ('good_contact', 'Хороший контакт', 2, 1),
    ('close', 'Близкий', 3, 1)
ON CONFLICT(code) DO NOTHING;

INSERT INTO contact_stages (code, title, sort_order, is_active) VALUES
    ('declined', 'Отказ', 0, 1),
    ('new', 'Новый', 1, 1),
    ('warming', 'Прогрев', 2, 1),
    ('need_found', 'Потребность', 3, 1),
    ('pitched', 'Предложение', 4, 1),
    ('client', 'Клиент', 5, 1),
    ('partner', 'Партнёр', 6, 1)
ON CONFLICT(code) DO NOTHING;

INSERT INTO interest_statuses (code, title, sort_order, is_active) VALUES
    ('none', 'Неизвестно', 0, 1),
    ('yes', 'Да', 1, 1),
    ('no', 'Нет', 2, 1)
ON CONFLICT(code) DO NOTHING;

INSERT INTO merge_suggestion_statuses (code, title, sort_order, is_active) VALUES
    ('pending', 'На проверке', 0, 1),
    ('merged', 'Объединено', 1, 1),
    ('dismissed', 'Отклонено', 2, 1)
ON CONFLICT(code) DO NOTHING;

INSERT INTO event_types (code, title, sort_order, is_active) VALUES
    ('webinar_meeting', 'Вебинар / Встреча', 0, 1),
    ('marathon', 'Марафон', 1, 1)
ON CONFLICT(code) DO NOTHING;

INSERT INTO event_formats (code, title, sort_order, is_active) VALUES
    ('online', 'Онлайн', 0, 1),
    ('offline', 'Оффлайн', 1, 1)
ON CONFLICT(code) DO NOTHING;

INSERT INTO participant_statuses (code, title, sort_order, is_active) VALUES
    ('candidate', 'Кандидат', 0, 1),
    ('invited', 'Приглашён', 1, 1),
    ('confirmed', 'Идёт', 2, 1),
    ('attended', 'Был', 3, 1),
    ('declined', 'Отказ', 4, 1)
ON CONFLICT(code) DO NOTHING;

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

INSERT INTO interaction_types (code, title, sort_order, is_active) VALUES
    ('message_in', 'Входящее', 0, 1),
    ('message_out', 'Исходящее', 1, 1),
    ('meeting', 'Встреча', 2, 1),
    ('note', 'Заметка', 3, 1)
ON CONFLICT(code) DO NOTHING;

-- 5. Pre-migration diagnostics: emit any offending enum values across all 10 FK columns.
SELECT 'INVALID_ENUM' AS error, 'contacts.relationship_level' AS target, relationship_level AS value, COUNT(*) AS cnt
FROM contacts WHERE relationship_level NOT IN (SELECT code FROM relationship_levels) GROUP BY relationship_level
UNION ALL
SELECT 'INVALID_ENUM', 'contacts.stage', stage, COUNT(*)
FROM contacts WHERE stage NOT IN (SELECT code FROM contact_stages) GROUP BY stage
UNION ALL
SELECT 'INVALID_ENUM', 'contacts.interest_product', interest_product, COUNT(*)
FROM contacts WHERE interest_product NOT IN (SELECT code FROM interest_statuses) GROUP BY interest_product
UNION ALL
SELECT 'INVALID_ENUM', 'contacts.interest_business', interest_business, COUNT(*)
FROM contacts WHERE interest_business NOT IN (SELECT code FROM interest_statuses) GROUP BY interest_business
UNION ALL
SELECT 'INVALID_ENUM', 'merge_suggestions.status', status, COUNT(*)
FROM merge_suggestions WHERE status NOT IN (SELECT code FROM merge_suggestion_statuses) GROUP BY status
UNION ALL
SELECT 'INVALID_ENUM', 'events.event_type', event_type, COUNT(*)
FROM events WHERE event_type NOT IN (SELECT code FROM event_types) GROUP BY event_type
UNION ALL
SELECT 'INVALID_ENUM', 'events.format', format, COUNT(*)
FROM events WHERE format NOT IN (SELECT code FROM event_formats) GROUP BY format
UNION ALL
SELECT 'INVALID_ENUM', 'event_participants.status', status, COUNT(*)
FROM event_participants WHERE status NOT IN (SELECT code FROM participant_statuses) GROUP BY status
UNION ALL
SELECT 'INVALID_ENUM', 'interactions.source', source, COUNT(*)
FROM interactions WHERE source NOT IN (SELECT code FROM interaction_sources) GROUP BY source
UNION ALL
SELECT 'INVALID_ENUM', 'interactions.type', type, COUNT(*)
FROM interactions WHERE type NOT IN (SELECT code FROM interaction_types) GROUP BY type;

-- Fail closed if any of the 10 FK columns holds a value missing from its lookup table.
INSERT INTO _mig_check (name, ok) VALUES
    ('fk_pre_contacts_relationship_level', NOT EXISTS (SELECT 1 FROM contacts WHERE relationship_level NOT IN (SELECT code FROM relationship_levels))),
    ('fk_pre_contacts_stage',              NOT EXISTS (SELECT 1 FROM contacts WHERE stage NOT IN (SELECT code FROM contact_stages))),
    ('fk_pre_contacts_interest_product',   NOT EXISTS (SELECT 1 FROM contacts WHERE interest_product NOT IN (SELECT code FROM interest_statuses))),
    ('fk_pre_contacts_interest_business',  NOT EXISTS (SELECT 1 FROM contacts WHERE interest_business NOT IN (SELECT code FROM interest_statuses))),
    ('fk_pre_merge_suggestions_status',    NOT EXISTS (SELECT 1 FROM merge_suggestions WHERE status NOT IN (SELECT code FROM merge_suggestion_statuses))),
    ('fk_pre_events_event_type',           NOT EXISTS (SELECT 1 FROM events WHERE event_type NOT IN (SELECT code FROM event_types))),
    ('fk_pre_events_format',               NOT EXISTS (SELECT 1 FROM events WHERE format NOT IN (SELECT code FROM event_formats))),
    ('fk_pre_event_participants_status',   NOT EXISTS (SELECT 1 FROM event_participants WHERE status NOT IN (SELECT code FROM participant_statuses))),
    ('fk_pre_interactions_source',         NOT EXISTS (SELECT 1 FROM interactions WHERE source NOT IN (SELECT code FROM interaction_sources))),
    ('fk_pre_interactions_type',           NOT EXISTS (SELECT 1 FROM interactions WHERE type NOT IN (SELECT code FROM interaction_types)));

-- 6. Snapshot pre-migration row counts and sqlite_sequence values.
CREATE TEMP TABLE _mig_counts (
    table_name TEXT PRIMARY KEY,
    row_count INTEGER NOT NULL
);

INSERT INTO _mig_counts (table_name, row_count) VALUES
    ('contacts',           (SELECT COUNT(*) FROM contacts)),
    ('contact_phones',     (SELECT COUNT(*) FROM contact_phones)),
    ('merge_suggestions',  (SELECT COUNT(*) FROM merge_suggestions)),
    ('interactions',       (SELECT COUNT(*) FROM interactions)),
    ('events',             (SELECT COUNT(*) FROM events)),
    ('event_participants', (SELECT COUNT(*) FROM event_participants)),
    ('reminders',          (SELECT COUNT(*) FROM reminders)),
    ('smart_lists',        (SELECT COUNT(*) FROM smart_lists)),
    ('coral_orders',       (SELECT COUNT(*) FROM coral_orders)),
    ('coral_order_items',  (SELECT COUNT(*) FROM coral_order_items));

CREATE TEMP TABLE _mig_seq (
    name TEXT PRIMARY KEY,
    seq INTEGER NOT NULL
);

INSERT INTO _mig_seq (name, seq)
SELECT name, seq
FROM sqlite_sequence
WHERE name IN ('contacts', 'merge_suggestions', 'events', 'interactions');

-- 7. Rebuild contacts with FK references to enum lookup tables.
CREATE TABLE contacts_new (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    full_name TEXT NOT NULL,

    -- Messenger & Social Handles (auto-normalized via triggers)
    tg_username TEXT,
    tg_id TEXT,
    wa_jid TEXT,
    ig_handle TEXT,
    fb_url TEXT,
    tiktok_handle TEXT,
    linkedin_handle TEXT,

    -- External Backoffice Identifiers
    cc_club_id TEXT,
    cc_registered INTEGER NOT NULL DEFAULT 0,
    cc_upline_id TEXT,

    -- Birthday (year is optional)
    birth_day INTEGER CHECK (birth_day BETWEEN 1 AND 31),
    birth_month INTEGER CHECK (birth_month BETWEEN 1 AND 12),
    birth_year INTEGER,

    -- Location & Pinned Context
    country_code TEXT,
    city TEXT,
    dossier_summary TEXT,

    -- Relationship & Funnel Status
    relationship_level TEXT NOT NULL DEFAULT 'unknown'
        REFERENCES relationship_levels(code) ON UPDATE CASCADE,
    stage TEXT NOT NULL DEFAULT 'new'
        REFERENCES contact_stages(code) ON UPDATE CASCADE,
    interest_product TEXT NOT NULL DEFAULT 'none'
        REFERENCES interest_statuses(code) ON UPDATE CASCADE,
    interest_business TEXT NOT NULL DEFAULT 'none'
        REFERENCES interest_statuses(code) ON UPDATE CASCADE,
    do_not_disturb INTEGER NOT NULL DEFAULT 0,

    -- Referral Link
    referred_by_contact_id INTEGER REFERENCES contacts(id) ON DELETE SET NULL,

    -- Flexible Metadata & Timestamps
    extra_json TEXT NOT NULL DEFAULT '{}',
    last_interaction_at INTEGER,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL
);

INSERT INTO contacts_new (
    id, full_name,
    tg_username, tg_id, wa_jid, ig_handle, fb_url, tiktok_handle, linkedin_handle,
    cc_club_id, cc_registered, cc_upline_id,
    birth_day, birth_month, birth_year,
    country_code, city, dossier_summary,
    relationship_level, stage, interest_product, interest_business, do_not_disturb,
    referred_by_contact_id,
    extra_json, last_interaction_at, created_at, updated_at
)
SELECT
    id, full_name,
    tg_username, tg_id, wa_jid, ig_handle, fb_url, tiktok_handle, linkedin_handle,
    cc_club_id, cc_registered, cc_upline_id,
    birth_day, birth_month, birth_year,
    country_code, city, dossier_summary,
    relationship_level, stage, interest_product, interest_business, do_not_disturb,
    referred_by_contact_id,
    extra_json, last_interaction_at, created_at, updated_at
FROM contacts;

DROP TABLE contacts;
ALTER TABLE contacts_new RENAME TO contacts;

CREATE INDEX IF NOT EXISTS idx_contacts_tg_username ON contacts(tg_username);
CREATE INDEX IF NOT EXISTS idx_contacts_tg_id ON contacts(tg_id);
CREATE INDEX IF NOT EXISTS idx_contacts_wa_jid ON contacts(wa_jid);
CREATE INDEX IF NOT EXISTS idx_contacts_ig_handle ON contacts(ig_handle);
CREATE INDEX IF NOT EXISTS idx_contacts_cc_club_id ON contacts(cc_club_id);
CREATE INDEX IF NOT EXISTS idx_contacts_birthday ON contacts(birth_month, birth_day);
CREATE INDEX IF NOT EXISTS idx_contacts_stage ON contacts(stage);

CREATE TRIGGER IF NOT EXISTS trg_contacts_normalize_insert
AFTER INSERT ON contacts
BEGIN
    UPDATE contacts
    SET tg_username = NULLIF(LOWER(TRIM(LTRIM(NEW.tg_username, '@'))), ''),
        ig_handle   = NULLIF(LOWER(TRIM(LTRIM(NEW.ig_handle, '@'))), '')
    WHERE id = NEW.id;
END;

CREATE TRIGGER IF NOT EXISTS trg_contacts_normalize_update
AFTER UPDATE OF tg_username, ig_handle ON contacts
BEGIN
    UPDATE contacts
    SET tg_username = NULLIF(LOWER(TRIM(LTRIM(NEW.tg_username, '@'))), ''),
        ig_handle   = NULLIF(LOWER(TRIM(LTRIM(NEW.ig_handle, '@'))), '')
    WHERE id = NEW.id;
END;

-- 8. Rebuild merge_suggestions with FK reference to merge_suggestion_statuses.
CREATE TABLE merge_suggestions_new (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    contact_id_a INTEGER NOT NULL REFERENCES contacts(id) ON DELETE CASCADE,
    contact_id_b INTEGER NOT NULL REFERENCES contacts(id) ON DELETE CASCADE,
    confidence INTEGER NOT NULL,
    match_reason TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'pending'
        REFERENCES merge_suggestion_statuses(code) ON UPDATE CASCADE,
    created_at INTEGER NOT NULL,
    UNIQUE(contact_id_a, contact_id_b)
);

INSERT INTO merge_suggestions_new (
    id, contact_id_a, contact_id_b, confidence, match_reason, status, created_at
)
SELECT
    id, contact_id_a, contact_id_b, confidence, match_reason, status, created_at
FROM merge_suggestions;

DROP TABLE merge_suggestions;
ALTER TABLE merge_suggestions_new RENAME TO merge_suggestions;

-- 9. Rebuild events with FK references to event_types and event_formats.
CREATE TABLE events_new (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    title TEXT NOT NULL,
    event_type TEXT NOT NULL REFERENCES event_types(code) ON UPDATE CASCADE,
    format TEXT NOT NULL DEFAULT 'online' REFERENCES event_formats(code) ON UPDATE CASCADE,
    country_code TEXT,
    city TEXT,
    starts_at INTEGER,
    ends_at INTEGER,
    description TEXT,
    is_active INTEGER NOT NULL DEFAULT 1,
    created_at INTEGER NOT NULL
);

INSERT INTO events_new (
    id, title, event_type, format, country_code, city, starts_at, ends_at, description, is_active, created_at
)
SELECT
    id, title, event_type, format, country_code, city, starts_at, ends_at, description, is_active, created_at
FROM events;

DROP TABLE events;
ALTER TABLE events_new RENAME TO events;

-- 10. Rebuild event_participants with FK reference to participant_statuses.
CREATE TABLE event_participants_new (
    event_id INTEGER NOT NULL REFERENCES events(id) ON DELETE CASCADE,
    contact_id INTEGER NOT NULL REFERENCES contacts(id) ON DELETE CASCADE,
    status TEXT NOT NULL DEFAULT 'candidate'
        REFERENCES participant_statuses(code) ON UPDATE CASCADE,
    updated_at INTEGER NOT NULL,
    PRIMARY KEY (event_id, contact_id)
);

INSERT INTO event_participants_new (
    event_id, contact_id, status, updated_at
)
SELECT
    event_id, contact_id, status, updated_at
FROM event_participants;

DROP TABLE event_participants;
ALTER TABLE event_participants_new RENAME TO event_participants;

CREATE INDEX IF NOT EXISTS idx_event_participants_contact_id ON event_participants(contact_id);

-- 11. Rebuild interactions with FK references to interaction_sources and interaction_types.
CREATE TABLE interactions_new (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    contact_id INTEGER NOT NULL REFERENCES contacts(id) ON DELETE CASCADE,
    source TEXT NOT NULL REFERENCES interaction_sources(code) ON UPDATE CASCADE,
    type TEXT NOT NULL REFERENCES interaction_types(code) ON UPDATE CASCADE,
    content TEXT NOT NULL,
    happened_at INTEGER NOT NULL,
    is_meaningful_touch INTEGER NOT NULL DEFAULT 1,
    external_hash TEXT UNIQUE
);

INSERT INTO interactions_new (
    id, contact_id, source, type, content, happened_at, is_meaningful_touch, external_hash
)
SELECT
    id, contact_id, source, type, content, happened_at, is_meaningful_touch, external_hash
FROM interactions;

DROP TABLE interactions;
ALTER TABLE interactions_new RENAME TO interactions;

CREATE INDEX IF NOT EXISTS idx_interactions_contact_id ON interactions(contact_id, happened_at DESC);
CREATE INDEX IF NOT EXISTS idx_interactions_happened_at ON interactions(happened_at DESC);

-- 12. Restore sqlite_sequence high-water marks for rebuilt AUTOINCREMENT tables.
DELETE FROM sqlite_sequence WHERE name IN ('contacts', 'merge_suggestions', 'events', 'interactions');

INSERT INTO sqlite_sequence (name, seq)
SELECT 'contacts', MAX(COALESCE((SELECT seq FROM _mig_seq WHERE name = 'contacts'), 0), COALESCE((SELECT MAX(id) FROM contacts), 0))
WHERE MAX(COALESCE((SELECT seq FROM _mig_seq WHERE name = 'contacts'), 0), COALESCE((SELECT MAX(id) FROM contacts), 0)) > 0;

INSERT INTO sqlite_sequence (name, seq)
SELECT 'merge_suggestions', MAX(COALESCE((SELECT seq FROM _mig_seq WHERE name = 'merge_suggestions'), 0), COALESCE((SELECT MAX(id) FROM merge_suggestions), 0))
WHERE MAX(COALESCE((SELECT seq FROM _mig_seq WHERE name = 'merge_suggestions'), 0), COALESCE((SELECT MAX(id) FROM merge_suggestions), 0)) > 0;

INSERT INTO sqlite_sequence (name, seq)
SELECT 'events', MAX(COALESCE((SELECT seq FROM _mig_seq WHERE name = 'events'), 0), COALESCE((SELECT MAX(id) FROM events), 0))
WHERE MAX(COALESCE((SELECT seq FROM _mig_seq WHERE name = 'events'), 0), COALESCE((SELECT MAX(id) FROM events), 0)) > 0;

INSERT INTO sqlite_sequence (name, seq)
SELECT 'interactions', MAX(COALESCE((SELECT seq FROM _mig_seq WHERE name = 'interactions'), 0), COALESCE((SELECT MAX(id) FROM interactions), 0))
WHERE MAX(COALESCE((SELECT seq FROM _mig_seq WHERE name = 'interactions'), 0), COALESCE((SELECT MAX(id) FROM interactions), 0)) > 0;

-- 13. Post-migration row count assertions.
INSERT INTO _mig_check (name, ok) VALUES
    ('count_contacts',           (SELECT COUNT(*) FROM contacts)           = (SELECT row_count FROM _mig_counts WHERE table_name = 'contacts')),
    ('count_contact_phones',     (SELECT COUNT(*) FROM contact_phones)     = (SELECT row_count FROM _mig_counts WHERE table_name = 'contact_phones')),
    ('count_merge_suggestions',  (SELECT COUNT(*) FROM merge_suggestions)  = (SELECT row_count FROM _mig_counts WHERE table_name = 'merge_suggestions')),
    ('count_interactions',       (SELECT COUNT(*) FROM interactions)       = (SELECT row_count FROM _mig_counts WHERE table_name = 'interactions')),
    ('count_events',             (SELECT COUNT(*) FROM events)             = (SELECT row_count FROM _mig_counts WHERE table_name = 'events')),
    ('count_event_participants', (SELECT COUNT(*) FROM event_participants) = (SELECT row_count FROM _mig_counts WHERE table_name = 'event_participants')),
    ('count_reminders',          (SELECT COUNT(*) FROM reminders)          = (SELECT row_count FROM _mig_counts WHERE table_name = 'reminders')),
    ('count_smart_lists',        (SELECT COUNT(*) FROM smart_lists)        = (SELECT row_count FROM _mig_counts WHERE table_name = 'smart_lists')),
    ('count_coral_orders',       (SELECT COUNT(*) FROM coral_orders)       = (SELECT row_count FROM _mig_counts WHERE table_name = 'coral_orders')),
    ('count_coral_order_items',  (SELECT COUNT(*) FROM coral_order_items)  = (SELECT row_count FROM _mig_counts WHERE table_name = 'coral_order_items'));

-- 14. Post-migration foreign key check (diagnostics + fail-closed assertion).
SELECT 'FK_VIOLATION' AS error, "table", rowid, parent, fkid
FROM pragma_foreign_key_check;

INSERT INTO _mig_check (name, ok) VALUES
    ('foreign_key_check_clean', NOT EXISTS (SELECT 1 FROM pragma_foreign_key_check));

-- 15. Populate schema_migrations from legacy grdb_migrations sorted by numeric v<N> prefix.
-- Leave grdb_migrations untouched as read-only history.
INSERT OR IGNORE INTO schema_migrations (identifier, applied_at)
SELECT identifier, strftime('%s', 'now')
FROM grdb_migrations
ORDER BY
    CAST(
        CASE
            WHEN INSTR(SUBSTR(identifier, 2), '_') > 0
            THEN SUBSTR(identifier, 2, INSTR(SUBSTR(identifier, 2), '_') - 1)
            ELSE SUBSTR(identifier, 2)
        END AS INTEGER
    ) ASC,
    identifier ASC;

INSERT OR IGNORE INTO schema_migrations (identifier, applied_at)
VALUES ('v10_enum_lookup_tables', strftime('%s', 'now'));

INSERT INTO _mig_check (name, ok) VALUES
    ('latest_schema_version_is_v10',
     COALESCE((SELECT identifier FROM schema_migrations ORDER BY id DESC LIMIT 1), '') = 'v10_enum_lookup_tables');

-- 16. Cleanup temp tables and commit.
DROP TABLE _mig_seq;
DROP TABLE _mig_counts;
DROP TABLE _mig_check;

COMMIT;

PRAGMA foreign_keys = ON;
PRAGMA integrity_check;
