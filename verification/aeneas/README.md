# Aeneas + Lean 4 Verification Suite

This directory holds machine-checked Lean 4 proofs for the production Rust code across `common/`, `contracts/pool/`, `contracts/controller/`, `contracts/swap-aggregator/`, and `contracts/defindex-strategy/`.

Unlike handwritten protocol models that can drift from the real implementation, these proofs target the Rust source directly: [Charon](https://github.com/AeneasVerif/charon) and [Aeneas](https://github.com/AeneasVerif/aeneas) translate the compiled Rust into Lean 4, and our theorems are proved directly against that generated code. Every theorem holds for all inputs in its stated domain—not just bounded samples—with zero `sorry`, `admit`, `native_decide`, or custom axioms.

## Quick Navigation

| Area | Lean libraries | What it verifies | Detailed guide |
|---|---|---|---|
| **Fixed-point & shares** | `RatesAeneas`, `FixedPoint` | Directed rounding (`mul_div_floor`, `mul_div_ceil`), share conversions, and withdrawal/repay resolvers | [docs/rates-floor-ceil.md](docs/rates-floor-ceil.md) |
| **Rate curve & indexes** | `RatesAeneas` | Half-up math, piecewise borrow-rate monotonicity, utilization bounds, and index updates | [docs/rates-half-up-curve-index.md](docs/rates-half-up-curve-index.md) |
| **Pool accounting** | `PoolAeneas` | Share totals, solvency/utilization guards, multi-year compound accrual, market operations, and Certora summaries | [docs/pool.md](docs/pool.md) |
| **Controller risk & liquidation** | `ControllerAeneas` | Conservative position valuations, bonus curves, repayment normalization, collateral seizure bounds, and post-liquidation health | [docs/controller.md](docs/controller.md), [estimate](docs/controller-estimate.md), [repayment](docs/controller-repayment.md), [seizure](docs/controller-seizure.md) |
| **LP oracle pricing** | `OracleAeneas` | Exact 256-bit integer square roots, constant-product LP pricing, and StableSwap Newton-loop safety and accuracy | [docs/oracle.md](docs/oracle.md) |
| **Entrypoints & host bridge** | `EntrypointsAeneas`, `SorobanBridge` | Contract entrypoints, strategy/swap-aggregator guards, and correspondence with `soroban-lean` host & ledger models | [docs/extraction.md](docs/extraction.md) |

New to the proof suite? Start with [WRITING-PROOFS.md](WRITING-PROOFS.md) for conventions and day-to-day workflow, or [docs/extraction.md](docs/extraction.md) for how the extraction crates and Soroban host shims are wired up.

---

## What is proved

In Aeneas, a total-correctness theorem `f args ⦃ r => P r ⦄` guarantees two things at once: under the stated hypotheses, `f` **returns without panicking** and its return value `r` **satisfies `P`**.

### Fixed-point math and share conversions
* **Exact rounding on 256-bit intermediates:** `mul_div_floor`, `mul_div_ceil`, and `mul_div_half_up` compute the exact rounded result whenever the divisor is non-zero and the quotient fits in `i128` (`mul_div_half_up` also rejects negative inputs).
* **Protocol-favoring share math ([ADR-0003](../../docs/explanation/decisions.md#adr-0003)):** Minting supply shares rounds down (`calculate_scaled_supply`), burning supply shares on partial withdrawal rounds up (`calculate_scaled_supply_ceil`), minting debt rounds up (`calculate_scaled_borrow`), and burning debt on partial repayment rounds down (`calculate_scaled_borrow_floor`). Depositing and immediately withdrawing at the same index never pays out more than was deposited (`supply_round_trip`), and borrowing never leaves less owed than was borrowed (`borrow_round_trip`).
* **Safe resolvers:** `resolve_withdrawal`, `resolve_repay`, and `resolve_net_settle` never burn more shares than a position holds or pay out more than the floored claim.

### Interest rate curve and indexes
* **Monotone borrow rates:** For every parameter set accepted by `InterestRateModel::verify`, both the annual borrow rate and the per-millisecond accrual rate never decrease as utilization rises—even across kink boundaries—and stay within `[base_borrow_rate, max_borrow_rate]`.
* **Bounded utilization and deposit rate:** `utilization` always stays in `[0, RAY]` (clamping cleanly even when bad debt pushes `borrowed > supplied`), and the deposit rate never exceeds the borrow rate.
* **Index accounting:** The borrow index never decreases and respects its `10^36` ceiling (INV-IDX-01), while supplier rewards plus protocol fees equal total accrued interest (INV-IDX-05).

### Pool accounting
* **Core invariants preserved:** `0 ≤ revenue ≤ supplied` and `0 ≤ borrowed` hold after every pool operation (INV-ACCT-01), and `cash ≥ 0` holds across every cash credit and debit (INV-ACCT-02).
* **Panic-free accrual over any time horizon:** `global_sync` and `synced_market` never overflow or panic regardless of elapsed time or market size. Interest accrual stops cleanly at `MAX_MARKET_VALUE_RAY` instead of overflowing `i128` (INV-IDX-06).
* **Exact guard conditions and Certora discharge:** Every solvency, reserve-buffer, entry-ceiling, and utilization guard passes if and only if its mathematical condition holds. The proofs also verify the pool summaries used by our Certora specs (`Summaries.lean`, `NoFit.lean`).

### Controller risk and liquidation
* **Conservative risk totals (INV-RISK-02):** Risk-weighted collateral rounds down, total collateral rounds half up, and debt rounds up, ensuring account health factors are never overstated.
* **Well-behaved liquidation quotes:** On its production domain, `estimate_liquidation_amount` never panics, never quotes more than total debt, avoids leaving sub-threshold dust on solvent accounts, and hits the target health factor of its linear model within `5.5 · 10⁻¹⁸` USD on the curve branch.
* **Token conservation and bounded seizure:** `normalize_repayment_plan` conserves offered tokens (`repaid + refunded = offered`), and `build_liquidation_plan` never seizes more collateral shares than the account actually holds (`build_liquidation_plan_seized_le_held`), without needing any domain assumptions.
* **Post-liquidation health factor:** After executing a credit-mode liquidation plan at an HF-preserving bonus cap, the account's health factor cannot drop by more than an explicit sub-wei rounding allowance (`health_after_executed_plan`)—an allowance proved tight by concrete counterexample (`ha_counterexample`).

### LP oracle pricing
* **Unbounded 256-bit square root:** `isqrt_of_product` terminates and returns the exact `⌊√(a · b)⌋` for **every** pair of `u128` values (a property SMT-based bitvector provers time out on even at 64 bits).
* **Fail-closed LP pricers:** Both `fair_lp_price_wad` (constant-product) and `fair_stable_lp_price_wad` (StableSwap) reject degenerate inputs, are symmetric under token-leg swaps, match the documented pricing formulas, and return `Err(InvalidPrice)` rather than panicking on extreme inputs.
* **StableSwap Newton solver:** `solve_stable_d` never panics on admitted reserves and amplification factors, and every `Ok(D)` return brackets the true real invariant root `D*` within `D* − 1 < D ≤ D* + 5` (`stableG_strict`, `post_brackets`).

---

## Trusted base

Formal proofs are only as strong as the boundary between the real system and the theorem statements. Our proofs rely on five explicit assumptions:

1. **Faithful Rust-to-Lean translation:** We trust the pinned Aeneas release (`nightly-2026.11.12-0d21a9e`), its bundled Charon frontend (`454586e`), and the Aeneas Lean standard library.
2. **Accurate host and core models:** Items outside the extracted crate (Soroban's `I256`, `U256`, `Vec`, `Map`, `Address`, storage/TTL hooks, and a handful of Rust `core` helpers) are modeled in each library's `TypesExternal.lean` and `FunsExternal.lean`, backed by `SorobanLeanAeneas` (`SdkModels`, `HostBridge`).
3. **Panics abort the transaction:** Any `panic!` or `panic_with_error!` rolls back state. Most arithmetic proofs treat aborts uniformly without distinguishing numeric error codes.
4. **Release builds trap on integer overflow:** Aeneas models checked machine arithmetic as aborting on overflow. `run.sh` verifies that the workspace `Cargo.toml` keeps `overflow-checks = true` under `[profile.release]`.
5. **Sufficient Soroban resource budget:** Host CPU and memory metering are not modeled; "never aborts" means "never panics within the transaction's resource budget".

Everything else is **enforced automatically by `./run.sh`**:
* **Zero hidden axioms:** `#assert_standard_axioms` (`lean/Audit.lean`) runs on every library root and `#assert_module_standard_axioms` runs on every `SorobanBridge` module, failing the build if any declaration depends on anything outside Lean's three standard axioms (`propext`, `Classical.choice`, `Quot.sound`).
* **Zero silent code drift:** Production Rust is compiled verbatim via `#[path]` wherever possible. Where small stand-ins are needed, `check_standins.py` checks them (or their pinned SHA-256 hashes) against production before extraction, and `run.sh` fails if regenerating `Funs.lean` / `Types.lean` produces any diff against git.

---

## Not covered

Each area guide lists its local scope boundaries in detail. At a high level, the arithmetic proof libraries do not cover:

* Specific Soroban error codes attached to panics.
* Closure-captured `repays_every_debt_leg` inside `ControllerAeneas` (kept opaque due to an Aeneas mutable-closure limitation; theorems quantify over its boolean result).
* Cross-account sum-of-positions invariant INV-ACCT-10 inside `PoolAeneas` alone (the pool contract stores market totals rather than per-account books; `NoFit.lean` removes the resulting fit assumptions for `withdraw` and `repay`, while `SorobanBridge` models stateful flows).
* Oracle TWAP observation windows, sanity bands, and multi-provider aggregation outside the LP share pricers.
* Guaranteed convergence of `solve_stable_d` strictly below 255 iterations (if the 255-step cap were ever hit, it safely fails closed with `Err(InvalidPrice)`, which *is* covered).

---

## What the proofs found

Proving the production functions over all `i128` / `u128` inputs surfaced several real specification and edge-case findings (none currently exploitable in production):

| Finding | Status |
|---|---|
| Double rounding could cause the annual borrow rate to dip by 1 wei across a curve kink | **Fixed in code.** Full-curve monotonicity is now proved (`calculate_annual_borrow_rate_monotone`). |
| Bad debt (`borrowed > supplied`) could push deposit rate above borrow rate if utilization exceeded 100% | **Fixed with audit S-03.** `utilization` is proved to stay within `[0, RAY]` (`utilization_spec`). |
| Certora's `withdraw_summary` missed that `amount = 0` closes a sub-half-unit dust position | **Fixed in Certora spec** (`closes_dust` branch in `certora/shared/summaries/pool.rs`); documented by `withdraw_zero_amount_closes_dust`. |
| Two Certora liquidation-estimate rules pinned `total_collateral = total_debt`, bypassing the curve branch | **Open in Certora spec** (`certora_estimate_rules`; see [controller-estimate.md](docs/controller-estimate.md#findings)). |
| Liquidation seizure budget uses half-up rounding rather than protocol-favoring floor rounding | **Known & bounded.** Adds at most `1 + 3n` half-up steps across `n` collateral legs (~`5 · 10⁻¹³` USD on a 1M USD BTC liquidation), always capped by held shares. |
| At the exact HF-preserving bonus cap, post-liquidation HF can drop by `10⁻¹⁸` (`1` raw WAD unit) | **Known & proved tight** (`ha_counterexample` vs. `health_after_hf_preserving`). |
| Unreachable defensive checks, zero-token partial-plan refund entries, and `rescale` behavior at `≥ 39` decimals | **Harmless** defense-in-depth or unreachable under `MAX_ASSET_DECIMALS = 18`. |

---

## Running

```sh
export AENEAS_HOME=/path/to/unpacked/aeneas-release
./run.sh                       # verify all five areas + SorobanBridge
./run.sh pool oracle           # verify selected areas (rates, pool, controller, oracle, entrypoints)
```

`./run.sh` runs the full verification gate in order:
1. Checks stand-in fidelity (`check_standins.py`), the remaining synced proof copy (`sync_copies.py --check`), and `overflow-checks = true` in the root `Cargo.toml`.
2. Re-extracts each selected Rust crate to Lean and checks `git diff` on `Funs.lean` and `Types.lean`. If production code moved or changed, `run.sh` stops so you can inspect the diff and update proofs (set `ALLOW_DRIFT=1` while actively iterating).
3. Builds every Lean proof library and `SorobanBridge` module, then re-runs `#assert_standard_axioms` / `#assert_module_standard_axioms` outside Lake's cache.

> **Note:** `Funs.lean` and `Types.lean` are generated outputs—never edit them by hand.

### Setup

1. **Aeneas & Charon:** Download `aeneas-linux-x86_64.tar.gz` from [`nightly-2026.11.12-0d21a9e`](https://github.com/AeneasVerif/aeneas/releases/tag/nightly-2026.11.12-0d21a9e), unpack it, and point `AENEAS_HOME` at that directory.
2. **Rust toolchain for Charon:**
   ```sh
   rustup toolchain install nightly-2026-09-17 --profile minimal -c rustc-dev -c llvm-tools -c rust-src
   ```
3. **Lean 4:** Install [elan](https://github.com/leanprover/elan). `lean/lean-toolchain` automatically selects `leanprover/lean4:v4.36.0-rc2`.

The first build downloads prebuilt Mathlib caches (~2 GB) and finishes in ~10 minutes; incremental runs take roughly a minute.
