PRAGMA foreign_keys = OFF;

BEGIN TRANSACTION;

CREATE TEMP TABLE _mig_check (
    name TEXT PRIMARY KEY,
    ok INTEGER NOT NULL CHECK (ok = 1)
);

SELECT 'base_version=' || COALESCE((SELECT identifier FROM schema_migrations ORDER BY id DESC LIMIT 1), 'missing');
INSERT INTO _mig_check(name, ok)
SELECT 'base_version_v10_mismatch', 0
WHERE (SELECT identifier FROM schema_migrations ORDER BY id DESC LIMIT 1) != 'v10_enum_lookup_tables';

CREATE TEMP TABLE _mig_source_counts (
    type_code TEXT PRIMARY KEY,
    distinct_count INTEGER NOT NULL
);

INSERT INTO _mig_source_counts(type_code, distinct_count)
VALUES
('phone', (
    SELECT COUNT(DISTINCT contact_id || '|' ||
        REPLACE(REPLACE(REPLACE(REPLACE(TRIM(phone_digits), '+', ''), ' ', ''), '-', ''), '.', ''))
    FROM contact_phones
    WHERE TRIM(COALESCE(phone_digits, '')) != ''
      AND REPLACE(REPLACE(REPLACE(REPLACE(TRIM(phone_digits), '+', ''), ' ', ''), '-', ''), '.', '') != ''
)),
('telegram', (
    SELECT COUNT(DISTINCT id || '|' || LOWER(TRIM(LTRIM(TRIM(tg_username), '@'))))
    FROM contacts
    WHERE TRIM(COALESCE(tg_username, '')) != ''
)),
('instagram', (
    SELECT COUNT(DISTINCT id || '|' || LOWER(TRIM(LTRIM(TRIM(ig_handle), '@'))))
    FROM contacts
    WHERE TRIM(COALESCE(ig_handle, '')) != ''
)),
('tiktok', (
    SELECT COUNT(DISTINCT id || '|' || LOWER(TRIM(LTRIM(TRIM(tiktok_handle), '@'))))
    FROM contacts
    WHERE TRIM(COALESCE(tiktok_handle, '')) != ''
)),
('linkedin', (
    SELECT COUNT(DISTINCT id || '|' || LOWER(TRIM(LTRIM(TRIM(linkedin_handle), '@'))))
    FROM contacts
    WHERE TRIM(COALESCE(linkedin_handle, '')) != ''
)),
('facebook', (
    SELECT COUNT(DISTINCT id || '|' ||
        CASE
          WHEN LOWER(TRIM(fb_url)) GLOB '*facebook.com/*'
            THEN LOWER(SUBSTR(TRIM(fb_url), INSTR(LOWER(TRIM(fb_url)), 'facebook.com/') + 13))
          WHEN LOWER(TRIM(fb_url)) GLOB '*fb.com/*'
            THEN LOWER(SUBSTR(TRIM(fb_url), INSTR(LOWER(TRIM(fb_url)), 'fb.com/') + 7))
          ELSE LOWER(TRIM(LTRIM(TRIM(fb_url), '@')))
        END)
    FROM contacts
    WHERE TRIM(COALESCE(fb_url, '')) != ''
));

CREATE TABLE IF NOT EXISTS contact_channel_types (
    code TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    icon TEXT NOT NULL,
    url_template TEXT NOT NULL,
    match_regex TEXT,
    sort_order INTEGER NOT NULL,
    is_active INTEGER NOT NULL DEFAULT 1
);

INSERT OR IGNORE INTO contact_channel_types(code,title,icon,url_template,match_regex,sort_order,is_active) VALUES
('phone','Телефон','phone','tel:+{value}',NULL,10,1),
('email','Почта','envelope','mailto:{value}','^[^@\s]+@[^@\s]+\.[^\s]+$',20,1),
('telegram','Telegram','paperplane','https://t.me/{value}','(?:^|/)(?:t\.me|telegram\.me)/',30,1),
('whatsapp','WhatsApp','message','https://wa.me/{value}','(?:wa\.me|api\.whatsapp\.com)',40,1),
('viber','Viber','message','viber://chat/?number=%2B{value}','^viber://',50,1),
('instagram','Instagram','camera','https://www.instagram.com/{value}/','instagram\.com/',60,1),
('threads','Threads','at','https://www.threads.net/@{value}','threads\.(?:net|com)/',70,1),
('youtube','YouTube','play.rectangle','{value}','(?:youtube\.com|youtu\.be)/',80,1),
('tiktok','TikTok','monogram:TT','https://www.tiktok.com/@{value}','tiktok\.com/',90,1),
('linkedin','LinkedIn','monogram:in','https://www.linkedin.com/in/{value}/','linkedin\.com/in/',100,1),
('facebook','Facebook','monogram:f','https://www.facebook.com/{value}','(?:facebook\.com|fb\.com)/',110,1),
('link','Ссылка','link','{value}',NULL,999,1);

