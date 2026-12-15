PRAGMA journal_mode = WAL;
PRAGMA foreign_keys = ON;

-- 1. Core Contacts Table
CREATE TABLE IF NOT EXISTS contacts (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    full_name TEXT NOT NULL,

    -- Messenger & Social Handles (auto-normalized via triggers)
    tg_username TEXT,
    tg_id TEXT,
    wa_jid TEXT,
    ig_handle TEXT,
    fb_url TEXT,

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
        CHECK (relationship_level IN ('unknown', 'acquaintance', 'good_contact', 'close')),
    stage TEXT NOT NULL DEFAULT 'new'
        CHECK (stage IN ('new', 'warming', 'need_found', 'pitched', 'thinking', 'client', 'partner', 'paused')),
    interest_product TEXT NOT NULL DEFAULT 'none'
        CHECK (interest_product IN ('none', 'yes', 'no')),
    interest_business TEXT NOT NULL DEFAULT 'none'
        CHECK (interest_business IN ('none', 'yes', 'no')),
    do_not_disturb INTEGER NOT NULL DEFAULT 0,

    -- Referral Link
    referred_by_contact_id INTEGER REFERENCES contacts(id) ON DELETE SET NULL,

    -- Flexible Metadata & Timestamps
    extra_json TEXT NOT NULL DEFAULT '{}',
    last_interaction_at INTEGER,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_contacts_tg_username ON contacts(tg_username);
CREATE INDEX IF NOT EXISTS idx_contacts_tg_id ON contacts(tg_id);
CREATE INDEX IF NOT EXISTS idx_contacts_wa_jid ON contacts(wa_jid);
CREATE INDEX IF NOT EXISTS idx_contacts_ig_handle ON contacts(ig_handle);
CREATE INDEX IF NOT EXISTS idx_contacts_cc_club_id ON contacts(cc_club_id);
CREATE INDEX IF NOT EXISTS idx_contacts_birthday ON contacts(birth_month, birth_day);
CREATE INDEX IF NOT EXISTS idx_contacts_stage ON contacts(stage);

-- Triggers to normalize handles (strip '@' and lowercase) on insert/update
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

-- 2. Normalized Phones (1-to-many for deduplication)
CREATE TABLE IF NOT EXISTS contact_phones (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    contact_id INTEGER NOT NULL REFERENCES contacts(id) ON DELETE CASCADE,
    phone_e164 TEXT NOT NULL UNIQUE,   -- e.g. '+48500111222'
    phone_digits TEXT NOT NULL UNIQUE, -- digits only, e.g. '48500111222'
    label TEXT DEFAULT 'mobile'
);

CREATE INDEX IF NOT EXISTS idx_contact_phones_contact_id ON contact_phones(contact_id);
CREATE INDEX IF NOT EXISTS idx_contact_phones_suffix ON contact_phones(SUBSTR(phone_digits, -9));

-- 3. Potential Duplicate Pairs (populated by batch connectors for user review)
CREATE TABLE IF NOT EXISTS merge_suggestions (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    contact_id_a INTEGER NOT NULL REFERENCES contacts(id) ON DELETE CASCADE,
    contact_id_b INTEGER NOT NULL REFERENCES contacts(id) ON DELETE CASCADE,
    confidence INTEGER NOT NULL,
    match_reason TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'merged', 'dismissed')),
    created_at INTEGER NOT NULL,
    UNIQUE(contact_id_a, contact_id_b)
);

-- 4. Unified Interactions & Touches Timeline
CREATE TABLE IF NOT EXISTS interactions (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    contact_id INTEGER NOT NULL REFERENCES contacts(id) ON DELETE CASCADE,
    source TEXT NOT NULL, -- 'telegram', 'whatsapp', 'instagram', 'facebook', 'manual', 'apple_notes', 'excel', 'cc_api'
    type TEXT NOT NULL,   -- 'message_in', 'message_out', 'like_comment', 'call', 'meeting', 'note', 'order_event'
    content TEXT NOT NULL,
    happened_at INTEGER NOT NULL,
    is_meaningful_touch INTEGER NOT NULL DEFAULT 1,
    external_hash TEXT UNIQUE
);

CREATE INDEX IF NOT EXISTS idx_interactions_contact_id ON interactions(contact_id, happened_at DESC);
CREATE INDEX IF NOT EXISTS idx_interactions_happened_at ON interactions(happened_at DESC);

-- 5. Offers Registry ("What was pitched and reaction")
CREATE TABLE IF NOT EXISTS offers (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    contact_id INTEGER NOT NULL REFERENCES contacts(id) ON DELETE CASCADE,
    offered_at INTEGER NOT NULL,
    topic TEXT NOT NULL,
    reaction TEXT NOT NULL DEFAULT 'neutral'
        CHECK (reaction IN ('positive', 'neutral', 'objection', 'no_reply')),
    note TEXT
);

CREATE INDEX IF NOT EXISTS idx_offers_contact_id ON offers(contact_id, offered_at DESC);

-- 6. Events & Marathons
CREATE TABLE IF NOT EXISTS events (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    title TEXT NOT NULL,
    event_type TEXT NOT NULL CHECK (event_type IN ('webinar_meeting', 'marathon')),
    format TEXT NOT NULL DEFAULT 'online' CHECK (format IN ('online', 'offline')),
    country_code TEXT,
    city TEXT,
    starts_at INTEGER,
    description TEXT,
    is_active INTEGER NOT NULL DEFAULT 1,
    created_at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS event_participants (
    event_id INTEGER NOT NULL REFERENCES events(id) ON DELETE CASCADE,
    contact_id INTEGER NOT NULL REFERENCES contacts(id) ON DELETE CASCADE,
    status TEXT NOT NULL DEFAULT 'candidate',
    updated_at INTEGER NOT NULL,
    PRIMARY KEY (event_id, contact_id)
);

CREATE INDEX IF NOT EXISTS idx_event_participants_contact_id ON event_participants(contact_id);

-- 7. Actionable Tasks & Reminders (Exportable to Apple Calendar .ics)
CREATE TABLE IF NOT EXISTS reminders (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    contact_id INTEGER NOT NULL REFERENCES contacts(id) ON DELETE CASCADE,
    due_at INTEGER NOT NULL,
    title TEXT NOT NULL,
    is_done INTEGER NOT NULL DEFAULT 0,
    source TEXT NOT NULL DEFAULT 'manual', -- 'manual', 'telegram_bot', 'auto_rule'
    created_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_reminders_due ON reminders(is_done, due_at);
CREATE INDEX IF NOT EXISTS idx_reminders_contact_id ON reminders(contact_id, is_done, due_at);

-- 8. Full-Text Search Index (FTS5)
CREATE VIRTUAL TABLE IF NOT EXISTS search_index USING fts5(
    entity_type UNINDEXED, -- 'contact' or 'interaction'
    entity_id UNINDEXED,
    contact_id UNINDEXED,
    content
);