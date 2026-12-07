# Modcheck

[![Hex.pm](https://img.shields.io/hexpm/v/modcheck.svg)](https://hex.pm/packages/modcheck)
[![Hex Docs](https://img.shields.io/badge/hex-docs-lightgreen.svg)](https://hexdocs.pm/modcheck/)
[![Total Downloads](https://img.shields.io/hexpm/dt/modcheck.svg)](https://hex.pm/packages/modcheck)
[![License](https://img.shields.io/hexpm/l/modcheck.svg)](https://github.com/untangledev/modcheck/blob/main/LICENSE)

Production-grade UK bank account modulus checking in Elixir, implementing the
official [Vocalink (Pay.UK) UK Modulus Checking Specification](https://www.vocalink.com/tools/modulus-checking/)
(**v9.20**, 4 November 2026).

## Features

- **100% Vocalink v9.20 compliant**: implements `MOD10`, `MOD11`, `DBLAL` (Double Alternate),
  all **14 Vocalink exceptions** (1–14), and passes all **34 official Vocalink test cases**.
- **Nonstandard account normalisation** (Section 2.1.2): supports 6-digit and 7-digit
  zero-padding, 9-digit Santander (formerly Alliance & Leicester), and 10-digit
  NatWest (including `XX-XXXXXXXX` hyphenation), Co-Operative Bank, and Leeds Building Society.
- **Zero runtime dependencies**: pure Elixir + OTP standard library.
- **Blazing-fast lock-free lookups**: compiles `VALACDOS.txt` and `SCSUBTAB.txt` into
  `:persistent_term` with `O(log N)` binary search over disjoint sort-code ranges
  (at most 10 comparisons, zero process copying).
- **Rich audit trail**: `Modcheck.check/3` returns a structured `%Modcheck.Result{}`
  detailing normalised inputs, check reason (`:passed`, `:failed`, `:no_modulus_check`,
  `:foreign_currency_account`), and every check step (`%Modcheck.CheckDetail{}`).
- **Hot-reloadable & isolated tables**: bundle the latest official tables in `priv/vocalink/`,
  override paths via application config, hot-reload at runtime with `Modcheck.reload_tables/1`,
  or pass an isolated `%Modcheck.Table{}` per call for side-by-side version testing.
- **Built-in updater**: run `mix modcheck.update` to download and validate fresh official
  `VALACDOS.txt` and `SCSUBTAB.txt` files directly from Vocalink.

## Installation

Add `modcheck` to your list of dependencies in `mix.exs`:

```elixir
def deps do
  [
    {:modcheck, "~> 0.1.0"}
  ]
end
```

## Usage

### Simple boolean check

```elixir
Modcheck.valid?("08-99-99", "66374958")
#=> true

Modcheck.valid?("08-99-99", "66374959")
#=> false
```

### Idiomatic `{:ok, ...}` / `:ok | {:error, ...}` validation

```elixir
Modcheck.validate("107999", "88837491")
#=> :ok

Modcheck.validate("107999", "88837493")
#=> {:error, %Modcheck.Error{reason: :modulus_check_failed, ...}}

Modcheck.validate("bad", "12345678")
#=> {:error, %Modcheck.Error{reason: :invalid_sort_code, ...}}
```

### Detailed inspection with audit trail

```elixir
{:ok, result} = Modcheck.check("18-00-02", "00000190")

result.valid?         #=> true
result.checked?       #=> true
result.reason         #=> :passed
result.sort_code      #=> "180002"
result.account_number #=> "00000190"
result.checks
#=> [
#     %Modcheck.CheckDetail{algorithm: :mod11, exception: 14, status: :failed, total: 21, remainder: 10, ...},
#     %Modcheck.CheckDetail{algorithm: :mod11, exception: 14, status: :passed, total: 11, remainder: 0, ...}
#   ]
```

### Unchecked sort codes & foreign currency accounts

Per Vocalink Section 2.2.1, a sort code absent from `VALACDOS.txt` cannot be
modulus checked and is presumed valid (`valid?: true, checked?: false, reason: :no_modulus_check`).
Likewise, Exception 6 foreign currency accounts (`a in 4..8` and `g == h`) cannot be
modulus checked (`valid?: true, checked?: false, reason: :foreign_currency_account`).

```elixir
{:ok, result} = Modcheck.check("200915", "41011166")
result.valid?   #=> true
result.checked? #=> false
result.reason   #=> :foreign_currency_account
```

### Nonstandard account numbers (Section 2.1.2)

```elixir
# 6- and 7-digit accounts are left-padded with zeros automatically
Modcheck.normalise("20-00-00", "123456")
#=> {:ok, {"200000", "00123456"}}

# 9-digit Santander / Alliance & Leicester
Modcheck.normalise("09-01-26", "123456789")
#=> {:ok, {"090121", "23456789"}}

# 10-digit NatWest (hyphen optional)
Modcheck.normalise("60-00-01", "01-23456789")
#=> {:ok, {"600001", "23456789"}}

# 10-digit Co-Operative Bank / Leeds Building Society
Modcheck.normalise("08-99-99", "6637495899")
#=> {:ok, {"089999", "66374958"}}

Modcheck.normalise("40-00-00", "1234567890", bank: :leeds_building_society)
#=> {:ok, {"400000", "12345678"}}

# Strict 8-digit-only mode
Modcheck.check("200000", "123456", normalise: false)
#=> {:error, %Modcheck.Error{reason: :invalid_account_number, ...}}
```

### Custom & hot-reloaded Vocalink tables

Configure custom paths in `config/config.exs`:

```elixir
config :modcheck,
  valacdos_path: "/etc/vocalink/valacdos.txt",
  scsubtab_path: "/etc/vocalink/scsubtab.txt"
```

Reload tables at runtime without restarting the BEAM:

```elixir
{:ok, _table} = Modcheck.reload_tables(
  valacdos_path: "/etc/vocalink/valacdos_v930.txt",
  scsubtab_path: "/etc/vocalink/scsubtab_v930.txt"
)
```

Or test an isolated table without affecting global state:

```elixir
{:ok, staging_table} = Modcheck.Table.load(valacdos_path: "/tmp/next_valacdos.txt")
Modcheck.check("089999", "66374958", table: staging_table)
```

### Updating bundled Vocalink tables

```bash
mix modcheck.update --dry-run
mix modcheck.update
```

## License

MIT License — see [LICENSE](LICENSE).

Vocalink modulus checking data (`VALACDOS.txt`, `SCSUBTAB.txt`) is published by
Vocalink Limited (a Mastercard company) and is provided subject to Vocalink's
publication notice.
