# `v2.1.0` Lean/Aeneas proof boundaries

This inventory describes immutable tag `v2.1.0` (`72879c09`), read from the
release worktree, rather than the current remediation checkout. There was no
`verification/aeneas/` tree at `v1.1.0`; all four libraries and their trusted
models were added between the tags. A model marked **checked** below has a
source correspondence or a simple semantic cross-check, not an end-to-end
proof of the host implementation. **Conditional** means a theorem needs a
stated input, state, or model premise. **Gap** means the protocol property is
not established by these proofs. Links locate files in the current checkout;
for the audited bytes use `git show v2.1.0:<path>` or the immutable release
worktree.

## Binding and common assumptions

| Boundary | Release evidence and production assumption | Status |
| --- | --- | --- |
| Extracted Rust | [`run.sh`](../aeneas/run.sh) regenerates `Funs.lean` and `Types.lean`, compares them with committed files, then checks Lean. Rates, Pool and Oracle include selected production modules via `#[path]`; Controller uses explicit extraction roots in [`controller/extract.sh`](../aeneas/controller/extract.sh). Only reachable functions are translated. | **Checked for selected roots**, conditional on faithful Charon/Aeneas translation. This is not a public-entrypoint coverage claim. |
| Copied and adapted Rust | [`check_standins.py`](../aeneas/check_standins.py) checks listed `VERBATIM` items for normalized text equality, `SUBSET` items for no extra fields/variants, and `PINNED` production items for unchanged hashes. [`gen_totals.py`](../aeneas/controller/gen_totals.py) adapts the risk totals source. The hash gate detects drift; it does not prove that the adapted body or excluded fields preserve behavior. | **Checked for drift; conditional semantics.** Reassess every pinned item and adaptation after a production change. |
| Copied Lean proofs | [`sync_copies.py`](../aeneas/sync_copies.py) checks proof copies derived from Rates. | **Checked for copy drift**, not for the host model's fidelity. |
| Logical soundness | [`Audit.lean`](../aeneas/lean/Audit.lean) and the library roots reject `sorry`, `admit`, and nonstandard axioms. | **Checked** for imported declarations. Opaque external functions still represent unproved production behavior; their presence is not a Lean axiom failure. |
| Abort and overflow | [`README.md`](../aeneas/README.md) treats panic as abort, checks `[profile.release] overflow-checks = true`, and assumes sufficient host CPU and memory. Error-code identity and budget exhaustion are outside the model. | **Checked release-profile gate; conditional** host budget and abort abstraction. |

## RatesAeneas

The entire external type inventory is `I256 := Int` in
[`RatesAeneas/TypesExternal.lean`](../aeneas/lean/RatesAeneas/TypesExternal.lean).
The entire function inventory is in
[`RatesAeneas/FunsExternal.lean`](../aeneas/lean/RatesAeneas/FunsExternal.lean).

| Model group | Representation and production assumption | Assessment |
| --- | --- | --- |
| Rust core, lines 29–72 | `i128::checked_pow`; `u32::abs_diff`; exclusive `Range::contains`; `Option::{unwrap_or_else,map_or,and_then}` and `Option` `?` branch/residual. These are handwritten equations for standard library behavior. | **Conditional** on the Rust core model. No separate Rust implementation binding is executed by `check_standins.py`. |
| Contract error, lines 76–78 | `from_contract_error` retains the numeric code; the proofs treat errors as aborts. | **Conditional**; precise error codes are not a proved property. |
| I256, lines 80–120 | `from_i128`, `to_i128`, bounded `add/sub/mul`, truncating `div` (`Int.tdiv`), Euclidean `rem_euclid` (`Int.emod`), equality and order. The model traps outside `[-2^255, 2^255)`, on zero divisors, and on `MIN rem_euclid -1`. The release locks SDK `28.0.0` and host `28.0.2`; the inspected host uses checked `ethnum` division/remainder. | **Checked by source review; conditional** on SDK/host fidelity, and on the invariant that every modeled `Int` arose through a bounded constructor or operation. |

Rates' fixed-point and rate functions are included from production; their
theorems establish arithmetic claims under sign, divisor, representability,
and rounding premises. They do not prove that every caller supplies those
premises or that an entire market transaction conserves value.
The immutable tag does not extract `RatioRounding::checked_scale` directly.
The separate remediation candidate now mounts its verbatim production body
and proves exact signed floor/ceil `Option` results for every i128 input in
[`RatioRounding.lean`](../aeneas/lean/RatesAeneas/Proofs/RatioRounding.lean).
That new proof retains the same `I256` host-model trust boundary.

## PoolAeneas

[`PoolAeneas/TypesExternal.lean`](../aeneas/lean/PoolAeneas/TypesExternal.lean)
models **all** external types: `I256 := Int`, `Address := Nat`, array
`IntoIter := List`, `NonZeroU64Inner := U64`, `NonZero<T> := T`, and storage and
instance handles as `Unit`.

