#!/usr/bin/env python3
"""Import contacts, touches, meetings, offers, and events from Apple Numbers XLSX export."""

import argparse
import re
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

import openpyxl

from crm_db import CRMDatabase, DEFAULT_DB_PATH, make_hash, normalize_phone

COUNTRY_MAP = {
    "usa": "US",
    "belarus": "BY",
    "беларусь": "BY",
    "by/ru": "BY",
    "poland": "PL",
    "poland, wroclaw": "PL",
    "lithuania": "LT",
    "russia": "RU",
    "georgia": "GE",
    "netherlands": "NL",
    "spain": "ES",
    "uk": "GB",
    "india": "IN",
    "india/sikkum": "IN",
    "germany": "DE",
    "australia": "AU",
    "turkey": "TR",
    "france": "FR",
    "portugal": "PT",
    "uzbekistan": "UZ",
    "canada": "CA",
    "austria": "AT",
    "switzerland": "CH",
    "bulgaria": "BG",
    "kazakhstan": "KZ",
    "ukraine": "UA",
    "singapore": "SG",
    "hungary": "HU",
    "italy": "IT",
    "ireland": "IE",
    "israel": "IL",
    "uae": "AE",
    "latvia": "LV",
    "montenegro": "ME",
    "estonia": "EE",
    "armenia": "AM",
    "hong kong": "HK",
    "serbia": "RS",
    "argentina": "AR",
    "czechia": "CZ",
    "cyprus": "CY",
    "japan": "JP",
    "finland": "FI",
    "luxembourg": "LU",
    "malta": "MT",
    "saudi arabia": "SA",
    "vietnam": "VN",
    "slovakia": "SK",
    "moldova": "MD",
    "china": "CN",
}

PHONE_COLUMNS = [
    ("Phone : mobile", "mobile"),
    ("Phone : mobile.1", "mobile"),
    ("Phone : home", "home"),
    ("Phone : work", "work"),
    ("Phone : other", "other"),
    ("Phone : ", "other"),
]

EMAIL_COLUMNS = [
    "Email : ",
    "Email : other",
    "Email : work",
    "Email : home",
    "Email : Obsolete",
]

EVENTS_CONFIG = [
    {
        "column": "Aqua challenge\nDec 26",
        "title": "Aqua Challenge (Dec 26)",
        "event_type": "marathon",
        "format": "online",
        "country_code": None,
        "city": None,
        "starts_at": int(datetime(2026, 12, 26, 10, 0, tzinfo=timezone.utc).timestamp()),
        "description": "Онлайн-марафон гидратации (импорт из таблицы)",
        "is_active": 1,
    },
    {
        "column": "Minsk July 26",
        "title": "Встреча в Минске (26 июля)",
        "event_type": "webinar_meeting",
        "format": "offline",
        "country_code": "BY",
        "city": "Minsk",
        "starts_at": int(datetime(2026, 7, 26, 18, 0, tzinfo=timezone.utc).timestamp()),
        "description": "Оффлайн-встреча в Минске",
        "is_active": 0,
    },
    {
        "column": "Warsaw\nJuly 18",
        "title": "Встреча в Варшаве (18 июля)",
        "event_type": "webinar_meeting",
        "format": "offline",
        "country_code": "PL",
        "city": "Warsaw",
        "starts_at": int(datetime(2026, 7, 18, 18, 0, tzinfo=timezone.utc).timestamp()),
        "description": "Оффлайн-встреча в Варшаве",
        "is_active": 0,
    },
    {
        "column": "Warsaw Sep 20",
        "title": "Встреча в Варшаве (20 сентября)",
        "event_type": "webinar_meeting",
        "format": "offline",
        "country_code": "PL",
        "city": "Warsaw",
        "starts_at": int(datetime(2026, 9, 20, 18, 0, tzinfo=timezone.utc).timestamp()),
        "description": "Оффлайн-встреча в Варшаве",
        "is_active": 0,
    },
    {
        "column": "Minsk Summer meets",
        "title": "Minsk Summer Meets",
        "event_type": "webinar_meeting",
        "format": "offline",
        "country_code": "BY",
        "city": "Minsk",
        "starts_at": int(datetime(2026, 8, 1, 18, 0, tzinfo=timezone.utc).timestamp()),
        "description": "Серия летних встреч в Минске",
        "is_active": 0,
    },
]


def clean_str(val: Any) -> str | None:
    if val is None:
        return None
    s = str(val).strip()
    if not s or s.lower() in ("nan", "nat", "none"):
        return None
    return s


