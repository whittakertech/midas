# Changelog
All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/).

---

## [0.6.0] - 2026-12-11

### Changed

- **BREAKING: owned ledger accounts are now unique per role, not per kind.**
  `Ledger::Account` gains `owner_role` (string, limit 64): required and
  immutable on owned accounts (`Poly::Role`, `poly_role :owner, immutable:
  true, if: :owned?`), absent on system accounts. The `kind` uniqueness
  validation for owned accounts is replaced by `owner_role` uniqueness scoped to
  `(owner_type, owner_id, currency_code)`, and the database index
  `index_ledger_accounts_on_owner_kind_currency` is replaced by a unique index
  on `(owner_type, owner_id, owner_role, currency_code)`. System accounts keep
  their slug rules and the partial `(slug, currency_code)` index. One owner can
  now hold several accounts of the same kind and currency, told apart by role
  (e.g. `print_credit` and `gift_card`). **Upgrade:** install and run the new
  migration; it backfills `owner_role = kind` for existing owned rows, so they
  stay unique and valid. Code that creates owned accounts directly must pass
  `owner_role:`. Rolling the migration back fails if an owner holds two accounts
  of one kind and currency under different roles.
- Requires `poly ~> 1.4` (was `~> 1.3`), for `poly_role`'s new `if:` option.

### Added

- `WhittakerTech::Midas::Accountable` host concern, mirroring `Bankable`:
  `has_account :name, kind:` defines a role-scoped `name_accounts` association
  and a find-or-create `name_account(currency_code)` accessor with the same
  bounded `RecordNotUnique` retry `Account.suspense_for` uses. Including it adds
  `midas_ledger_accounts` (`dependent: :restrict_with_error`).
- `Ledger::Account#owned?`.
- Needed by hellodancerrails, for a gift card balance alongside print credit
  on one customer.

## [0.5.1] - 2026-12-09

### Fixed

- `RenameWtMidasCoinsToMidasCoins` (20260219150000) no longer fails on a fresh
  install. It now runs only when the legacy `wt_midas_coins` table exists (and
  renames each legacy index only if present); on a new app, where
  `CreateMidasCoins` already builds `midas_coins`, it is a no-op. `down` is a
  no-op. Added a migration-replay spec (`spec/db/migration_replay_spec.rb`)
  that runs the engine migrations from an empty database on every CI cell, and
  against PostgreSQL when `MIDAS_REPLAY_DATABASE_URL` is set.
- `Coin::Allocation#price` now applies `rounding_policy` to the exact quotient.
  It previously divided Integer by Integer, which floored before the policy ran,
  so `:round`, `:ceil` and `:bankers` were no-ops whenever the division was
  inexact. **Behaviour change: results differ for inexact divisions** (for
  example `Coin.value(10_000, 'USD').allocate(per: 6, rounding_policy: :ceil).price(qty: 2)`
  is now $33.34, not $33.33, and `price(qty: 1)` now equals `value`). Exact
  divisions and `:floor` are unchanged. Downstream callers (e.g. billing) that
  priced inexact quantities may see different totals. Computed with `Rational`,
  so `:bankers` ties are exact. Float `qty`/divisors are converted via their
  decimal string (`0.1` is one tenth), so `:floor`/`:ceil` do not tip over a
  boundary on binary-float error. A zero divisor (`0` or `0.0`) is rejected at
  construction (`TypeError`); an Infinity divisor raises `FloatDomainError` from
  `#price` and `#value` (`#value` used to return a zero-valued coin).

## [0.5.0] - 2026-08-22

### Changed

- **Lowered the supported Rails floor from `>= 7.1.5.2` to `>= 6.1`**, and the
  Poly dependency from `~> 1.0` to `~> 1.3` (the release that lowered Poly's own
  ActiveRecord floor). The previous pin was an end-of-life policy choice, not a
  technical constraint. Lowered so hellodancerrails (Rails 6.1.7.10 / Ruby
  3.3.11) can adopt `Coin`.
- `Ledger::Account#kind` and `Ledger::Posting#direction` now declare their enums
  version-conditionally. Rails 7.1+ keeps today's exact behaviour
  (`enum :name, values, validate: true`); Rails 6.1, which has neither the
  positional form nor `validate:`, uses `enum name: values`. **Behavioural
  difference on 6.1:** assigning an unknown value raises `ArgumentError` at
  assignment time instead of producing a validation error — stricter, never
  looser. The value maps are now exposed as `Account::KINDS` and
  `Posting::DIRECTIONS`.
- All bundled migrations now declare `ActiveRecord::Migration[6.1]` instead of
  `[8.0]`, since 6.1 cannot parse a newer compatibility version. For Midas's
  supported adapters this is immaterial: the only 6.1-vs-7.0 difference that
  would reach these tables is `datetime` precision, and PostgreSQL's plain
  `timestamp` is already microsecond-precision while SQLite treats precision as
  advisory. Existing installations are unaffected — their migrations have
  already run.
