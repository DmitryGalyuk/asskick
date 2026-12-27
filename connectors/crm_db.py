#!/usr/bin/env python3
"""Shared SQLite database, deduplication, and FTS5 sync layer for AssKick connectors."""

import hashlib
import json
import re
import sqlite3
from pathlib import Path
from typing import Any

try:
    import phonenumbers
except ImportError:
    phonenumbers = None

DEFAULT_DB_PATH = Path.home() / "Library" / "Application Support" / "AssKick" / "asskick.db"
REPO_ROOT = Path(__file__).resolve().parent.parent
FIND_MATCHES_SQL_PATH = REPO_ROOT / "sql" / "find_matches.sql"


def make_hash(*parts: Any) -> str:
    raw = "|".join(str(p or "").strip() for p in parts)
    return hashlib.sha256(raw.encode("utf-8")).hexdigest()[:32]


def normalize_handle(value: str | None) -> str | None:
    if not value:
        return None
    cleaned = value.strip().lstrip("@").strip("/").lower()
    return cleaned or None


def normalize_phone(raw_phone: str | None, default_region: str = "BY") -> tuple[str | None, str | None, str | None]:
    """
    Returns (phone_e164, phone_digits, leftover_note).
    If the value is a short internal code or handle, returns (None, None, raw_phone).
    """
    if not raw_phone:
        return None, None, None
    s = str(raw_phone).strip()
    if not s:
        return None, None, None

    parts = re.split(r"[#,;]", s, maxsplit=1)
    main_part = parts[0].strip()
    ext_note = f"ext: {parts[1].strip()}" if len(parts) > 1 and parts[1].strip() else None

    digits_only = re.sub(r"\D", "", main_part)
    if len(digits_only) < 7:
        return None, None, s

    region = (default_region or "BY").upper()
    if main_part.startswith("0") and len(digits_only) == 10 and region == "BY":
        digits_only = "375" + digits_only[1:]
        main_part = "+" + digits_only

    if phonenumbers is not None:
        try:
            parsed = phonenumbers.parse(main_part, region)
            if phonenumbers.is_possible_number(parsed):
                e164 = phonenumbers.format_number(parsed, phonenumbers.PhoneNumberFormat.E164)
                return e164, re.sub(r"\D", "", e164), ext_note
        except Exception:
            pass

    if len(digits_only) >= 9:
        return f"+{digits_only}", digits_only, ext_note

    return None, None, s


def build_fts_name_query(full_name: str) -> str | None:
    tokens = [t for t in re.findall(r"\w+", full_name, flags=re.UNICODE) if len(t) >= 2]
    if not tokens:
        return None
    return " AND ".join(f"{t}*" for t in tokens[:4])


