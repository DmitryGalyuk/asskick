# 031 — Split ContactChannelStrategy.swift into 3 cohesive files (zero behavior change)

## Goal
Token cost optimisation
Split `app/Sources/Services/ContactChannelStrategy.swift` (~33.8 KB) into 3 cohesive files (do **not** explode into per-platform microfiles) so protocol/model definitions, built-in strategies, and registry lookup can be read independently.

## Hard Constraints
- **Zero behavior change:** move code verbatim with minimal access-level adjustments if needed.
- **No drive-by changes.** Explicitly DO NOT:
  - change `HandleChannelStrategy` behavior (including `linkedin` returning `typeCode: "link"` for non-`/in/...` URLs);
  - change normalization, validation rules, deep links, formatting, or channel detection order.
- Do not modify `sql/`, `migrations/`, `Makefile`, `app/project.yml`, `app/Tests/`, or the live database.
- Do not scan `tasks/done/`, `migrations/archive/`, `migrations/done/`, or `app/Resources/cities.json`.

## Step 0 — Reconnaissance
1. Confirm `app/project.yml` covers `Sources/Services` via the `Sources` folder (already verified in task `028`).
2. Inspect types and boundaries:
   ```bash
   wc -l app/Sources/Services/ContactChannelStrategy.swift
   grep -n "// MARK:\|protocol \|struct \|enum \|final class \|class \|extension " app/Sources/Services/ContactChannelStrategy.swift
   ```

## Target Layout in `app/Sources/Services/`
- `ContactChannelStrategy.swift` — `ContactChannelStrategy` protocol, supporting models (`NormalizedChannelInput`, `ChannelCommand`, `DerivedChannelChip`, `ChannelValidationError`), `ChannelValidation`, and default protocol extension.
- `ContactChannelStrategies+BuiltIn.swift` — all built-in channel strategy implementations. *(If this single file exceeds ~24 KB, splitting into `ContactChannelStrategies+Messaging.swift` and `ContactChannelStrategies+WebAndSocial.swift` is acceptable — explain the choice in the report. Do not create 10+ tiny files.)*
- `ContactChannelRegistry.swift` — `ChannelRegistryDetection` and `ContactChannelRegistry`.

## Swift Access-Control Details
- Widen any `private` helpers or constants shared across the new files to `internal` (no `fileprivate` across files).
- Keep all types' `Sendable` / conformance declarations and default implementations verbatim.
- Give each new file only the `import` statements it needs.

## Verification (outside sandbox)
```bash
make test && make build && make verify-sign
```
Confirm:
1. All tests pass with exact parity (`86 → 86`, 0 failures, 0 newly skipped).
2. No new compiler warnings (only the 2 pre-existing `#SendableClosureCaptures` warnings in `InspectorStore.swift`).
3. Only `ContactChannelStrategy.swift`, `ContactChannelStrategies+*.swift`, and `ContactChannelRegistry.swift` under `app/Sources/Services/` were created or modified.
4. Record sizes: `ls -lh app/Sources/Services/ContactChannel*.swift`.

## Report Format
- Table of created/modified files with sizes (bytes and lines).
- Complete list of symbols whose visibility changed (`private` → `internal`).
- Verification summary of `make test && make build && make verify-sign` (`86 → 86` tests, warning check).
- Explicit confirmation that no strategy/validation/detection behavior changed.
- Any follow-up bugs/cleanups spotted along the way listed in the report only — do not fix them here.
