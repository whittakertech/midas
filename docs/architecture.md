# Architecture

Midas replaces the scattered-columns anti-pattern with a single polymorphic
ledger. Every monetary value in your application — regardless of which model
owns it — is stored as a `Coin` record.

---

## The problem Midas solves

The conventional Rails approach is to add per-attribute currency columns to
every model that needs money:

```ruby
# ❌ Schema bloat — each monetary attribute doubles your columns
add_column :products,  :price_cents,        :integer
add_column :products,  :price_currency,     :string
add_column :invoices,  :subtotal_cents,     :integer
add_column :invoices,  :subtotal_currency,  :string
add_column :invoices,  :tax_cents,          :integer
add_column :invoices,  :tax_currency,       :string
# ...repeated across dozens of models
```

Consequences:

- Schema migrations needed for every new monetary attribute
- Rounding and conversion logic duplicated across models
- No single place to enforce currency rules or add audit hooks
- Currency columns crowd schema views and make queries harder to read

---

## The Midas solution: one table

```ruby
# ✅ One table, unlimited monetary attributes on any model
create_table :midas_coins do |t|
  t.references :resource, polymorphic: true, null: false
  t.string  :resource_role,   null: false, limit: 64  # "price", "tax", "deposit"
  t.string  :currency_code,   null: false, limit: 3   # "USD", "EUR", "JPY"
  t.bigint  :currency_minor,  null: false              # integer minor units (cents)
end
```

A unique index on `[resource_id, resource_type, resource_role]` ensures one
Coin per attribute per record.

### Database schema

```
┌──────────────────────────────────────────┐
│              midas_coins                 │
├──────────────────────────────────────────┤
│ id             BIGINT        PK          │
│ resource_type  VARCHAR       ─┐          │
│ resource_id    BIGINT        ─┤ Polymorphic
│ resource_role  VARCHAR(64)   ─┘          │
│ currency_code  VARCHAR(3)                │
│ currency_minor BIGINT                    │
│ created_at     TIMESTAMP                 │
│ updated_at     TIMESTAMP                 │
└────────────────┬─────────────────────────┘
                 │ has_many :midas_coins, as: :resource
       ┌─────────┴──────────┐
       │   Any model with   │
       │     Bankable       │
       └────────────────────┘
```

---

## Core components

```
WhittakerTech::Midas
│
├── Coin                         ← persisted ActiveRecord model
│   ├── Coin::Arithmetic         ← immutable math (+, -, *, /, %, negate)
│   ├── Coin::Bidi               ← Unicode RTL/LTR isolation
│   ├── Coin::Converter          ← live rates + Exchange audit trail
│   │   └── Coin::Converter::BankProvider  ← default adapter around Money.default_bank
│   ├── Coin::Presenter          ← strftime-like formatting grammar
│   ├── Coin::Parser             ← input coercion (Money / Numeric / String → Coin)
│   └── Coin::Allocation         ← per-unit pricing value object
│
├── Exchange                     ← persisted audit log for conversions (Bankable host)
│
├── Bankable                     ← concern: has_coin / has_coins DSL
│
├── Ledger                       ← additive double-entry bookkeeping (0.4.0+)
│   ├── Ledger::Account          ← chart-of-accounts entry (system, or owned and role-scoped)
│   ├── Ledger::Entry            ← balanced transaction; .record! is the sole write path
│   └── Ledger::Posting          ← one debit/credit line (Bankable host for its amount)
│
└── FormHelper / JS controller   ← bank-style currency input field
```

---

## Coin — the canonical value

`Coin` is an ActiveRecord model, but it behaves like a value object:

- **Identity** = `currency_code` + `currency_minor` (not the database `id`)
- **Immutable by convention** — arithmetic operations return new frozen Coins
- **No sub-minor units** — `currency_minor` is always an integer (cents, not
  fractions of cents)
- **No embedded logic** — formatting, pricing, and conversion live in
  separate modules

### Field semantics

| Field            | Type    | Notes                                              |
|------------------|---------|----------------------------------------------------|
| `resource_type`  | String  | Polymorphic owner class name, e.g. `"Product"`     |
| `resource_id`    | Integer | Polymorphic owner primary key                      |
| `resource_role`  | String  | Attribute name, e.g. `"price"`. Unique per resource. |
| `currency_code`  | String  | ISO 4217 3-letter code. Stored uppercase.          |
| `currency_minor` | Integer | Amount in minor units (e.g. cents for USD)         |

---

## Module breakdown

### Arithmetic

```
Coin::Arithmetic
```

