#!/usr/bin/env python3
"""Convert a GeoNames cities TSV dump into a slim AssKick cities.json."""

from __future__ import annotations

import argparse
import json
import re
import sys
import unicodedata
from collections import Counter
from dataclasses import dataclass
from pathlib import Path

# GeoNames feature codes that represent city districts or non-active settlements.
EXCLUDED_FEATURE_CODES = {"PPLX", "PPLH", "PPLQ", "PPLW", "PPLCH", "PPLL"}
CAPITAL_FEATURE_CODES = {"PPLC"}

# Letters found in non-Russian Cyrillic languages (UK, BE, SR, KK, etc.).
NON_RUSSIAN_CYRILLIC = set("іїєґўјљњћђџәғқңөұүһІЇЄҐЎЈЉЊЋЂЏӘҒҚҢӨҰҮҺ")
RUSSIAN_CHARS_RE = re.compile(r"^[А-Яа-яЁё\s\-'.’ʼ()]+$")
CYRILLIC_RE = re.compile(r"[\u0400-\u04FF]")
ALLOWED_SCRIPT_RE = re.compile(
    r"^[A-Za-z\u00C0-\u024F\u1E00-\u1EFF\u0400-\u04FF\s\-'.’ʼʻ()]+$"
)
COUNTRY_RE = re.compile(r"^[A-Z]{2}$")


@dataclass(frozen=True)
class SeedCity:
    """City guaranteed to be included with canonical names and DB aliases."""

    country: str
    en: str
    ru: str
    aliases: tuple[str, ...] = ()
    match: tuple[str, ...] = ()


# Cities seeded from the existing CRM database.
# Keep legacy/typo spellings in `aliases` (not `match`) when they could
# collide with another city in the same country (e.g. "Rostov" vs "Rostov-on-Don").
SEED_CITIES: tuple[SeedCity, ...] = (
    # Belarus
    SeedCity("BY", "Minsk", "Минск"),
    SeedCity("BY", "Brest", "Брест"),
    SeedCity("BY", "Gomel", "Гомель", match=("Homyel", "Homyel'", "Homiel")),
    SeedCity("BY", "Grodno", "Гродно", match=("Hrodna",)),
    SeedCity("BY", "Mogilev", "Могилёв", match=("Mahilyow", "Mahiliou")),
    SeedCity("BY", "Vitebsk", "Витебск", match=("Vitsyebsk",)),
    SeedCity("BY", "Polotsk", "Полоцк", match=("Polatsk",)),
    # Poland
    SeedCity("PL", "Warsaw", "Варшава", match=("Warszawa",)),
    SeedCity("PL", "Krakow", "Краков", aliases=("Cracow",), match=("Kraków",)),
    SeedCity("PL", "Wroclaw", "Вроцлав", match=("Wrocław",)),
    SeedCity("PL", "Poznan", "Познань", match=("Poznań",)),
    SeedCity("PL", "Gdansk", "Гданьск", match=("Gdańsk",)),
    SeedCity("PL", "Katowice", "Катовице"),
    SeedCity("PL", "Bialystok", "Белосток", aliases=("Byalystok",), match=("Białystok",)),
    SeedCity("PL", "Marki", "Марки"),
    # Europe
    SeedCity("DE", "Berlin", "Берлин"),
    SeedCity("DE", "Homburg", "Хомбург"),
    SeedCity("ES", "Malaga", "Малага", match=("Málaga",)),
    SeedCity("BG", "Burgas", "Бургас"),
    SeedCity("CZ", "Prague", "Прага", match=("Praha",)),
    SeedCity("LT", "Vilnius", "Вильнюс"),
    SeedCity("EE", "Tallinn", "Таллин"),
    SeedCity("GB", "London", "Лондон"),
    # Georgia
    SeedCity("GE", "Tbilisi", "Тбилиси"),
    SeedCity("GE", "Batumi", "Батуми"),
    # Russia
    SeedCity("RU", "Moscow", "Москва"),
    SeedCity("RU", "Saint Petersburg", "Санкт-Петербург", aliases=("SPB",), match=("St. Petersburg",)),
    SeedCity("RU", "Rostov-on-Don", "Ростов-на-Дону", aliases=("Rostov",), match=("Rostov-na-Donu",)),
    SeedCity("RU", "Krasnoyarsk", "Красноярск"),
    SeedCity("RU", "Saratov", "Саратов"),
    # Middle East & Asia
    SeedCity("AE", "Dubai", "Дубай"),
    SeedCity("CN", "Chengdu", "Чэнду"),
    SeedCity("IN", "Siliguri", "Силигури"),
    # USA
    SeedCity("US", "Denver", "Денвер"),
    SeedCity("US", "Miami", "Майами"),
    SeedCity("US", "Boston", "Бостон"),
    SeedCity("US", "Sacramento", "Сакраменто", aliases=("Sacramento, CA",)),
)


