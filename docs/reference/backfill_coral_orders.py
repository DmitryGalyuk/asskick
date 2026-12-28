#!/usr/bin/env python3
# ARCHIVED REFERENCE: unmaintained; authentication/API logic is implemented in Swift.
# Frozen for historical reference only. No credentials are stored in this file.
"""Backfill Coral Club order history (last N months) into AssKick SQLite DB."""

from __future__ import annotations

import argparse
import getpass
import json
import os
import random
import re
import sqlite3
import sys
import time
from datetime import datetime, timezone
from typing import Any

import requests

ORIGIN = "https://pl.coral.club"
LANG = "pl"
COUNTRY = "PL"
APPLICATION_TOKEN = "1ec82603-8332-6dd2-9af6-4309c012a93e"
REPORT_TYPE = "PRep"
USER_AGENT = (
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
    "AppleWebKit/537.36 (KHTML, like Gecko) "
    "Chrome/131.0.0.0 Safari/537.36"
)
ACCEPT_LANGUAGE = "en-GB,en-US;q=0.9,en;q=0.8,ru;q=0.7"
TOKEN_SAFETY_MARGIN_SEC = 60
TOKEN_IDLE_TIMEOUT_SEC = 15 * 60
RETRYABLE_STATUSES = {429, 502, 503, 504}
MONTH_RE = re.compile(r"^\d{4}-(0[1-9]|1[0-2])$")
LEADING_SCRIPT_RE = re.compile(
    r"^\s*(?:<script\b[^>]*>.*?</script>\s*)+",
    re.IGNORECASE | re.DOTALL,
)


class AuthError(RuntimeError):
    """Raised when Coral Club authentication fails."""


def parse_json_loose(text: str) -> Any:
    """Strip leading inline <script> blocks (e.g. set_current_time_zone) before parsing JSON."""
    cleaned = LEADING_SCRIPT_RE.sub("", text).lstrip()
    return json.loads(cleaned)


def iter_months_desc(end_month: str, count: int) -> list[str]:
    """Generate `count` YYYY-MM strings going backwards from `end_month` inclusive."""
    if not MONTH_RE.match(end_month):
        raise ValueError(f"Invalid --end-month format: {end_month} (expected YYYY-MM)")
    year, month = (int(part) for part in end_month.split("-"))
    months: list[str] = []
    for _ in range(count):
        months.append(f"{year:04d}-{month:02d}")
        month -= 1
        if month == 0:
            month = 12
            year -= 1
    return months