| Model group | Representation and production assumption | Assessment |
| --- | --- | --- |
| Rust core, [`FunsExternal.lean`](../aeneas/lean/PoolAeneas/FunsExternal.lean) lines 32–101 | `checked_pow`, `abs_diff`, `Range::contains`, `Option` operations and `?`; lossless `u32/u64 → i128`; ordered array iteration. | **Conditional** on handwritten core semantics. `NonZero` below carries no type-level invariant. |
| I256, lines 105–146 | Same bounded signed arithmetic, casts, comparisons, truncating division and Euclidean remainder as Rates. | **Checked by source review; conditional** host equivalence and construction invariant. |
| `NonZeroU64`, lines 148–170 | Clone is identity; `new` returns `Some` exactly for nonzero `u64`; `get` returns the wrapped value. The Lean type itself also admits zero. | **Conditional** on values entering through `new`; the type encoding alone cannot enforce nonzero. |
| Handles and TTL, lines 185–208 | Env/address clone is identity; storage and instance access return `Unit`; `extend_ttl` always succeeds and changes no modeled state. | **Gap** for TTL, host failure, and resource behavior. |
| Ledger time, lines 210–216 | Opaque `ledgerNowMs : Result U64` stands for `timestamp × 1000` or abort. | **Conditional** on the returned time; timestamp conversion and temporal monotonicity are not proved here. |
| Market reads, lines 218–236 | Opaque `storedParams` and `storedState` return per-key result values or abort. | **Gap** for consistency with actual storage, prior writes, and market initialization across calls. |
| Market writes and events, lines 238–262 | `renew_market`, `write_state`, and both reachable event emitters return success with no modeled persistent state. `check_standins.py` pins `read_state`, `load_state`, and `write_state` production text, but does not check the Lean storage equations. | **Gap** for durable conservation and cross-transaction state evolution. One-leg arithmetic claims remain conditional on the loaded cache. |

Pool operation proofs generally describe the state in an in-memory cache or a
successful operation return. They do not compose the controller's transfer,
the pool's storage write, and the next transaction's read into one invariant.
The release [`README.md`](../aeneas/README.md) also records that account
position ≤ market total (`INV-ACCT-10`) is not proved and remains a premise in
net settlement.

## ControllerAeneas

[`ControllerAeneas/TypesExternal.lean`](../aeneas/lean/ControllerAeneas/TypesExternal.lean)
models **all** external types: `I256 := Int`, `Address := Nat`, `Vec` and
`VecIter` as `List`, and `Map<K,V>` as `List (K × V)`. The map model does not
encode unique keys or the host's ascending key order. Theorems that need
unique keys state a `Nodup` premise.

| Model group | Representation and production assumption | Assessment |
| --- | --- | --- |
| Rust core, [`FunsExternal.lean`](../aeneas/lean/ControllerAeneas/FunsExternal.lean) lines 42–75, 162–202 | Lossless `u32 → i128`, `checked_pow`, `abs_diff`, `Option` operations and `?`; saturating `i128` multiply; short-circuit iterator `all`/`find`. | **Conditional** handwritten core equations. The debt coverage check uses an extracted loop. |
| I256, lines 79–120 | Same bounded casts, arithmetic, comparison, truncating division and Euclidean remainder as Rates. | **Checked by source review; conditional** host equivalence. |
| Address and Vec, lines 124–157, 208–252 | Address clone/equality; vector creation, clone, append, iteration, length, emptiness, get, set, remove and `IntoIterator`. Lists use front-to-back value semantics. `set` fails out of bounds; `remove` returns `None`. | **Conditional** on SDK collection behavior and host capacity. The model has no global `u32` length limit or resource metering. |
| Map, lines 254–307 | Empty, get, set, len, emptiness, keys and iteration on association lists. `get` finds the first matching key; `set` replaces all matches or appends. | **Conditional** on host uniqueness and order where a theorem relies on them. `Nodup` is an explicit premise in applicable proofs; no storage-to-map uniqueness theorem is supplied here. |
| Price/index cache, lines 324–359 | Opaque `poolIndex` and `oraclePrice`; `load_markets` fills missing entries and retains cached ones. Production batches aggregator and pool calls; the model fetches key by key. `check_standins.py` pins production `load_markets` and `cached_market_index`. | **Gap** for actual oracle price validity, pool index provenance, batch result shape, and cross-contract consistency. Totals proofs require `RawSupplyOK`/`RawDebtOK` and fit premises; see [`Totals.lean`](../aeneas/lean/ControllerAeneas/Proofs/Totals.lean). |
| Pool address, spoke config and flags, lines 361–419 | Opaque `poolAddress`, `spokeConfigOf`, `spokeAssetConfig`, `spokeExitOk`, `spokeFlagsAllow`; context writes not used by extracted arithmetic leave modeled caches unchanged. Production `cached_pool_address`, `spoke_config` and `enforce_spoke_asset_flags` are hash-pinned. | **Gap** for actual configuration, usage, flag checks, and any omitted host state. The hash gate detects source drift only. |
| Token receipt, lines 421–431 | Opaque `transferReceived`; `transfer_amount_measured` checks offered amount > 0 and returns that receipt. The production helper is hash-pinned and measures `post_balance - pre_balance`. | **Gap** for token transfer semantics and receipt sign. [`Apply.lean`](../aeneas/lean/ControllerAeneas/Proofs/Apply.lean) assumes nonnegative receipt and proves the partial-close (`offered = None`) path only. |
| Mutation and cleanup calls, lines 433–475 | Opaque `apply_repay_batch`, `apply_withdraw_batch`, `pool_seize_positions_call`, account cleanup/update, and bad-debt cleanup. | **Gap** for the effects that turn a plan into account/pool state. The normalization theorem checks debt coverage using the cached indexes and proves the full repayment flag. |