def search_fold(text: str) -> str:
    """Fold text consistently with AssKick's CityCatalog searchFold helper."""
    text = text.lower().strip()
    text = text.replace("ł", "l").replace("ß", "ss").replace("ё", "е")
    normalized = unicodedata.normalize("NFKD", text)
    without_marks = "".join(
        ch for ch in normalized if unicodedata.category(ch) != "Mn"
    )
    return " ".join(without_marks.split())


def build_seed_index(seeds: tuple[SeedCity, ...]) -> dict[tuple[str, str], SeedCity]:
    """Map (country, folded_term) -> SeedCity for exact/match lookups."""
    index: dict[tuple[str, str], SeedCity] = {}
    for seed in seeds:
        for term in (seed.en, seed.ru, *seed.match):
            key = (seed.country, search_fold(term))
            if key[1]:
                index[key] = seed
    return index


def match_seed(
    country: str,
    name: str,
    en: str,
    raw_alts: list[str],
    seed_index: dict[tuple[str, str], SeedCity],
) -> tuple[SeedCity | None, int]:
    """Return (matching SeedCity, match_rank). Rank 2 = primary, 1 = alt, 0 = none."""
    for candidate in (en, name):
        folded = search_fold(candidate)
        if not folded:
            continue
        seed = seed_index.get((country, folded))
        if seed is not None:
            return seed, 2

    for alt in raw_alts:
        folded = search_fold(alt)
        if not folded:
            continue
        seed = seed_index.get((country, folded))
        if seed is not None:
            return seed, 1

    return None, 0


def pick_russian_name(candidates: list[str], fallback_en: str) -> tuple[str, bool]:
    """Select the best Russian Cyrillic candidate without language tags."""
    ru_strict = [
        item
        for item in candidates
        if CYRILLIC_RE.search(item)
        and not any(ch in NON_RUSSIAN_CYRILLIC for ch in item)
        and RUSSIAN_CHARS_RE.match(item)
    ]
    if ru_strict:
        plain = [item for item in ru_strict if "(" not in item and ")" not in item]
        return (plain[0] if plain else ru_strict[0]), True

    ru_any = [
        item
        for item in candidates
        if CYRILLIC_RE.search(item) and ALLOWED_SCRIPT_RE.match(item)
    ]
    if ru_any:
        plain = [item for item in ru_any if "(" not in item and ")" not in item]
        return (plain[0] if plain else ru_any[0]), True

    return fallback_en, False


def build_aliases(
    name: str,
    en: str,
    ru: str,
    raw_alts: list[str],
    aliases_mode: str,
    required_aliases: tuple[str, ...] = (),
) -> list[str]:
    """Build slim aliases plus mandatory seed aliases."""
    seen_folded = {search_fold(en)}
    if ru:
        seen_folded.add(search_fold(ru))

    aliases: list[str] = []

    def add_alias(raw: str, check_script: bool) -> None:
        item = raw.strip()
        if len(item) < 2 or len(item) > 60:
            return
        if check_script and not ALLOWED_SCRIPT_RE.match(item):
            return
        folded = search_fold(item)
        if not folded or folded in seen_folded:
            return
        seen_folded.add(folded)
        aliases.append(item)

    # Always keep explicit aliases from SEED_CITIES (even when --aliases none).
    for req in required_aliases:
        add_alias(req, check_script=False)

    if aliases_mode == "none":
        return aliases

    source = [name] if aliases_mode == "native" else [name, *raw_alts]
    for raw in source:
        add_alias(raw, check_script=True)

    return aliases


def parse_country_min_pop(raw: str | None) -> dict[str, int]:
    """Parse comma-separated COUNTRY:POP overrides."""
    overrides: dict[str, int] = {}
    if not raw:
        return overrides
    for pair in raw.split(","):
        pair = pair.strip()
        if not pair:
            continue
        code, value = pair.split(":", 1)
        code = code.strip().upper()
        if not COUNTRY_RE.match(code):
            raise ValueError(f"Invalid ISO alpha-2 country code: {code!r}")
        overrides[code] = int(value.strip())
    return overrides