All arithmetic is **exact, integer arithmetic** on minor units. No floating
point arithmetic is performed on stored values; however, division uses floating
point internally before applying a rounding policy to produce an integer result.

| Operation | Policy required? | Notes                              |
|-----------|------------------|------------------------------------|
| `+`       | No               | Currency must match                |
| `-`       | No               | Currency must match                |
| `*`       | No               | Multiplier must be Integer         |
| `%`       | No               | Remainder after integer division   |
| `negate`  | No               | Sign reversal                      |
| `divide`  | **Yes**          | Returns rounded Coin               |

Division is the only operation that can produce a non-integer result when
dividing integer minor units. A **rounding policy** resolves this:

| Policy    | Behaviour                          |
|-----------|------------------------------------|
| `:round`  | Half-up (standard commercial)      |
| `:ceil`   | Always rounds up                   |
| `:floor`  | Always rounds down (truncates)     |
| `:bankers`| Round half-to-even (IEEE 754)      |

Convenience methods are generated for each policy:

```ruby
coin.divide_round(3)   # divide with :round policy
coin.divide_ceil(3)    # divide with :ceil policy
coin.divide_floor(3)
coin.divide_bankers(3)
```

### Presenter

```
Coin::Presenter
```

A strftime-like grammar for rendering Coins as strings. Pure — no mutation,
rounding, or conversion.

| Token | Renders                                |
|-------|----------------------------------------|
| `%t`  | Formatted total (symbol + amount)      |
| `%m`  | Raw minor units integer                |
| `%M`  | Major units as decimal string          |
| `%c`  | ISO currency code                      |
| `%s`  | Currency symbol                        |
| `%n`  | Number only (symbol stripped)          |
| `%u`  | Custom units label (option: `units:`)  |
| `%p`  | Custom per-exact label                 |
| `%~`  | Approximate marker (`≈` or empty)      |
| `%%`  | Literal `%`                            |

```ruby
coin = Coin.value(2999, 'USD')
coin.present('%s%M')           # => "$29.99"
coin.present('%t (%c)')        # => "$29.99 (USD)"
coin.present('%~%t', approx: true)  # => "≈$29.99"
coin.present('%M %u', units: 'kg')  # => "29.99 kg"
```

### Parser

```
Coin::Parser
```

Coerces input of any supported type into a Coin. The `Coin.parse` class
method delegates here.

| Input type  | Semantic                                        |
|-------------|--------------------------------------------------|
| `Coin`      | Returned unchanged                               |
| `Money`     | `money.cents` + `money.currency.iso_code`        |
| `Numeric`   | Treated as **major** units; requires currency    |
| `String`    | Strips non-numeric chars; requires currency or embedded symbol |

```ruby
Coin.parse(29.99, currency_code: 'USD')    # => Coin(2999 USD)
Coin.parse(Money.new(2999, 'USD'))         # => Coin(2999 USD)
Coin.parse('$29.99')                       # => Coin(2999 USD)
```

### Allocation

```
Coin::Allocation
```

A non-persisted value object for per-unit pricing. Created via
`coin.allocate(per:, rounding_policy:)`.

```ruby
bulk = Coin.value(10_000, 'USD')   # $100.00 for 6 items
alloc = bulk.allocate(per: 6, rounding_policy: :ceil)

alloc.value          # => Coin($16.67) — per-unit cost
alloc.price(qty: 2)  # => Coin($33.34) — total for 2 units
```

### Bidi

```
Coin::Bidi
```

Wraps currency strings in Unicode directional-isolate marks (U+2066 LRI,
U+2067 RLI, U+2069 PDI) to prevent the Unicode Bidirectional Algorithm from
reordering symbol + number sequences in RTL UIs (Arabic, Hebrew, etc.).

Direction defaults to LTR for all currencies. Override per-currency:

```ruby
WhittakerTech::Midas.currency_directions['ILS'] = :rtl
WhittakerTech::Midas.currency_directions['AED'] = :rtl
```

### Converter

`Coin::Converter` implements live currency conversion, provider-agnostic by
design. `#convert_to(currency_code, at: nil, using: nil)` (aliased
`#exchange_to`) resolves a provider — by default `Coin::Converter::BankProvider`,
a thin adapter wrapping `Money.default_bank` — and asks it to exchange the
coin's amount into the target currency.