def parse_timestamp(val: Any) -> int | None:
    if val is None:
        return None
    if isinstance(val, datetime):
        if val.year < 2000:
            return None
        dt = val if val.tzinfo else val.replace(tzinfo=timezone.utc)
        return int(dt.timestamp())
    s = clean_str(val)
    if not s:
        return None
    for fmt in ("%Y-%m-%d %H:%M:%S", "%Y-%m-%d", "%d.%m.%Y", "%d/%m/%Y"):
        try:
            dt = datetime.strptime(s, fmt).replace(tzinfo=timezone.utc)
            return int(dt.timestamp()) if dt.year >= 2000 else None
        except ValueError:
            continue
    return None


def parse_birthday(val: Any) -> tuple[int | None, int | None, int | None]:
    if val is None:
        return None, None, None
    if isinstance(val, datetime):
        return val.day, val.month, (val.year if val.year > 1900 else None)
    s = clean_str(val)
    if not s:
        return None, None, None
    # Numbers yearless format e.g. '01/08/1 01:24' -> MM/DD/1
    m = re.match(r"^(\d{1,2})/(\d{1,2})/(\d{1,4})", s)
    if m:
        month, day, year = int(m.group(1)), int(m.group(2)), int(m.group(3))
        if 1 <= month <= 12 and 1 <= day <= 31:
            return day, month, (year if year > 1900 else None)
    return None, None, None


def normalize_country(row: dict[str, Any]) -> str | None:
    for col in ("Country", "Country.1", "Address : home : Country", "Address : work : Country"):
        raw = clean_str(row.get(col))
        if raw:
            key = raw.lower().strip()
            if key in COUNTRY_MAP:
                return COUNTRY_MAP[key]
            prefix = re.split(r"[,/]", key)[0].strip()
            if prefix in COUNTRY_MAP:
                return COUNTRY_MAP[prefix]
    return None


def normalize_city(row: dict[str, Any]) -> str | None:
    city = clean_str(row.get("City"))
    if city:
        return city
    c1 = clean_str(row.get("Country.1"))
    if c1 and "," in c1:
        return c1.split(",", 1)[1].strip()
    for col in ("Address : home : City", "Address : work : City"):
        val = clean_str(row.get(col))
        if val and not val.isdigit():
            return val
    return None


def extract_name_and_handles(raw_name: str) -> tuple[str, str | None, dict[str, str]]:
    ig_handle: str | None = None
    extra_links: dict[str, str] = {}
    name = raw_name.strip()

    ig_match = re.search(r"https?://(?:www\.)?instagram\.com/([^/?#\s]+)", name, re.IGNORECASE)
    if ig_match:
        seg = ig_match.group(1).strip("/")
        if seg.lower() not in ("p", "reel", "stories", "explore"):
            ig_handle = seg.lstrip("@").lower()
        else:
            extra_links["instagram_post_url"] = ig_match.group(0)
        name = re.sub(r"https?://(?:www\.)?instagram\.com/\S+", "", name).strip(" -–—,^")

    th_match = re.search(r"https?://(?:www\.)?threads\.(?:net|com)/@?([^/?#\s]+)", name, re.IGNORECASE)
    if th_match:
        extra_links["threads_url"] = th_match.group(0).split("?")[0]
        name = re.sub(r"https?://(?:www\.)?threads\.(?:net|com)/\S+", "", name).strip(" -–—,^")
        name = re.sub(r"\bthreads\b", "", name, flags=re.IGNORECASE).strip(" -–—,^")

    li_match = re.search(r"https?://(?:www\.)?linkedin\.com/\S+", name, re.IGNORECASE)
    if li_match:
        extra_links["linkedin_url"] = li_match.group(0)
        name = re.sub(r"https?://(?:www\.)?linkedin\.com/\S+", "", name).strip(" -–—,^")

    if re.fullmatch(r"[^@\s]+@[^@\s]+\.[^@\s]+", name):
        extra_links["email_from_name"] = name.lower()
        name = name.split("@")[0]

    if not name:
        if ig_handle:
            name = f"@{ig_handle}"
        elif "threads_url" in extra_links:
            name = "@" + extra_links["threads_url"].rstrip("/").split("/")[-1].lstrip("@")
        else:
            name = raw_name.strip()

    return name, ig_handle, extra_links


