PRAGMA journal_mode = WAL;
PRAGMA foreign_keys = ON;

-- 0. Schema Version Metadata
-- @table-kind: meta
CREATE TABLE IF NOT EXISTS schema_migrations (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    identifier TEXT NOT NULL UNIQUE,
    applied_at INTEGER NOT NULL
);

-- 1. Enum Lookup Tables
-- @table-kind: enum
CREATE TABLE IF NOT EXISTS relationship_levels (
    code TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    sort_order INTEGER NOT NULL DEFAULT 0,
    is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1))
);

-- @table-kind: enum
CREATE TABLE IF NOT EXISTS contact_stages (
    code TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    sort_order INTEGER NOT NULL DEFAULT 0,
    is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1))
);

-- @table-kind: enum
CREATE TABLE IF NOT EXISTS interest_statuses (
    code TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    sort_order INTEGER NOT NULL DEFAULT 0,
    is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1))
);

-- @table-kind: enum
CREATE TABLE IF NOT EXISTS merge_suggestion_statuses (
    code TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    sort_order INTEGER NOT NULL DEFAULT 0,
    is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1))
);

-- @table-kind: enum
CREATE TABLE IF NOT EXISTS event_types (
    code TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    sort_order INTEGER NOT NULL DEFAULT 0,
    is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1))
);

-- @table-kind: enum
CREATE TABLE IF NOT EXISTS event_formats (
    code TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    sort_order INTEGER NOT NULL DEFAULT 0,
    is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1))
);

-- @table-kind: enum
CREATE TABLE IF NOT EXISTS participant_statuses (
    code TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    sort_order INTEGER NOT NULL DEFAULT 0,
    is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1))
);

-- @table-kind: enum
CREATE TABLE IF NOT EXISTS interaction_sources (
    code TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    sort_order INTEGER NOT NULL DEFAULT 0,
    is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1))
);

-- @table-kind: enum
CREATE TABLE IF NOT EXISTS interaction_types (
    code TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    sort_order INTEGER NOT NULL DEFAULT 0,
    is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1))
);

-- 2. Core Contacts Table
-- @table-kind: transactional
CREATE TABLE IF NOT EXISTS contacts (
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

-- 3. Normalized Phones (1-to-many for deduplication)
-- @table-kind: transactional
CREATE TABLE IF NOT EXISTS contact_phones (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    contact_id INTEGER NOT NULL REFERENCES contacts(id) ON DELETE CASCADE,
    phone_e164 TEXT NOT NULL UNIQUE,   -- e.g. '+48500111222'
    phone_digits TEXT NOT NULL UNIQUE, -- digits only, e.g. '48500111222'
    label TEXT DEFAULT 'mobile'
);

CREATE INDEX IF NOT EXISTS idx_contact_phones_contact_id ON contact_phones(contact_id);
CREATE INDEX IF NOT EXISTS idx_contact_phones_suffix ON contact_phones(SUBSTR(phone_digits, -9));

-- 4. Potential Duplicate Pairs (populated by batch connectors for user review)
-- @table-kind: transactional
CREATE TABLE IF NOT EXISTS merge_suggestions (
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

-- 5. Unified Interactions & Touches Timeline
-- @table-kind: transactional
CREATE TABLE IF NOT EXISTS interactions (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    contact_id INTEGER NOT NULL REFERENCES contacts(id) ON DELETE CASCADE,
    source TEXT NOT NULL REFERENCES interaction_sources(code) ON UPDATE CASCADE, -- see interaction_sources
    type TEXT NOT NULL REFERENCES interaction_types(code) ON UPDATE CASCADE,     -- see interaction_types
    content TEXT NOT NULL,
    happened_at INTEGER NOT NULL,
    is_meaningful_touch INTEGER NOT NULL DEFAULT 1,
    external_hash TEXT UNIQUE
);

CREATE INDEX IF NOT EXISTS idx_interactions_contact_id ON interactions(contact_id, happened_at DESC);
CREATE INDEX IF NOT EXISTS idx_interactions_happened_at ON interactions(happened_at DESC);

-- 6. Events & Marathons
-- @table-kind: transactional
CREATE TABLE IF NOT EXISTS events (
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

-- @table-kind: transactional
CREATE TABLE IF NOT EXISTS event_participants (
    event_id INTEGER NOT NULL REFERENCES events(id) ON DELETE CASCADE,
    contact_id INTEGER NOT NULL REFERENCES contacts(id) ON DELETE CASCADE,
    status TEXT NOT NULL DEFAULT 'candidate'
        REFERENCES participant_statuses(code) ON UPDATE CASCADE,
    updated_at INTEGER NOT NULL,
    PRIMARY KEY (event_id, contact_id)
);

CREATE INDEX IF NOT EXISTS idx_event_participants_contact_id ON event_participants(contact_id);

-- 7. Actionable Tasks & Reminders (Exportable to Apple Calendar .ics)
-- @table-kind: transactional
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

-- 8. Saved Smart Lists
-- @table-kind: transactional
CREATE TABLE IF NOT EXISTS smart_lists (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    title TEXT NOT NULL,
    icon TEXT NOT NULL DEFAULT 'line.3.horizontal.decrease.circle',
    sql_query TEXT NOT NULL,
    sort_order INTEGER NOT NULL DEFAULT 0,
    created_at INTEGER NOT NULL
);

-- 9. Coral Club Orders Cache
-- @table-kind: transactional
CREATE TABLE IF NOT EXISTS coral_orders (
    order_id TEXT PRIMARY KEY,
    contact_id INTEGER NOT NULL REFERENCES contacts(id) ON DELETE CASCADE,
    member_id INTEGER NOT NULL,
    period_month TEXT NOT NULL,
    operating_day TEXT,
    amount REAL NOT NULL DEFAULT 0,
    currency TEXT NOT NULL DEFAULT '',
    points REAL NOT NULL DEFAULT 0,
    synced_at TEXT NOT NULL
);

-- @table-kind: transactional
CREATE TABLE IF NOT EXISTS coral_order_items (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    order_id TEXT NOT NULL REFERENCES coral_orders(order_id) ON DELETE CASCADE,
    product_code TEXT,
    product_name TEXT NOT NULL,
    quantity REAL,
    amount REAL,
    points REAL
);

CREATE INDEX IF NOT EXISTS idx_coral_orders_contact_period
    ON coral_orders (contact_id, period_month DESC, operating_day DESC);
CREATE INDEX IF NOT EXISTS idx_coral_orders_member_period
    ON coral_orders (member_id, period_month DESC, operating_day DESC);
CREATE INDEX IF NOT EXISTS idx_coral_orders_period
    ON coral_orders (period_month DESC);
CREATE INDEX IF NOT EXISTS idx_coral_order_items_order_id
    ON coral_order_items (order_id);

-- 10. Full-Text Search Index (FTS5)
-- @table-kind: index
CREATE VIRTUAL TABLE IF NOT EXISTS search_index USING fts5(
    entity_type UNINDEXED, -- 'contact' or 'interaction'
    entity_id UNINDEXED,
    contact_id UNINDEXED,
    content
);
