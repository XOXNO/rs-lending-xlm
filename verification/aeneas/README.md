# Aeneas + Lean proofs of the lending arithmetic

These are machine-checked proofs about the production Rust in `common/`,
`contracts/pool/` and `contracts/controller/`. They cover fixed-point math,
the rate curve and indexes, pool accounting, liquidation math, and LP oracle
pricing.

[Charon](https://github.com/AeneasVerif/charon) and
[Aeneas](https://github.com/AeneasVerif/aeneas) translate the Rust into Lean 4.
Each theorem is about that translation, Lean checks it, and it holds for every
input that the hypotheses in its statement allow.

* The proofs live in five area libraries. `CombinedAeneas` checks that
  Controller and Pool import together. To count the area theorems, run this
  command from this directory.

  ```sh
  grep -rhE '^\s*(@\[[^]]*\]\s*)?(private |protected )?theorem ' --include='*.lean' \
    lean/FixedPoint lean/RatesAeneas lean/PoolAeneas lean/ControllerAeneas lean/OracleAeneas | wc -l
  ```

* The axiom audit rejects `sorry`, `admit`, and nonstandard axioms. The
  extraction shims and external function models are part of the trusted base.
* **Run it:** Use `./run.sh`, described in [Running](#running). The
  `Aeneas Proofs` CI workflow (`.github/workflows/aeneas.yml`) runs the script
  on every pull request and every push to `main` that touches the covered
  code.

The area documents below list every theorem with its Rust function,
hypotheses and invariant IDs. To add or repair a proof, read
[WRITING-PROOFS.md](WRITING-PROOFS.md). The controller and pool extraction
crates, models and Aeneas workarounds are in
[docs/extraction.md](docs/extraction.md).
The [math coverage inventory](docs/math-coverage.md) records the checked
theorem-to-function bindings and remaining source and Host obligations.
The [financial source branch plan](docs/financial-source-branch-plan.md)
tracks the work across the 33 financial endpoints and shows how to export the
verified branch queue for parallel assignments.

The [host arithmetic bridge](integration/README.md) checks that five Pool
`I256` operations agree with Soroban Lean. The
[linked supply replay](../soroban/supply/README.md) checks the released Wasm
and the cross-contract proof segments.

## What is proved

A theorem `f args ⦃ r => P r ⦄` says that, under its hypotheses, the call
returns (does not panic) and its result satisfies `P`. "Never aborts" means
"returns for every input in the stated domain".

**Fixed-point math and share conversions** (`RatesAeneas`,
[floor and ceiling rounding](docs/rates-floor-ceil.md))

* `mul_div_floor`, `mul_div_ceil` and `mul_div_half_up` return the exactly
  rounded result whenever the divisor is non-zero and the result fits
  `i128`. `mul_div_half_up` also requires non-negative operands and aborts
  otherwise.
* The conversions in `scaling.rs` that mint, burn or pay
  (`calculate_scaled_supply`, `calculate_scaled_supply_ceil`,
  `calculate_scaled_borrow`, `calculate_scaled_borrow_floor`,
  `unscale_supply_floor`, `unscale_borrow_ceil`) round in the direction
  [ADR-0003](../../docs/explanation/decisions.md#adr-0003) requires. At one
  index, a deposit is never claimed back for more than was paid in, and a
  debt is never repaid for less than is owed.
* `scaled_to_original` rounds the indexed position to a Ray. `unscale_supply`
  and `unscale_borrow` then round that Ray to the asset's precision.
  Both valuation functions are nondecreasing as their index rises, for
  nonnegative positions and indexes with fewer than 27 asset decimals
  when the intermediate Ray fits signed 128 bits.
* `resolve_withdrawal`, `resolve_repay` and `resolve_net_settle` never burn
  or pay more than the position holds.

**Rate curve and indexes** (`RatesAeneas`,
[half-up rounding, rate curve and indexes](docs/rates-half-up-curve-index.md))

* The borrow rate, annual and per millisecond, never decreases as
  utilization rises, and the annual rate stays between the base rate and the
  maximum rate for every model that `InterestRateModel::verify` accepts.
* `utilization` is in `[0, RAY]`, and the deposit rate is at most the borrow
  rate.
* The borrow index never decreases and is capped (INV-IDX-01). Supplier
  rewards plus the protocol fee equal the accrued interest (INV-IDX-05).

**Pool accounting** (`PoolAeneas`, [pool accounting](docs/pool.md),
[repay vertical summary](docs/repay-vertical.md))

The Aeneas-first Borrow slice and its exact Soroban boundary are recorded in
[Borrow: Aeneas proof and Soroban boundary](docs/borrow-vertical.md).

* The checked successful accounting legs preserve `revenue ≤ supplied`
  from an invariant-satisfying input (INV-ACCT-01).
* Accrual succeeds for any elapsed time from an `AccrualDomain` cache. Interest
  stops at the value ceiling (INV-IDX-06).
* The guard proofs state the exact pass conditions on their specified domains.
  The checked accounting legs book the exact amounts in their specifications.
* The [Supply accounting proof](lean/PoolAeneas/Proofs/SupplyVertical.lean)
  proves that an admitted positive receipt completes the extracted Pool leg
  and returns the exact shares, cash, and snapshot. Admission requires a
  successful market sync, sufficient backing, representable arithmetic, and
  room under the entry ceilings. Publication of that snapshot in the linked
  Wasm transaction is a separate proof obligation.
* The Certora pool summaries are checked against the code. The seven with
  non-trivial postconditions are discharged. `withdraw` and `get_sync_data`
  are discharged only partly, and `flash_loan` only for its fee arithmetic.
  Two summaries are empty ([pool accounting](docs/pool.md)).
  The exact Aeneas/Soroban split for flash loans is recorded in
  [flash-loan verification boundary](docs/flash-vertical.md).
* The withdraw and repay theorems hold without the fit hypotheses that
  substituted for INV-ACCT-10 (`NoFit.lean`).

**Controller: liquidation and risk** (`ControllerAeneas`, details:
[overview](docs/controller.md), [estimate](docs/controller-estimate.md),
[seizure](docs/controller-seizure.md),
[repayment](docs/controller-repayment.md))

* Valuations and account risk totals are conservative. Risk-weighted
  collateral is rounded down, total collateral half up, and debt up
  (INV-RISK-02).
* `estimate_liquidation_amount` never aborts in its stated domain, which
  includes a total debt of at most 10¹⁸ USD that no code enforces. Its quote
  never exceeds the debt and leaves no dust on solvent accounts. On the
  curve-target branch it reaches the target health factor of its own linear
  model within 5.5·10⁻¹⁸ USD.
* A repayment plan conserves tokens. Kept plus refunded equals offered, over
  the merged payment list (`normalize_repayment_plan`).
  The normalization proof preserves the planning cache and derives the full
  repayment flag from the quote and the extracted native-unit coverage check.
* A seizure takes at most what is held. Every plan that
  `build_liquidation_plan` returns seizes, per supply position, a positive
  share amount at most the shares held (`build_liquidation_plan_seized_le_held`).
  This holds for every input, with no domain hypothesis.
* For partial seizure (`seize_all = false`), the health-preservation theorem
  assumes credit-mode seizure, full delivery, the pool effects, and the bonus
  cap. The health factor can drop by the stated rounding allowance
  (`ha_counterexample`). The target theorem bounds the gap to the curve
  target when repayment reaches the quote.
* For `seize_all = true`, the current candidate derives the permitted
  seizure value bound from measured Pool receipts, the configured bonus, and
  explicit rounding allowances. The linked Credit and Transfer theorems
  compute health at the risk check before bad-debt cleanup. See the proof
  premises and the comparison with release v2.1.0 in the
  [liquidation verification notes](docs/liquidation-vertical.md).

**LP oracle pricing** (`OracleAeneas`, [LP oracle pricing](docs/oracle.md))

* `isqrt_of_product` is exact for every pair of `u128` values.
* The LP price fails closed and equals the documented formula.
* The StableSwap solver never traps. Its result `D` satisfies
  `D*−1 < D ≤ D*+5`, where `D*` is the exact root (`stableG_strict`,
  `post_brackets`).

The fifth library, `FixedPoint`, defines the shared rounding specifications.
Each library has its own translation of `common`, so some math proofs exist
once per library. `sync_copies.py` generates those copies.

## Trusted base

The proofs rest on five assumptions.

1. **Charon and Aeneas translate faithfully.** The pinned tools are Aeneas
   `nightly-2026.11.12-0d21a9e`, its bundled Charon (commit `454586e`) and
   its Lean library at the same commit (`lean/lakefile.lean`).
2. **The hand-written models are right.** Each library's
   `TypesExternal.lean` and `FunsExternal.lean` model what the tools cannot
   translate. They model the host's `I256` and `U256` as integers that trap
   as the host does, a few Rust core functions, `Vec` as a list, and stored
   state, ledger time, prices and external calls as opaque values. Each area
   document lists its models. The controller and pool models are in
   [docs/extraction.md](docs/extraction.md).
3. **A panic is an abort.** The proofs do not check which error code an
   abort carries.
4. **Integer overflow aborts.** This assumption holds while the root
   `Cargo.toml` keeps `overflow-checks = true` under `[profile.release]`.
5. **The host budget suffices.** CPU and memory metering are not modelled, so
   "never aborts" means "never aborts within the transaction budget".

The build checks two more things instead of trusting them.
`#assert_standard_axioms` (`lean/Audit.lean`) runs at the end of each
library. It fails unless every declaration depends only on `propext`,
`Classical.choice` and `Quot.sound`. It therefore fails on any `sorry`,
`admit` or added axiom. `check_standins.py` fails if a hand-copied piece of
production code differs from the original, or if the production body of an
opaque stand-in modelled in `FunsExternal.lean` changes. All other
production code is compiled verbatim through `#[path]` includes.

## Not covered

* Token transfers, events and batch drivers.
* Which error code an abort carries.
* Universal correspondence between the linked liquidation model and the
  pinned production Host, and derivation of the linked theorems' planner
  premises from the public endpoint.
* "A position is at most its market total" (INV-ACCT-10). It is proved
  nowhere. The withdraw and repay theorems have versions that do not need it
  (`NoFit.lean`). The net-settlement theorems derive both valuation bounds
  from a successful return.
* The LTV refresh bound (`ltv_under_stored_threshold`, audit S-02) and the
  oracle TWAP, sanity-band and aggregation arithmetic.
* The plan builder (`build_liquidation_plan`) beyond its seizure bound. The
  uncovered parts are whether it returns on the production domain, its
  health-factor gate, its spoke-flag checks and its repayment side.
* The flash loan before `finalize`.
* That the StableSwap loop stops before its 255-round cap. If it did not, it
  would return `InvalidPrice`, and the proofs cover that return.

Each area document lists its own gaps.

## What the proofs found

None is exploitable. The area documents have the details and the examples.

| Finding | Status |
|---|---|
| The borrow rate could fall across a breakpoint of the curve | Fixed. Monotonicity is proved (`calculate_annual_borrow_rate_monotone`) |
| The deposit rate could exceed the borrow rate after bad debt | Fixed with audit finding S-03. Utilization is proved to stay in `[0, RAY]` (`utilization_spec`) |
| The Certora `withdraw_summary` is false for a zero-amount withdrawal of dust | Open, in the spec (`withdraw_zero_amount_closes_dust`) |
| Two Certora estimate rules never reach the liquidation curve | Open, in the spec (`certora_estimate_rules`) |
| The seizure budget rounds half up, not in the protocol's favour | Known. A liquidation has `1 + 3n` half-up steps for `n` collateral legs. The share and price steps scale with the budget and the price. The total is about 5·10⁻¹³ USD for a $1M liquidation against BTC |
| At the exact bonus cap, the health factor can drop by 10⁻¹⁸ after a liquidation | Known (`ha_counterexample`) |
| Unreachable checks and early exits, a refund entry of 0, edge behaviour of `rescale` outside production use | Harmless |

## Running

```sh
export AENEAS_HOME=/path/to/unpacked/aeneas-release
./run.sh                 # all four areas
./run.sh pool oracle     # selected areas: rates, pool, controller, oracle
ALLOW_DRIFT=1 ./run.sh controller  # update the translation and check its proofs
```

`run.sh` checks the source inputs, the generated translation, and the proofs.

1. A hand-copied stand-in differs from production, a generated proof copy is
   out of date, or the release profile no longer traps on overflow.
2. The generated `Funs.lean` or `Types.lean` differs from its tracked copy.
   Moved lines count because the translation records source positions. The
   default run checks the translation in scratch space. `ALLOW_DRIFT=1`
   installs the new translation before building. Review the diff, repair any
   affected proof, and commit the generated files with their Rust inputs.
3. A proof breaks, or a declaration depends on `sorry` or a non-standard
   axiom.

`Funs.lean` and `Types.lean` are generated. Never edit them. The proof crates
include `fp_core` verbatim on purpose, and `scripts/check_fp_boundary.py`
does not scan them.

Each extraction gets a fresh Cargo target so Charon observes every Rust
compilation and the extraction crates' shims stay separate. `CARGO_TARGET_DIR`
sets the parent of the temporary directory, which the runner removes on exit.

### Setup

* Aeneas: download `aeneas-linux-x86_64.tar.gz` from the
  [`nightly-2026.11.12-0d21a9e`](https://github.com/AeneasVerif/aeneas/releases/tag/nightly-2026.11.12-0d21a9e)
  release and unpack it. That directory is `AENEAS_HOME`.
* Charon's Rust toolchain: run `rustup toolchain install nightly-2026-09-17 --profile minimal -c rustc-dev -c llvm-tools -c rust-src`.
* Lean: install [elan](https://github.com/leanprover/elan).
  `lean/lean-toolchain` pins `v4.36.0-rc2`.

The first run downloads about 2 GB (Lean, prebuilt Mathlib) and takes about
10 minutes. Later runs take about a minute.