- CI gains a Rails version axis (`RAILS_VERSION`: 7.1, 7.2, 8.x, plus a 6.1 cell
  pinned to Ruby 3.3) and splits RuboCop into its own job, since lint is
  version-independent.

### Fixed

- `spec/dummy` could only boot on Rails 7.1+. It now supports the full declared
  window: `config.autoload_lib` (7.1+), `config.enable_reloading` (7.1+, vs
  `cache_classes`), `config.action_dispatch.show_exceptions` (symbol in 7.1+,
  boolean in 6.1), `config.action_controller.raise_on_missing_callback_actions`
  (7.1+) and `primary_abstract_class` (7.0+) are all version-guarded.
  `spec/rails_helper.rb` falls back from rspec-rails's `fixture_paths` to
  `fixture_path` when the underlying ActiveRecord predates 7.1.
- `rspec-rails` development dependency relaxed from `~> 7.0` to `>= 6.1`; 7.x
  cannot resolve against Rails 6.1.
- `lib/whittaker_tech/midas/version.rb` tripped `Style/OneClassPerFile`, which is
  mutually exclusive with this repo's `Style/ClassAndModuleChildren: compact`
  setting. Resolved with a scoped disable and a note. (Surfaced now because
  `AllCops: NewCops: enable` plus an unpinned `rubocop` means new cops activate
  on release — pinning the lint toolchain, as Poly does, would make this
  reproducible.)

### Development

- The 6.1 bundle lane pins `concurrent-ruby < 1.3.5` (1.3.5 dropped the implicit
  `require 'logger'` that ActiveSupport 6.1 relies on) and `sqlite3 ~> 1.4`
  (6.1's SQLite3Adapter requires it; sqlite3 2.x needs Rails 7.2+). Both are
  Gemfile-only; neither is a runtime requirement of the gem.

---

## [0.4.1] - 2026-07-15

### Fixed

- `Midas::Engine`'s `midas.helpers` initializer registered
  `ActiveSupport.on_load(:action_view) { include WhittakerTech::Midas::FormHelper }`,
  relying on Zeitwerk to resolve the constant. On a Rails 8 host,
  `ActionView::Base` is typically already loaded by the time this
  initializer runs, so `on_load` fires immediately -- before this engine's
  own autoload paths are guaranteed ready -- raising
  `NameError: uninitialized constant WhittakerTech::Midas::FormHelper` on
  boot. Fixed by requiring the helper file directly instead of relying on
  autoload timing. Discovered while mounting Midas into Subscribify (T0).

## [0.4.0] - 2026-07-13

### Added

- Added **Midas::Ledger** — additive double-entry bookkeeping alongside the existing `Coin`/
  `Bankable` system (not a replacement; simple stored values keep using `has_coin`/`has_coins`
  as before):
  - **Ledger::Account** — a chart-of-accounts entry. Either a system account (no owner — e.g. a
    per-currency suspense or revenue account, disambiguated by `slug`) or an owned account
    (polymorphic `owner`, e.g. a Customer), scoped uniquely per `(owner, kind, currency)` or
    `(slug, currency)`. `kind` is one of `asset`, `liability`, `equity`, `revenue`, `expense`, or
    `suspense`. `Account.suspense_for(currency_code)` finds-or-creates the per-currency suspense
    account, retried once against the concurrent-creation race its partial unique index guards
    against. `#balance` returns the raw debit-normal balance.
  - **Ledger::Entry** — a balanced double-entry transaction. `Entry.record!(currency_code:,
    occurred_at:, lines:, source: nil, memo: nil)` is the only sanctioned way to build one —
    it constructs the entry, then each posting, then each posting's Coin (sequentially, since
    Coin requires an already-persisted `resource` — the same constraint `Exchange`/`Converter`
    already has), then finalizes: reloads postings and validates balance, single currency,
    positive amounts, and at-least-one line, stamping `finalized_at` only if valid. Entries (and
    their Postings) are immutable after creation, enforced the same way as `Exchange`.
  - **Ledger::Posting** — one debit or credit line within an Entry. Reuses `Coin` via `Bankable`
    (`has_coin :amount`) for presentation/conversion parity with the rest of the engine, while
    denormalizing `currency_minor` onto the row itself, since that's the field balance/report
    queries actually read. Postings on an already-finalized Entry reject any further add or
    remove, raising `Ledger::UnbalancedEntryError`.
  - Monthly partitioning of `midas_ledger_postings`, a DB-level balance-invariant backstop,
    reclassification tooling/aging alerts for suspense balances, multi-currency entries, and
    Subscribify usage-metering ingestion are deliberately out of scope for this release.

## [0.3.0] - 2026-07-08

### Breaking Changes

- Removed deprecated shims `Coin#resource_label`, `Coin#resource_label=`, and `Coin.for_label` (all
  previously scheduled for removal in `0.3.0` — see `[0.2.0]` Deprecations). Use `resource_role`
  directly and `Coin.for_role`.

### Added

- Implemented live currency conversion: `Coin#convert_to(currency_code, at: nil, using: nil)`
  (aliased `Coin#exchange_to`), provider-agnostic via a new adapter,
  **Coin::Converter::BankProvider**, which wraps `Money.default_bank` by default.