class CRMDatabase:
    def __init__(self, db_path: Path = DEFAULT_DB_PATH) -> None:
        self.db_path = db_path
        if not self.db_path.exists():
            raise FileNotFoundError(
                f"Database not found at {self.db_path}. Launch AssKick once to initialize the schema."
            )
        self.find_matches_sql = FIND_MATCHES_SQL_PATH.read_text(encoding="utf-8")
        self.conn = sqlite3.connect(self.db_path)
        self.conn.row_factory = sqlite3.Row
        self.conn.execute("PRAGMA journal_mode = WAL;")
        self.conn.execute("PRAGMA foreign_keys = ON;")

        self.valid_rel_levels = self._load_codes("relationship_levels")
        self.valid_stages = self._load_codes("contact_stages")
        self.valid_interests = self._load_codes("interest_statuses")
        self.valid_participant_statuses = self._load_codes("participant_statuses")
        self.valid_interaction_sources = self._load_codes("interaction_sources")
        self.valid_interaction_types = self._load_codes("interaction_types")

    def _load_codes(self, table: str) -> set[str]:
        rows = self.conn.execute(f"SELECT code FROM {table}").fetchall()
        return {str(row["code"]) for row in rows}

    def close(self) -> None:
        self.conn.close()

    def __enter__(self) -> "CRMDatabase":
        return self

    def __exit__(self, exc_type: Any, exc_val: Any, exc_tb: Any) -> None:
        if exc_type is None:
            self.conn.commit()
        else:
            self.conn.rollback()
        self.close()

    def find_matches(
        self,
        *,
        full_name: str,
        phones: list[tuple[str, str, str]] | None = None,
        tg_username: str | None = None,
        tg_id: str | None = None,
        wa_jid: str | None = None,
        ig_handle: str | None = None,
        cc_club_id: str | None = None,
    ) -> list[dict[str, Any]]:
        candidates: dict[int, dict[str, Any]] = {}
        phone_list = [p[1] for p in (phones or []) if p[1]] or [None]
        fts_query = build_fts_name_query(full_name)

        for p_digits in phone_list:
            params = {
                "cc_club_id": cc_club_id,
                "tg_id": tg_id,
                "wa_jid": wa_jid,
                "phone_digits": p_digits,
                "tg_username": normalize_handle(tg_username),
                "ig_handle": normalize_handle(ig_handle),
                "fts_name_query": fts_query,
            }
            try:
                rows = self.conn.execute(self.find_matches_sql, params).fetchall()
            except sqlite3.OperationalError:
                params["fts_name_query"] = None
                rows = self.conn.execute(self.find_matches_sql, params).fetchall()

            for row in rows:
                cid = int(row["id"])
                item = dict(row)
                if cid not in candidates or item["confidence"] > candidates[cid]["confidence"]:
                    candidates[cid] = item

        return sorted(candidates.values(), key=lambda x: (-x["confidence"], -x["updated_at"]))

    def upsert_contact(
        self,
        *,
        full_name: str,
        phones: list[tuple[str, str, str]] | None = None,
        tg_username: str | None = None,
        tg_id: str | None = None,
        wa_jid: str | None = None,
        ig_handle: str | None = None,
        fb_url: str | None = None,
        birth_day: int | None = None,
        birth_month: int | None = None,
        birth_year: int | None = None,
        country_code: str | None = None,
        city: str | None = None,
        dossier_summary: str | None = None,
        relationship_level: str = "unknown",
        stage: str = "new",
        interest_product: str = "none",
        interest_business: str = "none",
        do_not_disturb: int = 0,
        extra_data: dict[str, Any] | None = None,
        last_interaction_at: int | None = None,
        now_ts: int,
    ) -> tuple[int, str]:
        """
        Inserts a new contact or merges into an existing one if confidence >= 90.
        If confidence == 60 (exact/similar name), inserts new contact and logs a merge_suggestion.
        Returns (contact_id, action) where action is 'created' or 'merged'.
        """
        rel = relationship_level if relationship_level in self.valid_rel_levels else "unknown"
        stg = stage if stage in self.valid_stages else "new"
        int_prod = interest_product if interest_product in self.valid_interests else "none"
        int_bus = interest_business if interest_business in self.valid_interests else "none"
        tg_norm = normalize_handle(tg_username)
        ig_norm = normalize_handle(ig_handle)
        phones = phones or []
        extra_data = extra_data or {}

        matches = self.find_matches(
            full_name=full_name,
            phones=phones,
            tg_username=tg_norm,
            tg_id=tg_id,
            wa_jid=wa_jid,
            ig_handle=ig_norm,
        )

        high_conf = [m for m in matches if m["confidence"] >= 90]
        if high_conf:
            target = high_conf[0]
            contact_id = int(target["id"])
            existing_extra = json.loads(target.get("extra_json") or "{}")
            existing_extra.update({k: v for k, v in extra_data.items() if v is not None})

            merged_dossier = target.get("dossier_summary") or ""
            if dossier_summary and dossier_summary not in merged_dossier:
                merged_dossier = f"{merged_dossier}\n{dossier_summary}".strip()

            new_last_ts = max(
                int(target.get("last_interaction_at") or 0),
                int(last_interaction_at or 0),
            ) or None

            self.conn.execute(
                """
                UPDATE contacts
                SET tg_username = COALESCE(tg_username, :tg_username),
                    tg_id = COALESCE(tg_id, :tg_id),
                    wa_jid = COALESCE(wa_jid, :wa_jid),
                    ig_handle = COALESCE(ig_handle, :ig_handle),
                    fb_url = COALESCE(fb_url, :fb_url),
                    birth_day = COALESCE(birth_day, :birth_day),
                    birth_month = COALESCE(birth_month, :birth_month),
                    birth_year = COALESCE(birth_year, :birth_year),
                    country_code = COALESCE(country_code, :country_code),
                    city = COALESCE(city, :city),
                    dossier_summary = NULLIF(:dossier_summary, ''),
                    relationship_level = CASE WHEN relationship_level = 'unknown' THEN :rel ELSE relationship_level END,
                    stage = CASE WHEN stage = 'new' THEN :stage ELSE stage END,
                    interest_product = CASE WHEN interest_product = 'none' THEN :int_prod ELSE interest_product END,
                    interest_business = CASE WHEN interest_business = 'none' THEN :int_bus ELSE interest_business END,
                    do_not_disturb = MAX(do_not_disturb, :dnd),
                    extra_json = :extra_json,
                    last_interaction_at = :last_ts,
                    updated_at = :now_ts
                WHERE id = :id
                """,
                {
                    "tg_username": tg_norm,
                    "tg_id": tg_id,
                    "wa_jid": wa_jid,
                    "ig_handle": ig_norm,
                    "fb_url": fb_url,
                    "birth_day": birth_day,
                    "birth_month": birth_month,
                    "birth_year": birth_year,
                    "country_code": country_code,
                    "city": city,
                    "dossier_summary": merged_dossier,
                    "rel": rel,
                    "stage": stg,
                    "int_prod": int_prod,
                    "int_bus": int_bus,
                    "dnd": int(bool(do_not_disturb)),
                    "extra_json": json.dumps(existing_extra, ensure_ascii=False),
                    "last_ts": new_last_ts,
                    "now_ts": now_ts,
                    "id": contact_id,
                },
            )
            self._attach_phones(contact_id, phones)
            self.sync_contact_fts(contact_id)
            return contact_id, "merged"

        cur = self.conn.execute(
            """
            INSERT INTO contacts (
                full_name, tg_username, tg_id, wa_jid, ig_handle, fb_url,
                birth_day, birth_month, birth_year, country_code, city,
                dossier_summary, relationship_level, stage,
                interest_product, interest_business, do_not_disturb,
                extra_json, last_interaction_at, created_at, updated_at
            ) VALUES (
                :full_name, :tg_username, :tg_id, :wa_jid, :ig_handle, :fb_url,
                :birth_day, :birth_month, :birth_year, :country_code, :city,
                :dossier_summary, :rel, :stage,
                :int_prod, :int_bus, :dnd,
                :extra_json, :last_ts, :now_ts, :now_ts
            )
            """,
            {
                "full_name": full_name.strip(),
                "tg_username": tg_norm,
                "tg_id": tg_id,
                "wa_jid": wa_jid,
                "ig_handle": ig_norm,
                "fb_url": fb_url,
                "birth_day": birth_day,
                "birth_month": birth_month,
                "birth_year": birth_year,
                "country_code": country_code,
                "city": city,
                "dossier_summary": dossier_summary,
                "rel": rel,
                "stage": stg,
                "int_prod": int_prod,
                "int_bus": int_bus,
                "dnd": int(bool(do_not_disturb)),
                "extra_json": json.dumps(extra_data, ensure_ascii=False),
                "last_ts": last_interaction_at,
                "now_ts": now_ts,
            },
        )
        contact_id = int(cur.lastrowid)
        self._attach_phones(contact_id, phones)
        self.sync_contact_fts(contact_id)

        # Record fuzzy name matches (confidence == 60) for manual review
        for m in matches:
            if m["confidence"] == 60 and m["full_name"].strip().lower() == full_name.strip().lower():
                id_a, id_b = sorted((contact_id, int(m["id"])))
                self.conn.execute(
                    """
                    INSERT OR IGNORE INTO merge_suggestions (
                        contact_id_a, contact_id_b, confidence, match_reason, status, created_at
                    ) VALUES (?, ?, 60, 'name_similar', 'pending', ?)
                    """,
                    (id_a, id_b, now_ts),
                )

        return contact_id, "created"

    def _attach_phones(self, contact_id: int, phones: list[tuple[str, str, str]]) -> None:
        for e164, digits, label in phones:
            if not e164 or not digits:
                continue
            self.conn.execute(
                """
                INSERT OR IGNORE INTO contact_phones (contact_id, phone_e164, phone_digits, label)
                VALUES (?, ?, ?, ?)
                """,
                (contact_id, e164, digits, label or "mobile"),
            )

    def sync_contact_fts(self, contact_id: int) -> None:
        row = self.conn.execute("SELECT * FROM contacts WHERE id = ?", (contact_id,)).fetchone()
        if not row:
            return
        phones = [
            r["phone_e164"]
            for r in self.conn.execute("SELECT phone_e164 FROM contact_phones WHERE contact_id = ?", (contact_id,))
        ]
        parts = [
            row["full_name"],
            row["tg_username"],
            row["ig_handle"],
            row["city"],
            row["country_code"],
            row["dossier_summary"],
            " ".join(phones),
        ]
        searchable = " ".join(str(p) for p in parts if p)
        self.conn.execute(
            "DELETE FROM search_index WHERE entity_type = 'contact' AND entity_id = ?",
            (contact_id,),
        )
        self.conn.execute(
            "INSERT INTO search_index (entity_type, entity_id, contact_id, content) VALUES ('contact', ?, ?, ?)",
            (contact_id, contact_id, searchable),
        )

    def add_interaction(
        self,
        *,
        contact_id: int,
        source: str,
        interaction_type: str,
        content: str,
        happened_at: int,
        is_meaningful_touch: int = 1,
        external_hash: str,
    ) -> bool:
        if source not in self.valid_interaction_sources:
            raise ValueError(f"Unknown interaction source: {source!r}")
        if interaction_type not in self.valid_interaction_types:
            raise ValueError(f"Unknown interaction type: {interaction_type!r}")
        cur = self.conn.execute(
            """
            INSERT OR IGNORE INTO interactions (
                contact_id, source, type, content, happened_at, is_meaningful_touch, external_hash
            ) VALUES (?, ?, ?, ?, ?, ?, ?)
            """,
            (contact_id, source, interaction_type, content, happened_at, is_meaningful_touch, external_hash),
        )
        if cur.rowcount == 0:
            return False
        interaction_id = int(cur.lastrowid)
        self.conn.execute(
            "INSERT INTO search_index (entity_type, entity_id, contact_id, content) VALUES ('interaction', ?, ?, ?)",
            (interaction_id, contact_id, content),
        )
        self.conn.execute(
            """
            UPDATE contacts
            SET last_interaction_at = MAX(COALESCE(last_interaction_at, 0), ?),
                updated_at = MAX(updated_at, ?)
            WHERE id = ?
            """,
            (happened_at, happened_at, contact_id),
        )
        return True

    def get_or_create_event(
        self,
        *,
        title: str,
        event_type: str,
        fmt: str,
        country_code: str | None,
        city: str | None,
        starts_at: int | None,
        description: str | None,
        is_active: int,
        now_ts: int,
    ) -> int:
        row = self.conn.execute("SELECT id FROM events WHERE title = ?", (title,)).fetchone()
        if row:
            return int(row["id"])
        cur = self.conn.execute(
            """
            INSERT INTO events (
                title, event_type, format, country_code, city, starts_at, description, is_active, created_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            (title, event_type, fmt, country_code, city, starts_at, description, is_active, now_ts),
        )
        return int(cur.lastrowid)

    def upsert_event_participant(
        self,
        *,
        event_id: int,
        contact_id: int,
        status: str,
        now_ts: int,
    ) -> None:
        if status not in self.valid_participant_statuses:
            raise ValueError(f"Unknown participant status: {status!r}")
        self.conn.execute(
            """
            INSERT INTO event_participants (event_id, contact_id, status, updated_at)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(event_id, contact_id) DO UPDATE SET
                status = excluded.status,
                updated_at = excluded.updated_at
            """,
            (event_id, contact_id, status, now_ts),
        )