def build_cities(
    input_path: Path,
    min_pop: int,
    country_min_pop: dict[str, int],
    include_sections: bool,
    include_capitals: bool,
    aliases_mode: str,
) -> tuple[list[dict], int, int, int, int]:
    """Read GeoNames TSV and return deduplicated city entries and counters."""
    seed_index = build_seed_index(SEED_CITIES)
    # key -> (match_rank, population, entry, has_ru)
    best_by_key: dict[tuple[str, str], tuple[int, int, dict, bool]] = {}
    matched_seed_keys: set[tuple[str, str]] = set()
    skipped_lines = 0

    with input_path.open("r", encoding="utf-8") as fh:
        for line in fh:
            if not line.strip() or line.startswith("#"):
                continue

            parts = line.rstrip("\r\n").split("\t")
            if len(parts) < 15:
                skipped_lines += 1
                continue

            feature_class = parts[6].strip()
            feature_code = parts[7].strip()
            country = parts[8].strip().upper()

            if feature_class != "P" or not COUNTRY_RE.match(country):
                continue
            if not include_sections and feature_code in EXCLUDED_FEATURE_CODES:
                continue

            try:
                population = int(parts[14].strip() or "0")
            except ValueError:
                continue

            name = parts[1].strip()
            raw_en = parts[2].strip() or name
            if not raw_en:
                continue

            raw_alts = [alt.strip() for alt in parts[3].split(",") if alt.strip()]
            seed, match_rank = match_seed(country, name, raw_en, raw_alts, seed_index)

            threshold = country_min_pop.get(country, min_pop)
            is_capital = include_capitals and feature_code in CAPITAL_FEATURE_CODES
            if seed is None and not is_capital and population < threshold:
                continue

            if seed is not None:
                en = seed.en
                ru = seed.ru
                has_ru = True
                required_aliases = seed.aliases
                key = (country, en.casefold())
                matched_seed_keys.add(key)
            else:
                en = raw_en
                ru, has_ru = pick_russian_name([name, *raw_alts], fallback_en=en)
                required_aliases = ()
                key = (country, en.casefold())

            aliases = build_aliases(
                name=name,
                en=en,
                ru=ru,
                raw_alts=raw_alts,
                aliases_mode=aliases_mode,
                required_aliases=required_aliases,
            )

            existing = best_by_key.get(key)
            score = (match_rank, population)
            if existing is None or score > (existing[0], existing[1]):
                best_by_key[key] = (
                    match_rank,
                    population,
                    {
                        "country": country,
                        "en": en,
                        "ru": ru,
                        "aliases": aliases,
                    },
                    has_ru,
                )

    # Fallback: add any seed city not present in the TSV dump.
    fallback_added = 0
    for seed in SEED_CITIES:
        key = (seed.country, seed.en.casefold())
        if key not in best_by_key:
            aliases = build_aliases(
                name=seed.en,
                en=seed.en,
                ru=seed.ru,
                raw_alts=[],
                aliases_mode="none",
                required_aliases=seed.aliases,
            )
            best_by_key[key] = (
                2,
                0,
                {
                    "country": seed.country,
                    "en": seed.en,
                    "ru": seed.ru,
                    "aliases": aliases,
                },
                True,
            )
            fallback_added += 1

    ordered = sorted(
        best_by_key.values(),
        key=lambda item: (item[2]["country"], item[2]["en"]),
    )
    entries = [item[2] for item in ordered]
    missing_ru_count = sum(1 for item in ordered if not item[3])
    return entries, missing_ru_count, skipped_lines, len(matched_seed_keys), fallback_added


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Build a slim AssKick cities.json from a GeoNames TSV dump."
    )
    parser.add_argument("input", type=Path, help="Path to GeoNames TSV file (e.g. cities15000.txt)")
    parser.add_argument(
        "-o",
        "--output",
        type=Path,
        default=Path("app/Resources/cities.json"),
        help="Output JSON path (default: cities.json)",
    )
    parser.add_argument(
        "--min-pop",
        type=int,
        default=500_000,
        help="Global minimum population cutoff (default: 500000)",
    )
    parser.add_argument(
        "--country-min-pop",
        type=str,
        default=None,
        help="Per-country overrides, e.g. PL:80000,BY:50000,LT:50000",
    )
    parser.add_argument(
        "--include-capitals",
        action="store_true",
        help="Always include country capitals (PPLC) regardless of population",
    )
    parser.add_argument(
        "--include-sections",
        action="store_true",
        help="Keep city sections/districts and inactive places (PPLX, PPLH, etc.)",
    )
    parser.add_argument(
        "--aliases",
        choices=("none", "native", "all"),
        default="native",
        help="Alias mode: none (en+ru + seed aliases), native (add col 1 if distinct), all (default: native)",
    )
    parser.add_argument(
        "--compact",
        action="store_true",
        help="Write minified JSON without indentation",
    )
    args = parser.parse_args()

    if not args.input.is_file():
        print(f"Input file not found: {args.input}", file=sys.stderr)
        return 1

    country_overrides = parse_country_min_pop(args.country_min_pop)
    entries, missing_ru, skipped, seed_matched, seed_fallback = build_cities(
        input_path=args.input,
        min_pop=args.min_pop,
        country_min_pop=country_overrides,
        include_sections=args.include_sections,
        include_capitals=args.include_capitals,
        aliases_mode=args.aliases,
    )

    indent = None if args.compact else 2
    separators = (",", ":") if args.compact else None
    payload = json.dumps(
        entries,
        ensure_ascii=False,
        indent=indent,
        separators=separators,
    )
    args.output.write_text(payload + "\n", encoding="utf-8")

    by_country = Counter(entry["country"] for entry in entries)
    alias_count = sum(len(entry["aliases"]) for entry in entries)
    size_kb = args.output.stat().st_size / 1024
    print(f"Saved: {args.output} ({size_kb:.1f} KB)")
    print(
        f"Cities: {len(entries)} | Aliases: {alias_count} | "
        f"Seed matched: {seed_matched}, fallback: {seed_fallback} | "
        f"Missing Cyrillic fallback->en: {missing_ru} | Skipped malformed lines: {skipped}"
    )
    print("Top countries:", ", ".join(f"{code}:{count}" for code, count in by_country.most_common(12)))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())