def classify_funnel(
    contact_res: str | None,
    meeting_res: str | None,
    keep_working: bool,
    already_registered: bool,
    has_summer_meet: bool,
) -> tuple[str, str, str, str, int, str]:
    """
    Returns (relationship_level, stage, interest_product, interest_business, do_not_disturb, offer_reaction).
    """
    combined = f"{contact_res or ''} | {meeting_res or ''}".lower()

    if already_registered or "уже в корал" in combined:
        return "acquaintance", "paused", "none", "none", 1, "neutral"

    rel = "good_contact" if (keep_working or meeting_res) else ("acquaintance" if (contact_res or has_summer_meet) else "unknown")
    stage = "new"
    int_prod = "none"
    int_bus = "none"
    dnd = 0
    reaction = "neutral"

    if any(k in combined for k in ("подписан, бизнес",)):
        stage = "partner"
        int_bus = "yes"
        reaction = "positive"
    elif any(k in combined for k in ("подписалась", "подписался", "клиент", "пользуется продуктом", "закупка")):
        stage = "client"
        int_prod = "yes"
        reaction = "positive"
    elif any(k in combined for k in ("изучают материалы", "подумаю", "попросил материалы", "попросила материалы", "отправил ссылки", "выслал ссылки", "выслал видео", "интересно")):
        stage = "thinking" if "подумаю" in combined or "изучают" in combined else "pitched"
        reaction = "positive" if "интересно" in combined or "попросил" in combined else "neutral"
        if any(k in combined for k in ("бизнес", "партнёрств", "млм")):
            int_bus = "yes"
        if any(k in combined for k in ("продукт", "воду", "детокс", "гидрамакс", "бад", "похуден", "алерги")):
            int_prod = "yes"
    elif any(k in combined for k in ("договорились о встрече", "встреча", "консультац", "переговоры")):
        stage = "need_found"
        reaction = "positive"
    elif any(k in combined for k in ("даёт контакты", "дала контакты", "дал контакты", "рекомендовать", "делиться ссылкой")):
        stage = "warming"
        rel = "good_contact"
        reaction = "positive"
    elif any(k in combined for k in ("не интересно", "нет интереса")):
        stage = "paused"
        int_prod = "no"
        int_bus = "no"
        reaction = "objection"
    elif contact_res:
        stage = "warming"
        if contact_res.strip().lower() in ("seen", "like"):
            reaction = "no_reply"

    if keep_working and stage in ("new", "warming", "paused"):
        stage = "pitched"

    return rel, stage, int_prod, int_bus, dnd, reaction


def map_event_status(raw_val: Any) -> str:
    s = (clean_str(raw_val) or "").lower()
    if any(k in s for k in ("придёт", "планирует", "хочет прийти", "1.0", "2.0", "3.0")):
        return "confirmed"
    if any(k in s for k in ("пригласил", "позвал")):
        return "invited"
    if any(k in s for k in ("занята", "не до того")):
        return "declined"
    return "candidate"


def load_rows(xlsx_path: Path) -> list[dict[str, Any]]:
    wb = openpyxl.load_workbook(xlsx_path, read_only=True, data_only=True)
    ws = wb["Phone contacts"] if "Phone contacts" in wb.sheetnames else wb.active
    rows_iter = ws.iter_rows(values_only=True)
    first_row = next(rows_iter, None)
    if not first_row:
        return []
    # Skip Numbers table title row ('Table 1') if present
    if first_row[0] == "Table 1":
        headers = [str(h) if h is not None else f"col_{i}" for i, h in enumerate(next(rows_iter))]
    else:
        headers = [str(h) if h is not None else f"col_{i}" for i, h in enumerate(first_row)]

    # Deduplicate header names (e.g., two 'Country' or 'Phone : mobile' columns)
    seen: dict[str, int] = {}
    unique_headers: list[str] = []
    for h in headers:
        if h in seen:
            seen[h] += 1
            unique_headers.append(f"{h}.{seen[h]}")
        else:
            seen[h] = 0
            unique_headers.append(h)

    result: list[dict[str, Any]] = []
    for raw_row in rows_iter:
        if not any(cell is not None for cell in raw_row):
            continue
        result.append(dict(zip(unique_headers, raw_row)))
    return result