CREATE TABLE IF NOT EXISTS contact_channels (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    contact_id INTEGER NOT NULL REFERENCES contacts(id) ON DELETE CASCADE,
    type_code TEXT NOT NULL REFERENCES contact_channel_types(code),
    value TEXT NOT NULL,
    is_primary INTEGER NOT NULL DEFAULT 0,
    sort_order INTEGER NOT NULL DEFAULT 0,
    created_at INTEGER NOT NULL,
    UNIQUE(contact_id, type_code, value)
);

CREATE INDEX IF NOT EXISTS idx_contact_channels_contact_id
    ON contact_channels(contact_id, sort_order, id);
CREATE INDEX IF NOT EXISTS idx_contact_channels_lookup
    ON contact_channels(type_code, value);

INSERT OR IGNORE INTO contact_channels(contact_id,type_code,value,is_primary,sort_order,created_at)
SELECT c.contact_id,
       'phone',
       REPLACE(REPLACE(REPLACE(REPLACE(TRIM(c.phone_digits), '+', ''), ' ', ''), '-', ''), '.', ''),
       0,
       0,
       strftime('%s','now')
FROM contact_phones c
WHERE TRIM(COALESCE(c.phone_digits, '')) != ''
  AND REPLACE(REPLACE(REPLACE(REPLACE(TRIM(c.phone_digits), '+', ''), ' ', ''), '-', ''), '.', '') != '';

INSERT OR IGNORE INTO contact_channels(contact_id,type_code,value,is_primary,sort_order,created_at)
SELECT id,'telegram',LOWER(TRIM(LTRIM(TRIM(tg_username),'@'))),0,0,COALESCE(created_at,strftime('%s','now'))
FROM contacts WHERE TRIM(COALESCE(tg_username,''))!='';
INSERT OR IGNORE INTO contact_channels(contact_id,type_code,value,is_primary,sort_order,created_at)
SELECT id,'instagram',LOWER(TRIM(LTRIM(TRIM(ig_handle),'@'))),0,0,COALESCE(created_at,strftime('%s','now'))
FROM contacts WHERE TRIM(COALESCE(ig_handle,''))!='';
INSERT OR IGNORE INTO contact_channels(contact_id,type_code,value,is_primary,sort_order,created_at)
SELECT id,'tiktok',LOWER(TRIM(LTRIM(TRIM(tiktok_handle),'@'))),0,0,COALESCE(created_at,strftime('%s','now'))
FROM contacts WHERE TRIM(COALESCE(tiktok_handle,''))!='';
INSERT OR IGNORE INTO contact_channels(contact_id,type_code,value,is_primary,sort_order,created_at)
SELECT id,'linkedin',LOWER(TRIM(LTRIM(TRIM(linkedin_handle),'@'))),0,0,COALESCE(created_at,strftime('%s','now'))
FROM contacts WHERE TRIM(COALESCE(linkedin_handle,''))!='';

INSERT OR IGNORE INTO contact_channels(contact_id,type_code,value,is_primary,sort_order,created_at)
SELECT id,'facebook',
       CASE
         WHEN LOWER(TRIM(fb_url)) GLOB '*facebook.com/*'
           THEN LOWER(SUBSTR(TRIM(fb_url), INSTR(LOWER(TRIM(fb_url)), 'facebook.com/') + 13))
         WHEN LOWER(TRIM(fb_url)) GLOB '*fb.com/*'
           THEN LOWER(SUBSTR(TRIM(fb_url), INSTR(LOWER(TRIM(fb_url)), 'fb.com/') + 7))
         ELSE LOWER(TRIM(LTRIM(TRIM(fb_url),'@')))
       END,
       0,0,COALESCE(created_at,strftime('%s','now'))
FROM contacts WHERE TRIM(COALESCE(fb_url,''))!='';

SELECT 'pre_drop_counts';
SELECT s.type_code, s.distinct_count AS source_count,
       (SELECT COUNT(*) FROM contact_channels c WHERE c.type_code=s.type_code) AS migrated_count
FROM _mig_source_counts s;

INSERT INTO _mig_check(name, ok)
SELECT 'pre_drop_mismatch_'||s.type_code, 0
FROM _mig_source_counts s
WHERE s.distinct_count != (SELECT COUNT(*) FROM contact_channels c WHERE c.type_code=s.type_code);

DROP TABLE IF EXISTS contact_phones;

CREATE TABLE contacts_new (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    full_name TEXT NOT NULL,
    tg_id TEXT,
    wa_jid TEXT,
    cc_club_id TEXT,
    cc_registered INTEGER NOT NULL DEFAULT 0,
    cc_upline_id TEXT,
    birth_day INTEGER CHECK (birth_day BETWEEN 1 AND 31),
    birth_month INTEGER CHECK (birth_month BETWEEN 1 AND 12),
    birth_year INTEGER,
    country_code TEXT,
    city TEXT,
    dossier_summary TEXT,
    relationship_level TEXT NOT NULL DEFAULT 'unknown'
        REFERENCES relationship_levels(code) ON UPDATE CASCADE,
    stage TEXT NOT NULL DEFAULT 'new'
        REFERENCES contact_stages(code) ON UPDATE CASCADE,
    interest_product TEXT NOT NULL DEFAULT 'none'
        REFERENCES interest_statuses(code) ON UPDATE CASCADE,
    interest_business TEXT NOT NULL DEFAULT 'none'
        REFERENCES interest_statuses(code) ON UPDATE CASCADE,
    do_not_disturb INTEGER NOT NULL DEFAULT 0,
    referred_by_contact_id INTEGER REFERENCES contacts(id) ON DELETE SET NULL,
    extra_json TEXT NOT NULL DEFAULT '{}',
    last_interaction_at INTEGER,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL
);