class CoralClient:
    """Minimal synchronous client reusing the verified 3-step Coral Club auth flow."""

    def __init__(self, login: str, password: str, timeout: int = 30) -> None:
        self._login = login
        self._password = password
        self._timeout = timeout
        self._session = requests.Session()
        self._access_token: str | None = None
        self._hard_expires_at: float = 0.0
        self._last_used_at: float = 0.0

    def _api_headers(
        self,
        accept: str,
        content_type: str | None = None,
        bearer: str | None = None,
    ) -> dict[str, str]:
        headers = {
            "Accept": accept,
            "Accept-Language": ACCEPT_LANGUAGE,
            "Origin": ORIGIN,
            "Referer": f"{ORIGIN}/",
            "User-Agent": USER_AGENT,
            "Priority": "u=1, i",
        }
        if content_type:
            headers["Content-Type"] = content_type
        if bearer:
            headers["Authorization"] = f"Bearer {bearer}"
        return headers

    def _invalidate(self) -> None:
        self._access_token = None
        self._hard_expires_at = 0.0
        self._last_used_at = 0.0
        self._session.cookies.clear()

    def _is_token_valid(self) -> bool:
        if not self._access_token:
            return False
        now = time.monotonic()
        return now < min(self._hard_expires_at, self._last_used_at + TOKEN_IDLE_TIMEOUT_SEC)

    def _request_with_retry(
        self,
        method: str,
        url: str,
        max_retries: int = 2,
        **kwargs: Any,
    ) -> requests.Response:
        last_exc: Exception | None = None
        for attempt in range(max_retries + 1):
            try:
                resp = self._session.request(method, url, timeout=self._timeout, **kwargs)
            except requests.RequestException as exc:
                last_exc = exc
                if attempt >= max_retries:
                    raise
                delay = (1.0 if attempt == 0 else 3.0) + random.uniform(0.0, 0.4)
                time.sleep(delay)
                continue

            if resp.status_code in RETRYABLE_STATUSES and attempt < max_retries:
                delay = (1.0 if attempt == 0 else 3.0) + random.uniform(0.0, 0.4)
                time.sleep(delay)
                continue
            return resp
        assert last_exc is not None
        raise last_exc

    def _authenticate(self) -> str:
        self._invalidate()

        # Step 0: mandatory session warm-up (sets domain-scoped PHPSESSID cookies).
        warm = self._request_with_retry(
            "GET",
            f"{ORIGIN}/",
            headers={
                "Accept": "text/html,application/xhtml+xml",
                "Accept-Language": ACCEPT_LANGUAGE,
                "User-Agent": USER_AGENT,
            },
        )
        warm.raise_for_status()

        # Step 1: login (server sends JSON with text/html Content-Type).
        login_resp = self._request_with_retry(
            "POST",
            f"{ORIGIN}/ajax/modalAuth.php",
            max_retries=1,
            data=json.dumps(
                {"login": self._login, "password": self._password},
                separators=(",", ":"),
            ),
            headers=self._api_headers("application/json, text/plain, */*", "application/json"),
        )
        login_resp.raise_for_status()
        login_payload = parse_json_loose(login_resp.text)
        if isinstance(login_payload, dict) and login_payload.get("TYPE") == "ERROR":
            err_type = login_payload.get("ERROR_TYPE", "UNKNOWN")
            raise AuthError(f"Login rejected by modalAuth.php (ERROR_TYPE={err_type})")
        if not isinstance(login_payload, dict) or login_payload.get("ACTION") != "reload":
            raise AuthError("Unexpected modalAuth.php response without ACTION=reload")

        # Step 2: exchange PHP session cookies for Bearer JWT.
        auth_resp = self._request_with_retry(
            "POST",
            f"{ORIGIN}/restApi/proxyCC4/auth/session",
            data=json.dumps(
                {
                    "language": LANG,
                    "applicationToken": APPLICATION_TOKEN,
                    "country": COUNTRY,
                },
                separators=(",", ":"),
            ),
            headers=self._api_headers("*/*", "application/json;charset=UTF-8"),
        )
        if auth_resp.status_code in (401, 403, 422):
            raise AuthError(f"auth/session failed with HTTP {auth_resp.status_code} (check applicationToken)")
        auth_resp.raise_for_status()

        auth_payload = parse_json_loose(auth_resp.text)
        data = (auth_payload or {}).get("data") or {}
        token = data.get("access_token")
        if not (auth_payload or {}).get("success") or not token:
            raise AuthError("auth/session response missing success=true or access_token")

        expires_in = int(data.get("expires_in") or 900)
        ttl = max(60, expires_in - TOKEN_SAFETY_MARGIN_SEC)
        now = time.monotonic()
        self._access_token = token
        self._hard_expires_at = now + ttl
        self._last_used_at = now
        return token

    def _get_json(self, path: str, params: dict[str, Any]) -> tuple[int, Any]:
        url = f"{ORIGIN}{path}"
        for attempt in range(2):
            token = self._access_token if self._is_token_valid() else self._authenticate()
            resp = self._request_with_retry(
                "GET",
                url,
                params=params,
                headers=self._api_headers("*/*", bearer=token),
            )
            if resp.status_code == 401 and attempt == 0:
                self._invalidate()
                continue
            if resp.status_code == 404:
                return 404, None
            resp.raise_for_status()
            try:
                payload = parse_json_loose(resp.text)
            except json.JSONDecodeError:
                if attempt == 0:
                    self._invalidate()
                    continue
                raise RuntimeError(f"Non-JSON response for {path} (HTTP {resp.status_code})")
            self._last_used_at = time.monotonic()
            return resp.status_code, payload
        raise AuthError(f"Unauthorized after re-login on {path}")

    def fetch_prep_member_ids(self, month: str) -> list[int] | None:
        status, payload = self._get_json(
            "/restApi/proxyCC4/personal-new/structure/reports",
            {"language": LANG, "month": month, "type": REPORT_TYPE},
        )
        if status == 404:
            return None
        rows = ((payload or {}).get("data") or {}).get("structure") or []
        ids: list[int] = []
        seen: set[int] = set()
        for row in rows:
            mid = row.get("memberId")
            if mid is None:
                continue
            mid_int = int(mid)
            if mid_int not in seen:
                seen.add(mid_int)
                ids.append(mid_int)
        return ids

    def fetch_orders(self, member_id: int, month: str) -> list[dict[str, Any]]:
        status, payload = self._get_json(
            f"/restApi/proxyCC4/personal-new/structure/up/profile/order/cid/{member_id}",
            {"language": LANG, "memberId": member_id, "month": month},
        )
        if status == 404:
            return []
        data = (payload or {}).get("data")
        if isinstance(data, list):
            return data
        return []


