# Lending verification plan addition

This addition continues the [accepted lending security plan](https://chatgpt.com/space/page_339693074c748191b55ad8536223b05e) and its [proof design brief](https://chatgpt.com/space/page_2f2889de853c81918954291d5fc18ae7).
Assume admitted prices are correct. Verify how the contracts consume those
prices, apply risk parameters, and handle rejected price inputs.

## Baseline and release criteria

At `46ad2b2a`, the Protocol 28 candidate has a passing native and Lean replay
suite, 57 evidence registrations, and 44 open whole-endpoint obligations across
22 export and mode combinations. The strict checker currently reports a fixed
list and exits with status 3. The strategy replay covers distinct-asset
`swap_debt` with a fixture router. Protocol 30 import coverage in Soroban Lean
does not establish metered correspondence for this Protocol 28 release.

The lending milestone passes when each of the 44 obligations has a reviewed
endpoint statement, a kernel- and axiom-checked proof bound to the candidate
artifacts, and the required enforcing Host replay. The proof starts at the
public request and accounts for the return or exact rejection, ledger, token
changes, authorization, and committed events. The strict gate must reject
missing evidence and stale artifacts. Protocol-wide assurance also requires
writer coverage beyond these exports and a production correspondence theorem.

Each endpoint check should import its reviewed specification and require the
proof to inhabit that exact type. Bind the proof entry to the export, mode,
outcome, Protocol 28 Wasm hashes, and Soroban Lean revision. Audit the theorem
and its dependencies before accepting the entry. Check that the success
preconditions admit reachable fixture states and that each rejection theorem
states the precedence of earlier guards. A replay or a theorem about an
internal frame earns its own inventory record.

## Work units

| Unit | Work and acceptance check |
| --- | --- |
| 1. Whole exports | Start from the existing Supply prefix and Pool dispatch proofs. For each endpoint, audit the assumptions at each handoff, then discharge them from the preceding trace. Prove at least one success branch and one exact late rejection before extending the statement to all specified branches. Keep the 44 strict obligations open until their reviewed types pass. Make the gate consume proof results as complete endpoint statements land. |
| 2. Universal coverage | Define valid starting ledgers and requests. Quantify over positions, token amounts, rounding boundaries, permitted assets, batch ordering, batch duplicates and authorization modes. Pair each branch family with a candidate-Wasm replay. Record which cases follow from a theorem and which are fixture evidence. |
| 3. Production correspondence | Start with one Protocol 28 transaction and the exact native call boundary. Relate module resolution, Host imports, authorization, footprint and TTL, CPU and memory budget, nested traps, and committed output. Track the native-to-model relation separately from interpreter fuel and from Protocol 30 import coverage. Reuse that relation for later endpoints when its premises hold. |
| 4. Reachable invariants | State ledger invariants for cash, indexed debt and supply shares, spoke usage, ownership, and parameters. Establish them at initialization and migrations. Prove preservation by each writer, including configuration changes, reserve and revenue paths, and liquidation. Discharge the admission and arithmetic range assumptions from the ledger relation. |
| 5. Authorization | Cover public caller, owner, active delegate, third-party repay and liquidation, and the Pool's Controller authorization. Bind nested authorization to exact contract, symbol and arguments. Add contract accounts, router and receiver callbacks, reentry prevention, and rollback after a later failure. Existing Credit must retain ownership for the authorized same-spoke account and reject the wrong spoke. |
| 6. Strategy composition | Extend `swap_debt` with late final-risk rejection, then close the proof over Pool funding, measured router effects, repayment and refunds. Reuse the result for `multiply`, `swap_collateral` and collateral-funded repayment, including same-market net settlement. Then verify both flash paths and Blend migration. Identify the router or callback artifact or state the exact behavior required of it. Preserve the withdrawal full-close rule in every applicable path. |

Use the existing four endpoint ownership areas for independent work. Keep
shared interfaces and the candidate gate under one integrator. Local proofs
own lending policy. Soroban Lean owns reusable Host, VM and SDK semantics.

## Execution order

1. Recheck the baseline inventory and replay runner. Exercise a late
   `swap_debt` rejection after an observable repayment, with identical rollback
   in the enforcing Host and Lean. This tests the last handoff in the first
   strategy chain.
2. Extend checked public traces at the first unsupported handoff. Review the
   exact Lean type and derive its premises before claiming endpoint coverage.
   Develop the first Protocol 28 production relation and writer inventory
   alongside these endpoint proofs.
3. Integrate each proof and replay as an independently checkable unit. Rerun
   the complete candidate suite before changing any release status. If a
   proof does not advance, record the failed premise and move to an independent
   obligation while the premise is resolved.

The candidate gate is rerunnable from [run.sh](run.sh). The evidence inventory
records the claim and boundary of each proof and replay. The
[decision log](assurance-decisions.tsv) records the order and outcomes.