def run_import(xlsx_path: Path, db_path: Path, dry_run: bool) -> None:
    rows = load_rows(xlsx_path)
    now_ts = int(datetime.now(tz=timezone.utc).timestamp())

    summary = {
        "rows_read": len(rows),
        "created": 0,
        "merged": 0,
        "phones_parsed": 0,
        "interactions_added": 0,
        "offers_added": 0,
        "event_participants_linked": 0,
    }

    db = None if dry_run else CRMDatabase(db_path)
    try:
        event_ids: dict[str, int] = {}
        if db is not None:
            for ev in EVENTS_CONFIG:
                event_ids[ev["column"]] = db.get_or_create_event(
                    title=ev["title"],
                    event_type=ev["event_type"],
                    fmt=ev["format"],
                    country_code=ev["country_code"],
                    city=ev["city"],
                    starts_at=ev["starts_at"],
                    description=ev["description"],
                    is_active=ev["is_active"],
                    now_ts=now_ts,
                )

        for idx, row in enumerate(rows, start=1):
            raw_name = clean_str(row.get("Имя"))
            if not raw_name:
                continue

            full_name, ig_handle, extra_links = extract_name_and_handles(raw_name)
            country_code = normalize_country(row)
            city = normalize_city(row)
            b_day, b_month, b_year = parse_birthday(row.get("Birthday"))

            # Telegram extraction
            tg_id = None
            tg_username = None
            url_tg = clean_str(row.get("URL : Telegram"))
            if url_tg:
                m_id = re.search(r"@?id(\d+)", url_tg)
                if m_id:
                    tg_id = m_id.group(1)
            url_home = clean_str(row.get("URL : homepage"))
            if url_home and "t.me/" in url_home:
                tg_username = url_home.rstrip("/").split("/")[-1].lstrip("@")

            # Phones extraction
            phones: list[tuple[str, str, str]] = []
            extra_notes: list[str] = []
            seen_digits: set[str] = set()
            for col, label in PHONE_COLUMNS:
                raw_ph = clean_str(row.get(col))
                if not raw_ph:
                    continue
                e164, digits, note = normalize_phone(raw_ph, default_region=country_code or "BY")
                if e164 and digits and digits not in seen_digits:
                    seen_digits.add(digits)
                    phones.append((e164, digits, label))
                elif note:
                    extra_notes.append(f"{col}: {note}")

            via_channel = clean_str(row.get("Контакт через"))
            if via_channel:
                e164, digits, _ = normalize_phone(via_channel, default_region=country_code or "BY")
                if e164 and digits and digits not in seen_digits:
                    seen_digits.add(digits)
                    phones.append((e164, digits, "viber"))
                extra_notes.append(f"Контакт через: {via_channel}")

            summary["phones_parsed"] += len(phones)

            # Emails & URLs into extra_json
            emails = [clean_str(row.get(c)) for c in EMAIL_COLUMNS if clean_str(row.get(c))]
            if "email_from_name" in extra_links:
                emails.append(extra_links.pop("email_from_name"))

            extra_data: dict[str, Any] = {**extra_links}
            if row.get("contactId") is not None:
                extra_data["legacy_contact_id"] = int(float(row["contactId"]))
            if emails:
                extra_data["emails"] = sorted(set(emails))
            if url_home and "t.me/" not in url_home:
                extra_data["homepage_url"] = url_home
            for ucol in ("URL : work", "URL : profile"):
                uval = clean_str(row.get(ucol))
                if uval:
                    extra_data[ucol.lower().replace(" : ", "_")] = uval

            # Pinned Dossier
            dossier_parts = []
            for label, col in [
                ("Кто это", "Кто это?"),
                ("Должность", "Job title"),
                ("Компания", "Company"),
                ("Заметки со встречи", "Заметки со встречи"),
            ]:
                val = clean_str(row.get(col))
                if val:
                    dossier_parts.append(f"{label}: {val}")
            if emails:
                dossier_parts.append(f"Email: {', '.join(sorted(set(emails)))}")
            if extra_notes:
                dossier_parts.append("; ".join(extra_notes))
            dossier_summary = "\n".join(dossier_parts) if dossier_parts else None

            # Dates & Funnel Status
            contact_ts = parse_timestamp(row.get("Контакт")) or parse_timestamp(row.get("contact_End"))
            meeting_ts = parse_timestamp(row.get("Дата встречи"))
            contact_res = clean_str(row.get("Результат контакта"))
            meeting_res = clean_str(row.get("Результат встречи"))
            keep_working = clean_str(row.get("Продолжаем работать")) in ("1", "1.0", "+")
            already_registered = clean_str(row.get("Уже в coral")) in ("1", "1.0", "+")
            has_summer_meet = clean_str(row.get("Minsk Summer meets")) is not None

            rel, stage, int_prod, int_bus, dnd, offer_reaction = classify_funnel(
                contact_res, meeting_res, keep_working, already_registered, has_summer_meet
            )

            last_ts = max(contact_ts or 0, meeting_ts or 0) or None

            if dry_run:
                summary["created"] += 1
                if contact_ts or contact_res:
                    summary["interactions_added"] += 1
                if meeting_ts or meeting_res:
                    summary["interactions_added"] += 1
                if contact_res or meeting_res:
                    summary["offers_added"] += 1
                for ev in EVENTS_CONFIG:
                    if clean_str(row.get(ev["column"])):
                        summary["event_participants_linked"] += 1
                continue

            assert db is not None
            contact_id, action = db.upsert_contact(
                full_name=full_name,
                phones=phones,
                tg_username=tg_username,
                tg_id=tg_id,
                ig_handle=ig_handle,
                birth_day=b_day,
                birth_month=b_month,
                birth_year=b_year,
                country_code=country_code,
                city=city,
                dossier_summary=dossier_summary,
                relationship_level=rel,
                stage=stage,
                interest_product=int_prod,
                interest_business=int_bus,
                do_not_disturb=dnd,
                extra_data=extra_data,
                last_interaction_at=last_ts,
                now_ts=now_ts,
            )
            summary[action] += 1

            # 1. Primary contact interaction
            if contact_ts or contact_res:
                ts = contact_ts or now_ts
                text = f"Контакт: {contact_res}" if contact_res else "Первичный контакт (импорт из таблицы)"
                ext_h = make_hash("excel_contact", row.get("contactId") or idx, ts, text)
                if db.add_interaction(
                    contact_id=contact_id,
                    source="excel",
                    interaction_type="message_out",
                    content=text,
                    happened_at=ts,
                    is_meaningful_touch=1,
                    external_hash=ext_h,
                ):
                    summary["interactions_added"] += 1

            # 2. Meeting interaction
            if meeting_ts or meeting_res:
                ts = meeting_ts or contact_ts or now_ts
                text = f"Встреча: {meeting_res}" if meeting_res else "Проведена встреча"
                ext_h = make_hash("excel_meeting", row.get("contactId") or idx, ts, text)
                if db.add_interaction(
                    contact_id=contact_id,
                    source="excel",
                    interaction_type="meeting",
                    content=text,
                    happened_at=ts,
                    is_meaningful_touch=1,
                    external_hash=ext_h,
                ):
                    summary["interactions_added"] += 1

            # 3. Instagram invite note
            ig_invite = clean_str(row.get("Instagram invite sent date"))
            if ig_invite:
                ts = parse_timestamp(row.get("Instagram invite sent date")) or contact_ts or now_ts
                ext_h = make_hash("excel_ig_invite", row.get("contactId") or idx, ig_invite)
                if db.add_interaction(
                    contact_id=contact_id,
                    source="instagram",
                    interaction_type="message_out",
                    content="Отправлено приглашение в Instagram",
                    happened_at=ts,
                    is_meaningful_touch=1,
                    external_hash=ext_h,
                ):
                    summary["interactions_added"] += 1

            # 4. Offer registry entry
            if contact_res or meeting_res:
                offer_ts = meeting_ts or contact_ts or now_ts
                topic = "Концепция здоровья / Партнёрство"
                note = " | ".join(p for p in (contact_res, meeting_res) if p)
                db.add_offer(
                    contact_id=contact_id,
                    offered_at=offer_ts,
                    topic=topic,
                    reaction=offer_reaction,
                    note=note,
                )
                summary["offers_added"] += 1

            # 5. Event participation
            for ev in EVENTS_CONFIG:
                raw_ev = clean_str(row.get(ev["column"]))
                if raw_ev:
                    db.upsert_event_participant(
                        event_id=event_ids[ev["column"]],
                        contact_id=contact_id,
                        status=map_event_status(raw_ev),
                        now_ts=now_ts,
                    )
                    summary["event_participants_linked"] += 1

    finally:
        if db is not None:
            db.__exit__(None, None, None)

    mode = "DRY RUN" if dry_run else "IMPORT COMPLETE"
    print(f"=== {mode} ===")
    for k, v in summary.items():
        print(f"  {k}: {v}")


def main() -> None:
    parser = argparse.ArgumentParser(description="Import AssKick contacts from Excel export.")
    parser.add_argument("xlsx_path", type=Path, help="Path to .xlsx file")
    parser.add_argument("--db", type=Path, default=DEFAULT_DB_PATH, help="Path to asskick.db")
    parser.add_argument("--dry-run", action="store_true", help="Parse and print statistics without writing to DB")
    args = parser.parse_args()
    run_import(args.xlsx_path, args.db, args.dry_run)


if __name__ == "__main__":
    main()