INSERT INTO contacts_new
SELECT id,full_name,tg_id,wa_jid,cc_club_id,cc_registered,cc_upline_id,
       birth_day,birth_month,birth_year,country_code,city,dossier_summary,
       relationship_level,stage,interest_product,interest_business,do_not_disturb,
       referred_by_contact_id,extra_json,last_interaction_at,created_at,updated_at
FROM contacts;

DROP TABLE contacts;
ALTER TABLE contacts_new RENAME TO contacts;

CREATE INDEX IF NOT EXISTS idx_contacts_tg_id ON contacts(tg_id);
CREATE INDEX IF NOT EXISTS idx_contacts_wa_jid ON contacts(wa_jid);
CREATE INDEX IF NOT EXISTS idx_contacts_cc_club_id ON contacts(cc_club_id);
CREATE INDEX IF NOT EXISTS idx_contacts_birthday ON contacts(birth_month,birth_day);
CREATE INDEX IF NOT EXISTS idx_contacts_stage ON contacts(stage);

DROP TABLE IF EXISTS search_index;
CREATE VIRTUAL TABLE search_index USING fts5(
    entity_type UNINDEXED,
    entity_id UNINDEXED,
    contact_id UNINDEXED,
    content
);

INSERT INTO search_index (entity_type, entity_id, contact_id, content)
SELECT
    'contact',
    c.id,
    c.id,
    TRIM(
        COALESCE(c.full_name, '') || ' ' ||
        COALESCE(c.tg_id, '') || ' ' ||
        COALESCE(c.wa_jid, '') || ' ' ||
        COALESCE(c.cc_club_id, '') || ' ' ||
        COALESCE(c.cc_upline_id, '') || ' ' ||
        COALESCE(c.country_code, '') || ' ' ||
        COALESCE(c.city, '') || ' ' ||
        COALESCE(c.dossier_summary, '') || ' ' ||
        COALESCE(c.extra_json, '') || ' ' ||
        COALESCE((
            SELECT GROUP_CONCAT(
                CASE WHEN ch.type_code = 'phone' THEN ch.value || ' +' || ch.value ELSE ch.value END,
                ' '
            )
            FROM contact_channels ch
            WHERE ch.contact_id = c.id
        ), '')
    )
FROM contacts c;

INSERT INTO search_index (entity_type, entity_id, contact_id, content)
SELECT
    'interaction',
    i.id,
    i.contact_id,
    TRIM(i.content)
FROM interactions i
WHERE TRIM(COALESCE(i.content, '')) != '';

INSERT INTO schema_migrations(identifier,applied_at)
VALUES ('v11_contact_channels',strftime('%s','now'));

INSERT INTO _mig_check(name,ok)
SELECT 'latest_version_mismatch',0
WHERE (SELECT identifier FROM schema_migrations ORDER BY id DESC LIMIT 1) != 'v11_contact_channels';

INSERT INTO _mig_check(name,ok)
SELECT 'channel_types_count_mismatch',0
WHERE (SELECT COUNT(*) FROM contact_channel_types
       WHERE code IN ('phone','email','telegram','whatsapp','viber','instagram','threads','youtube','tiktok','linkedin','facebook','link')) != 12;

INSERT INTO _mig_check(name,ok)
SELECT 'legacy_phone_table_exists',0
WHERE EXISTS (SELECT 1 FROM sqlite_master WHERE name='contact_phones');

INSERT INTO _mig_check(name,ok)
SELECT 'legacy_contact_columns_exist',0
FROM pragma_table_info('contacts')
WHERE name IN ('tg_username','ig_handle','fb_url','tiktok_handle','linkedin_handle');

INSERT INTO _mig_check(name,ok)
SELECT 'technical_sync_keys_missing',0
WHERE NOT EXISTS (SELECT 1 FROM pragma_table_info('contacts') WHERE name='tg_id')
   OR NOT EXISTS (SELECT 1 FROM pragma_table_info('contacts') WHERE name='wa_jid');

INSERT INTO _mig_check(name,ok)
SELECT 'contact_channel_types_has_value_kind',0
WHERE EXISTS (SELECT 1 FROM pragma_table_info('contact_channel_types') WHERE name='value_kind');

INSERT INTO _mig_check(name,ok)
SELECT 'contact_channels_has_legacy_columns',0
WHERE EXISTS (SELECT 1 FROM pragma_table_info('contact_channels') WHERE name IN ('normalized_value','url','label'));

DROP TABLE _mig_source_counts;
DROP TABLE _mig_check;
COMMIT;

PRAGMA foreign_keys=ON;
PRAGMA foreign_key_check;
PRAGMA integrity_check;