- Added **Exchange**, an immutable audit-log model recording every conversion (`from`/`to` Coins via
  the standard `has_coins :from, :to` Bankable DSL, plus `rate`, `source`, and `at`). Write-only —
  never read back to resolve future conversions.
- Implemented `Coin#format(to:)`, performing a live conversion (and Exchange audit write) before
  formatting.
- Wired up `Bankable`'s `#{name}_in(currency_code)` sugar (e.g. `product.price_in('EUR')`), built on
  `convert_to`.
- Passing a historical `at:` against a provider that doesn't support it (the default `BankProvider`
  has no historical capability) now raises `ArgumentError` instead of silently ignoring it.

### Notes

- `at:` defaults to `nil` (meaning "now") rather than `Time.current` — a signature detail invisible
  to every prior caller, since `convert_to`/`format(to:)` previously always raised
  `NotImplementedError` unconditionally. No existing caller could have depended on the old behavior.
- Regulatory per-jurisdiction rounding and reading `Exchange` history back as a rate cache remain
  out of scope.

---

## [0.2.0] - 2026-02-19

### Breaking Changes

- Renamed table `wt_midas_coins` → `midas_coins` (align with doctrine table prefix convention).
  Run migration `20260219150000_rename_wt_midas_coins_to_midas_coins.rb`.
- Renamed `resource_label` column to `resource_role` in `midas_coins`.
  Run the bundled migration `20260219120000_rename_resource_label_to_resource_role_in_wt_midas_coins.rb`.
- Polymorphic role semantics now delegated to the `Poly::Role` mixin via `poly ~> 1.0`.
- `Coin.for_label` scope renamed to `Coin.for_role` (deprecated alias provided).

### Added

- Introduced **Coin::Allocation**, a non-persisted value object for per-unit pricing and sub-minor calculations.
- Introduced **Coin::Parser**, a dedicated coercion layer for converting Money, Numeric, and String inputs into Coins.
- Added **Coin::Presenter**, a token-based, `strftime`-style formatting system for human-safe monetary rendering.
- Added **Coin::Bidi**, providing Unicode bidirectional isolation for safe LTR/RTL currency display.
- Added configurable **rounding policies** with explicit, test-covered behavior and developer warnings.
- Added dynamic `divide_*` helpers generated from rounding policy definitions.
- `WhittakerTech::Midas::Deprecation` — configurable deprecation manager (`:warn`, `:raise`, `:silence`).
- Deprecated shims: `Coin#resource_label`, `Coin#resource_label=`, `Coin.for_label` — all emit
  deprecation warnings and delegate to their `_role` counterparts.
- `WhittakerTech::Midas.deprecation_behavior` config accessor (default `:warn`).
- `WhittakerTech::Midas.reset_configuration!` utility for test teardown.

### Changed

- Clarified the responsibility boundaries between arithmetic, parsing, allocation, and presentation.
- Enforced immutability across Coin arithmetic and allocation operations.
- Refined table-naming logic to support optional PostgreSQL schema namespaces while preserving SQLite compatibility.

### Deprecations

- `Coin#resource_label` / `Coin#resource_label=` — use `resource_role` directly.
- `Coin.for_label(label)` — use `Coin.for_role(label)`.
- All deprecated APIs will be removed in `0.3.0`.

### Notes

- Currency conversion remains intentionally unimplemented; placeholder logic is excluded from coverage until finalized.
- Test coverage intentionally reflects implemented behavior (99%+), avoiding speculative or misleading tests.

### Deferred

- Placeholder currency conversion logic (explicitly unimplemented).

---

## [0.1.1] – 2025-12-04

### Added

- Added `whittaker_tech:midas:install` Rails generator to install migrations.
- Added namespaced Rake task `midas:install:migrations` for copying engine migrations.
- Added timestamped migration copy logic using sequential UTC offsets.
- Added `rake_tasks` loader to the `WhittakerTech::Midas::Engine` class so Rake tasks automatically load.

### Changed

- Updated README installation instructions to use  
  `bin/rails whittaker_tech:midas:install`  
  instead of `railties:install:migrations`.

### Fixed

- Ensured migrations copy correctly even when multiple files are present, avoiding same-second timestamp collisions.

---

## [0.1.0] – 2025-12-01

### Added

- Initial release of **WhittakerTech Midas**, a Rails Engine providing a unified monetary value system.
- Introduced the **Coin** model for polymorphic monetary storage.
- Added **Bankable** concern for monetizing arbitrary ActiveRecord models.
- Added **FormHelper** (`money_field`, etc.) for view-level currency inputs.
- Added Money gem integration for currency representation and formatting.
- Added isolated Rails engine structure with namespacing under `WhittakerTech::Midas`.
- Added default engine assets, helpers, controller base class, and directory structure.
- Included initial database migrations for monetary storage.
- Added documentation scaffold (`mkdocs.yml`) and repo metadata (.rspec, rubocop config, CI workflows).

---

If you’re reading this, thank you for choosing WhittakerTech Midas.
