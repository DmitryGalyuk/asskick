-- Shared duplicate detection query used by both Swift (GRDB) and Python connectors.
-- Expected parameters:
--   :cc_club_id      (TEXT or NULL)
--   :tg_id           (TEXT or NULL)
--   :wa_jid          (TEXT or NULL)
--   :phone_digits    (TEXT or NULL, digits only)
--   :tg_username     (TEXT or NULL)
--   :ig_handle       (TEXT or NULL)
--   :fts_name_query  (TEXT or NULL, e.g. 'Анна* AND Ковалёва*')

WITH candidates AS (
    -- 1. Exact external IDs (100% match)
    SELECT id AS contact_id, 100 AS score, 'exact_id' AS reason
    FROM contacts
    WHERE (:cc_club_id IS NOT NULL AND cc_club_id = :cc_club_id)
       OR (:tg_id IS NOT NULL AND tg_id = :tg_id)
       OR (:wa_jid IS NOT NULL AND wa_jid = :wa_jid)

    UNION ALL

    -- 2. Exact phone digits or last-9-digits match (95% match)
    SELECT contact_id, 95 AS score, 'phone_match' AS reason
    FROM contact_phones
    WHERE :phone_digits IS NOT NULL
      AND (
          phone_digits = :phone_digits
          OR (LENGTH(:phone_digits) >= 9 AND SUBSTR(phone_digits, -9) = SUBSTR(:phone_digits, -9))
      )

    UNION ALL

    -- 3. Exact social handle match (90% match)
    SELECT id AS contact_id, 90 AS score, 'handle_match' AS reason
    FROM contacts
    WHERE (:tg_username IS NOT NULL AND tg_username = LOWER(TRIM(LTRIM(:tg_username, '@'))))
       OR (:ig_handle IS NOT NULL AND ig_handle = LOWER(TRIM(LTRIM(:ig_handle, '@'))))

    UNION ALL

    -- 4. Fuzzy name match via FTS5 unicode61 (60% match -> needs review)
    SELECT contact_id, 60 AS score, 'name_similar' AS reason
    FROM search_index
    WHERE entity_type = 'contact'
      AND :fts_name_query IS NOT NULL
      AND search_index MATCH :fts_name_query
)
SELECT
    c.*,
    MAX(cand.score) AS confidence,
    GROUP_CONCAT(DISTINCT cand.reason) AS match_reasons
FROM candidates cand
JOIN contacts c ON c.id = cand.contact_id
GROUP BY c.id
ORDER BY confidence DESC, c.updated_at DESC
LIMIT 5;