Every conversion writes an immutable `Exchange` record: a `Bankable` host
(same `has_coins :from, :to` DSL used by every other Bankable model) owning a
copy of the source value (`from`) and the converted result (`to`), plus
`rate`, `source` (the provider name), and `at` (timestamp). `Exchange` is a
write-only audit log — `convert_to` never reads prior `Exchange` rows back
to resolve a rate, it always asks the provider fresh. This mirrors Midas's
"immutable postings" ledger philosophy elsewhere: `Exchange` blocks updates
to its own columns (`ActiveRecord::ReadOnlyRecord`) after creation, though
destroy is still allowed.

Passing `at:` (a historical timestamp) requires a provider implementing
`#exchange_at(money, currency_code, at:)`; the default `BankProvider` does
not, so a non-nil `at:` against the default provider raises `ArgumentError`.
`Bankable#{name}_in(currency_code)` and `Coin#format(to:)` are both built on
`convert_to`, so they carry the same audit-write and historical-rate rules.

Regulatory per-jurisdiction rounding remains out of scope.

---

## Bankable concern

`Bankable` is an `ActiveSupport::Concern` that wires the Coin ledger into any
ActiveRecord model.

When you call `has_coin :price`, Bankable:

1. Creates a scoped `has_one :price_coin` association (filters on `resource_role: "price"`)
2. Defines `price`, `price_amount`, `price_format`, and `set_price` instance methods
3. The parent model gets `has_many :midas_coins` for accessing all its coins together

```ruby
class Invoice < ApplicationRecord
  include WhittakerTech::Midas::Bankable

  has_coins :subtotal, :tax, :total
end
```

### Amount coercion in `set_*`

`set_price(amount:, currency_code:)` accepts three input forms:

| Input      | Meaning                                |
|------------|----------------------------------------|
| `Money`    | Minor units taken directly from `.cents` |
| `Integer`  | Treated as minor units                 |
| `Float`/`Numeric` | Treated as major units; scaled by `10 ** decimals_for(iso)` |

---

## Ledger — additive double-entry bookkeeping (0.4.0+, Phase 1)

`Ledger` lives alongside Coin/Bankable, not in place of it. Most monetary attributes should keep
using `has_coin`/`has_coins`; `Ledger` exists for consumers that need a full, audited double-entry
trail — accounts, balanced transactions, and immutable postings.

```
Ledger::Account  ──has_many──▶  Ledger::Posting  ◀──belongs_to──  Ledger::Entry
                                       │
                                  has_coin :amount
                                       │
                                       ▼
                                     Coin
```

### Account

Either a **system account** (no `owner` — a per-currency singleton like suspense or revenue,
disambiguated by `slug`) or an **owned account** (polymorphic `owner`, e.g. a Customer).
Owned accounts carry a required, immutable `owner_role` (`Poly::Role`; since 0.6.0) and are unique
per `(owner_type, owner_id, owner_role, currency_code)`, so an owner can hold several accounts of
the same kind and currency, e.g. `print_credit` and `gift_card`. System accounts carry no role and
are unique per `(slug, currency_code)`. Both match DB-level unique indexes (the system one is
partial, `WHERE owner_id IS NULL`). Before 0.6.0 owned accounts were unique per `kind` instead.

Hosts declare roles with the `Accountable` concern, mirroring `Bankable`:
`has_account :gift_card, kind: :liability` defines `gift_card_accounts` (role-scoped has_many) and
`gift_card_account(currency_code)`, a find-or-create accessor with the same bounded
`RecordNotUnique` retry as `suspense_for`.

`kind`: `asset`, `liability`, `equity`, `revenue`, `expense`, `suspense`.

`Account.suspense_for(currency_code)` find-or-creates the per-currency suspense account, with a
bounded retry against the concurrent-creation race the partial unique index guards against.
`#balance` returns the raw debit-normal balance (`sum(debits) - sum(credits)`), reading the
denormalized `currency_minor` column directly (not joining Coin) and counting only postings on
**finalized** entries.

### Entry — the sole write path is `record!`

`Entry.record!(currency_code:, occurred_at:, lines:, source: nil, memo: nil)` is the only
sanctioned way to build an Entry. It:

1. Creates the Entry
2. Creates each Posting, then attaches its Coin via `set_amount` — **sequentially**, because Coin
   requires an already-persisted `resource` before it can attach (the same constraint
   `Exchange`/`Converter` already has — see above)
3. Calls a private `finalize!`, which reloads postings fresh from the DB and validates, in a
   `:finalize` validation context: balance (debits == credits), single currency, positive
   amounts, and at-least-one posting
4. Only if valid, stamps `finalized_at` (via `update_column`, deliberately bypassing the
   immutability guard — this is the one sanctioned internal state transition)

Any failure rolls the whole transaction back.

