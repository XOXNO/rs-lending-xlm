# Local Certora provability review — 2026-12-09

This review covers all 119 confs and all 397 `#[rule]` functions in the current
working tree. The [rule inventory](local-rule-inventory.tsv) lists every
conf/rule pair, source file, focused Wasm, profile, rule kind, loop bound,
timeout, sanity mode, artifact freshness, and fresh local verdict. Generate it
again with `python3 certora/scripts/local_rule_inventory.py
target/certora-review-2026-12-09 > certora/local-rule-inventory.tsv`.

`./certora/compile_all.sh` passed: all 397 rules compile in their focused
features, all conf paths/features are canonical, and `check_orphans.py` found
zero orphan or dead rules. `make certora-wasm` rebuilt the 32 focused Wasm
artifacts; `check_wasm_artifacts.py` passes. These are preparation gates, not
proof verdicts. The earlier `target/certora-local-logs/` results were against
stale artifacts and are excluded from the current-verdict column.

| Layer | Confs | Rules | What a local proof can cover |
|---|---:|---:|---|
| Common | 23 | 110 | Pure fixed-point, rates, indexes, LP, and value math within each rule's stated domain. |
| Controller | 70 | 183 | Pure boundary/bonus lemmas, plus one-call controller behavior conditional on pool, price, NFT, and storage summaries. |
| Pool | 11 | 67 | Pool-side accounting for one seeded market; token transfers and controller books are outside these rules. |
| Price aggregator | 15 | 37 | Price math and single-call admission/freshness logic; external provider observations are summarized. |

There are 257 assertion rules, 94 satisfy witnesses, and 46 revert-shaped
rules. `check_orphans.py` checks the sanity mode and witness mapping, but a
mapping is not a successful reachability proof. For assertion rules using
`rule_sanity: advanced`, `Verified: <rule>-Assertions` plus a *violated*
`rule_not_vacuous_tac` is the expected non-vacuity signal. A `SANITY_FAILED`
is not a proof.

## Fresh local sample on current Wasm

Each sample used `run-rules-local.sh`, one rule per process, `-Xmx8g`, local
split parallelism off, and a 180-second wrapper cap, which lowered the
per-query SMT timeout to 120 seconds. Logs are in
`target/certora-review-2026-12-09/`. Only a completed assertion verdict and
the expected advanced-sanity result count as verified.

| Conf / rule | Fresh result | Solver time or observed limit |
|---|---|---|
| `common/value-math`: `hf_saturating_unit_debt_identity` | Verified and non-vacuous | 19 s assertion solve |
| `common/math`: `ray_mul_identity_widened` | Verified and non-vacuous | 107 s assertion + 24 s sanity |
| `pool/flash-loan-accounting`: `flash_repayment_terms_recover_principal_and_fee` | Verified and non-vacuous | 1 s assertion solve |
| `price-aggregator/scaled-math`: `scaled_price_pins_half_up_rounding_native` | Verified and non-vacuous | 95 s assertion + 26 s sanity |
| `controller/liquidation-bonus`: `bonus_is_base_at_or_above_target` | Verified and non-vacuous | under 1 s assertion solve |
| `controller/hf-formula`: `health_factor_formula_zero_debt` | No verdict | Killed at 180 s during initial transformations |
| `pool/seize-settle-accounting`: `net_settle_conserves_cash_and_both_scaled_totals` | No verdict | Killed at 180 s during initial transformations; repeated logical-equality errors |
| `pool/position-accounting`: `full_withdraw_burns_entire_position` | No verdict | Killed at 180 s during initial transformations; repeated logical-equality errors |

The fast flash rule proves the real `flash::terms` arithmetic. It does not
execute a callback or transfer. The controller bonus rule is pure arithmetic,
not an end-to-end liquidation proof. The three killed rules are neither verified
nor violated. Older formula and net-settlement attempts at 240–300 seconds
reached the same transformation barrier; simply raising the SMT query timeout
cannot fix a pre-query stall.

## Local feasibility by family

1. **Run locally first:** pure common math and rate lemmas, controller pure
   bonus/boundary lemmas, oracle scaled/freshness/tolerance math, and pool
   `flash::terms`. Each still needs its own fresh verdict and sanity result.
   A proof of one split branch does not cover its sibling branch.
2. **Try one at a time:** pool position, fee, guard, and state-invariant rules;
   controller one-call gates and solvency; oracle stateful endpoints. The
   current artifacts compile, but there is no current local verdict for most
   rules. The sampled full-withdraw rule did not return in 180 seconds. These
   require explicit fixture and summary review before a security claim.
3. **Known local blockers:** `pool-lifecycle` and `lp-math-stable` are documented
   as hosted-only; `lp-math-isqrt` cannot currently be proved by Sunbeam's
   nondeterministic U256 comparison abstraction. The real controller
   health-factor formula and pool net-settlement accounting stalled before
   solving in the fresh local sample. Hosted runs or a smaller equivalent
   encoding are needed; a wrapper timeout is not evidence either way.

The controller pool hooks return nondeterministic constrained summaries. The
repay summary, for example, bounds `actual_amount` and the new debt shares
separately but does not prove their conversion equation. Pool-side rules or
Lean proofs must establish that equation; a controller verdict alone cannot.
The common `simulate_update_indexes_summary` also replaces the production
function in Certora pool builds, and oracle provider reads are summarized.
`certora/README.md` documents the remaining scope limits.

## Time estimate on this machine

The machine has 24 logical CPUs and 125 GiB RAM. Java 21 and Z3, CVC4,
CVC5, Yices, and Bitwuzla are on `PATH`; these samples were not blocked by a
missing solver installation. Each local prover process reserves up to 8 GiB.
`run-local-ci.sh` uses up to 10 parallel rules *within*
one conf but processes confs sequentially. `run_profile.py --local` defaults
to one rule at a time. The table below counts conf waves at 10 jobs; it is an
upper planning bound if every rule reaches the stated wrapper cap, not a
prediction that the rules will prove.

| Profile | Confs | Rule runs | Sum of SMT query budgets | 10-job waves | Wall cap at 900 s/rule |
|---|---:|---:|---:|---:|---:|
| `sanity` | 42 | 93 | 21.4 h | 42 | 10.5 h |
| `fast` | 21 | 109 | 18.2 h | 23 | 5.8 h |
| `core` | 51 | 181 | 44.3 h | 55 | 13.8 h |
| `heavy` | 5 | 14 | 6.7 h | 5 | 1.2 h |
| `all` | 119 | 397 | 90.6 h | 125 | 31.2 h |

The 900-second default cuts the 1800-second heavy budgets and may kill a
stateful rule before it returns. A 1860-second cap raises the `all` 10-job
wall cap to 64.6 hours, plus build and orchestration. Initial transformations,
advanced sanity solves, memory contention, and sequential conf startup make
actual runtime variable. On this warm checkout the focused Wasm rebuild took
minutes; allow longer for a cold build. A focused batch of 5–10 selected rules
is a tens-of-minutes exercise. The six default local CI confs contain 34
rules and have six 10-job waves, so the 900-second wrapper alone bounds them
at about 1.5 hours plus build and startup. A full local sweep is a many-hour
job and still cannot close the documented local blockers.

For a real proof report, run selected confs on fresh artifacts, preserve each
verdict log and artifact hash, and require `VERIFIED` plus the corresponding
sanity or satisfy witness. The local CI workflow currently warns on `KILLED`,
`TIMEOUT`, and missing prover installation, so a green workflow is not by
itself a proof count.