def upsert_order(
    conn: sqlite3.Connection,
    member_id: int,
    order: dict[str, Any],
    requested_month: str,
    dry_run: bool,
) -> str:
    """Apply the idempotent SQL contract from docs/coral-orders-schema.md."""
    raw_order_id = order.get("orderId")
    if raw_order_id is None:
        return "invalid"

    order_id = str(raw_order_id)
    period_month = str(order.get("month") or requested_month)
    operating_day = order.get("operatingDay") or None
    amount = float(order.get("amount") or 0)
    currency = str(order.get("currency") or "")
    points = float(order.get("points") or 0)
    items = order.get("items") or []
    synced_at = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    if dry_run:
        row = conn.execute(
            "SELECT id FROM contacts WHERE TRIM(cc_club_id) = ? ORDER BY id LIMIT 1",
            (str(member_id),),
        ).fetchone()
        return "skipped" if row is None else "saved"

    with conn:
        row = conn.execute(
            "SELECT id FROM contacts WHERE TRIM(cc_club_id) = ? ORDER BY id LIMIT 1",
            (str(member_id),),
        ).fetchone()
        if row is None:
            return "skipped"
        contact_id = row[0]

        conn.execute(
            """
            INSERT INTO coral_orders (
                order_id, contact_id, member_id, period_month, operating_day,
                amount, currency, points, synced_at
            )
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(order_id) DO UPDATE SET
                contact_id = excluded.contact_id,
                member_id = excluded.member_id,
                period_month = excluded.period_month,
                operating_day = excluded.operating_day,
                amount = excluded.amount,
                currency = excluded.currency,
                points = excluded.points,
                synced_at = excluded.synced_at
            """,
            (
                order_id,
                contact_id,
                member_id,
                period_month,
                operating_day,
                amount,
                currency,
                points,
                synced_at,
            ),
        )
        conn.execute("DELETE FROM coral_order_items WHERE order_id = ?", (order_id,))
        conn.executemany(
            """
            INSERT INTO coral_order_items (
                order_id, product_code, product_name, quantity, amount, points
            )
            VALUES (?, ?, ?, ?, ?, ?)
            """,
            [
                (
                    order_id,
                    None if item.get("code") is None or item.get("code") == "" else str(item["code"]),
                    str(item.get("name") or ""),
                    None if item.get("quantity") is None else float(item["quantity"]),
                    None if item.get("amount") is None else float(item["amount"]),
                    None if item.get("points") is None else float(item["points"]),
                )
                for item in items
            ],
        )
    return "saved"


def main() -> int:
    parser = argparse.ArgumentParser(description="Backfill Coral Club orders into AssKick SQLite.")
    parser.add_argument("--db", required=True, help="Path to AssKick SQLite database file.")
    parser.add_argument(
        "--end-month",
        default=datetime.now(timezone.utc).strftime("%Y-%m"),
        help="Latest month to fetch in YYYY-MM format (default: current UTC month).",
    )
    parser.add_argument("--months", type=int, default=6, help="Number of months back (default: 6).")
    parser.add_argument("--delay", type=float, default=0.25, help="Delay between API calls in seconds.")
    parser.add_argument("--only-member", type=int, default=None, help="Fetch only this memberId (testing).")
    parser.add_argument("--dry-run", action="store_true", help="Do not write to SQLite.")
    args = parser.parse_args()

    if not os.path.isfile(args.db):
        print(f"DB file not found: {args.db}", file=sys.stderr)
        return 1

    login = os.environ.get("CORAL_LOGIN") or input("Coral login: ").strip()
    password = os.environ.get("CORAL_PASSWORD") or getpass.getpass("Coral password: ")
    if not login or not password:
        print("Login and password are required.", file=sys.stderr)
        return 1

    months = iter_months_desc(args.end_month, args.months)
    print(f"Period: {months[-1]} .. {months[0]} ({len(months)} months) | dry_run={args.dry_run}")

    conn = sqlite3.connect(args.db, timeout=10.0)
    conn.execute("PRAGMA foreign_keys = ON;")
    conn.execute("PRAGMA busy_timeout = 5000;")

    client = CoralClient(login=login, password=password)
    saved_orders = 0
    saved_items = 0
    skipped_orders = 0
    invalid_orders = 0
    skipped_members: dict[int, set[str]] = {}
    api_calls = 0

    try:
        for month in months:
            if args.only_member is not None:
                member_ids = [args.only_member]
            else:
                member_ids = client.fetch_prep_member_ids(month)
                api_calls += 1
                time.sleep(args.delay)
                if member_ids is None:
                    print(f"[{month}] PRep=404 (skipped)")
                    continue

            month_saved = 0
            month_skipped = 0
            for member_id in member_ids:
                orders = client.fetch_orders(member_id, month)
                api_calls += 1
                time.sleep(args.delay)

                for order in orders:
                    outcome = upsert_order(conn, member_id, order, month, dry_run=args.dry_run)
                    if outcome == "saved":
                        saved_orders += 1
                        month_saved += 1
                        saved_items += len(order.get("items") or [])
                    elif outcome == "skipped":
                        skipped_orders += 1
                        month_skipped += 1
                        skipped_members.setdefault(member_id, set()).add(month)
                    else:
                        invalid_orders += 1
                        print(f"[{month}] member_id={member_id}: skipped order without orderId")

            print(
                f"[{month}] members={len(member_ids)} | "
                f"saved_orders={month_saved} | skipped_orders={month_skipped}"
            )
    finally:
        conn.close()

    print("\n--- Backfill summary ---")
    print(f"api_calls={api_calls}")
    print(f"saved_orders={saved_orders} | saved_items={saved_items}")
    print(f"skipped_orders={skipped_orders} | invalid_orders={invalid_orders}")
    if skipped_members:
        print("Missing contacts (orders NOT saved):")
        for mid in sorted(skipped_members):
            ms = ", ".join(sorted(skipped_members[mid]))
            print(f"  - member_id={mid} (months: {ms})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())