**Why not just recheck balance after every Posting write?** That was the original design, and it
doesn't work: because Coin/Posting/Entry must persist in that sequential order, a naive
post-write balance check would false-positive on the very first posting of every legitimate
multi-line entry (a single posting is never balanced by itself). Instead, Entry tracks a
`finalized_at` state flag. Postings on an already-finalized Entry reject any `create`, `destroy`,
or `set_amount` call outright — raising `Ledger::UnbalancedEntryError` — rather than relying on
re-deriving balance state on every write.

### Posting — Coin reuse, denormalized for queries

`Posting` `include`s `Bankable` and does `has_coin :amount`, exactly like `Exchange` does for
`from`/`to` — giving it `amount`, `amount_format`, `amount_in`, and conversion parity with the
rest of the engine "for free". But balance/report queries don't read the Coin: `currency_minor`
is **denormalized** directly onto the posting row, kept in sync by an override of `set_amount`
(which must `alias` the original method rather than call `super` — `Bankable`'s `has_coin` defines
`set_amount` directly on the includer class via `define_method`, not through a separate module in
the ancestor chain, so there's no ancestor for `super` to reach).

The denormalization matters for the deferred Phase 2 (below): if the amount only lived on the
joined `midas_coins` row, partitioning `midas_ledger_postings` wouldn't speed up any query that
also needs the amount, since Coin is a separate, unpartitioned table shared with every other
Bankable consumer.

### Suspense accounts and reclassification

Out-of-order external events (e.g. a refund webhook arriving before its charge) post against
`Account.suspense_for(currency_code)`. Reclassification, once the missing counterpart arrives, is
**not a mutation** — Entries are immutable — it's simply a second balanced Entry that debits
suspense and credits the now-known correct account.

### Deferred (Phase 2 / Phase 3)

- Monthly range partitioning of `midas_ledger_postings` by `occurred_at`, plus a DB-level
  balance-invariant backstop (a deferred constraint trigger)
- Reclassification tooling/UI and suspense aging alerts
- Multi-currency entries (recording both legs of an FX conversion as postings, not just the
  converted total — Entries are single-currency in Phase 1)
- Subscribify usage-metering ingestion (aggregated usage line items turned into balanced Entries)

---

## FormHelper and Stimulus controller

`midas_currency_field` renders a three-part field group:

```html
<div data-controller="midas-currency"
     data-midas-currency-currency-value="USD"
     data-midas-currency-decimals-value="2">
  <!-- Visible display input (formatted major units) -->
  <input data-midas-currency-target="display" type="text" />
  <!-- Hidden field that holds minor units (submitted with form) -->
  <input data-midas-currency-target="hidden" type="hidden" name="product[price_minor]" />
  <!-- Hidden field for the currency code -->
  <input type="hidden" name="product[price_currency]" value="USD" />
</div>
```

**Bank-style typing:** digits accumulate from the right. Typing `1`, `2`,
`3`, `4` displays `0.01 → 0.12 → 1.23 → 12.34`. Backspace removes the last
digit.

---

## Configuration

### `table_namespace` — PostgreSQL schema namespacing

```ruby
# config/initializers/midas.rb
WhittakerTech::Midas.table_namespace = 'finance'
# => table becomes finance.coins
```

Requires PostgreSQL. Creates the table as `<namespace>.coins` inside the
named schema.

### `currency_directions` — RTL support

```ruby
WhittakerTech::Midas.currency_directions['ILS'] = :rtl
WhittakerTech::Midas.currency_directions['AED'] = :rtl
```

### I18n — decimal places and symbols

```yaml
# config/locales/midas.en.yml
en:
  midas:
    ui:
      defaults:
        decimal_count: 2
      currencies:
        JPY:
          decimal_count: 0
        BTC:
          decimal_count: 8
```

---

## Design principles

### Immutability

Every `Coin` operation that returns a value returns a **new, frozen Coin**.
The receiver is never mutated. This makes Coins safe to pass across service
boundaries and cache without defensive copying.

### Closure

Arithmetic operations are closed over Coin — they always return a Coin, never
a raw integer or float. This prevents accidental loss of currency context.

### No sub-minor units

`currency_minor` is always an integer. There are no fractions of cents stored
anywhere. Division applies a rounding policy before creating the result Coin.

### Separation of concerns

Each module has one job:

- **Arithmetic** — math
- **Presenter** — display strings
- **Parser** — input coercion
- **Allocation** — per-unit pricing
- **Bidi** — RTL/LTR isolation
- **Converter** — live exchange rates + Exchange audit log