Four consequential premise boundaries are visible in the release theorems:

1. [`RepayPlan.lean`](../aeneas/lean/ControllerAeneas/Proofs/RepayPlan.lean) `NormSpec` proves only `seize_all → collateral < debt`. [`HealthAfterPlan.lean`](../aeneas/lean/ControllerAeneas/Proofs/HealthAfterPlan.lean) requires `seize_all = false`, modeled `SupplyAfter`/`DebtAfter`, post-state valuation domains, and an HF cap. It therefore cannot validate the production insolvent full-seizure branch.
2. [`Apply.lean`](../aeneas/lean/ControllerAeneas/Proofs/Apply.lean) proves receipt credit and seizure scaling only for `offered = None`; production passes aggregated offers on a full close. It also assumes `0 ≤ measured receipt`, whereas [`common/src/token.rs`](../../common/src/token.rs) returns the checked balance difference without a nonnegative test.
3. [`Estimate.lean`](../aeneas/lean/ControllerAeneas/Proofs/Estimate.lean) restricts `EstDomain.Dmax ≤ 10^36` raw WAD. Valid generic oracle and target-HF settings can give an entry-admitted debt value above that premise, and the production `target_hf.mul(total_debt)` then overflows before the capped quotient. See [OVERFLOW_TRIAGE.md](OVERFLOW_TRIAGE.md).
4. [`Totals.lean`](../aeneas/lean/ControllerAeneas/Proofs/Totals.lean) assumes the ceiling-valued supply and debt legs each sum below `2^127` (`hsfit`, `hbfit`). The five-position limit and per-market Ray ceiling do not imply those aggregate USD fit hypotheses under the protocol-wide maximum oracle price. The checked-in price bands yield a separate safe quantitative bound, not a theorem premise discharged by the general source validation.

The release's [`HealthAfter.lean`](../aeneas/lean/ControllerAeneas/Proofs/HealthAfter.lean)
contains a proved one-WAD-raw-unit HF decrease at the nominal preserving cap.
An end-to-end HF claim therefore needs an explicit rounding allowance.

## OracleAeneas

[`OracleAeneas/TypesExternal.lean`](../aeneas/lean/OracleAeneas/TypesExternal.lean)
models **all** external types: `I256 := Int` and `U256 := Nat`.

| Model group | Representation and production assumption | Assessment |
| --- | --- | --- |
| Rust core, [`FunsExternal.lean`](../aeneas/lean/OracleAeneas/FunsExternal.lean) lines 36–91 | `bool::then_some`, `checked_pow`, `abs_diff`, `u128::isqrt`, `u128::pow`, inclusive range membership, `Option` operations and `?`. `u128::pow` models overflow as abort, appropriate for the extracted constant use. | **Conditional** handwritten core semantics and selected use context. |
| Contract error, lines 95–97 | Numeric code retained; proof abstracts abort reason. | **Conditional**; exact error identity unproved. |
| I256, lines 99–140 | Same signed bound, casts, arithmetic, comparisons, truncating division and Euclidean remainder. | **Checked by source review; conditional** host equivalence. |
| U256, lines 142–190 | `Nat` with `0..2^256−1` bound; clone, `u32/u128` constructors, `to_u128`, checked add/mul, trapping underflow on sub, floor div with zero trap, `checked_mul → None` on overflow, equality and order. | **Conditional** on faithful Soroban host checked operations and bounded construction. |

The extracted oracle library covers selected LP and stable-swap arithmetic.
It does not prove price-source trust, TWAP/sanity-band aggregation, or freshness.
The [`README.md`](../aeneas/README.md) and
[`oracle.md`](../aeneas/docs/oracle.md) also state that the stable-swap solver's
convergence before its 255-round cap is unproved; cap exhaustion returns an
error. Thus an OracleAeneas arithmetic theorem alone cannot establish that a
price served to Controller is available or economically valid.

## Release-signoff use

For each claim promoted from these libraries to a protocol invariant, record
the exact theorem and its premises; show where production enforces every
premise; connect modeled reads, transfers and writes to the actual Soroban
state transition; and rerun the extraction/stand-in gates on the final tree.
If one of these links is absent, mark the claim **conditional** or **gap**.
The `v2.1.0` proof build by itself establishes neither release safety nor a
cross-contract accounting invariant.
