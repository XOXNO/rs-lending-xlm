# Flash position: unelaborated Aeneas draft and Soroban boundary

Status: **unelaborated draft**. This checkpoint was authored under an explicit
instruction not to run Lean, Lake, Cargo, native replay, or any prover. The
module is intentionally not imported by `PoolAeneas.lean` and must receive
zero checked-source, endpoint, and production credit until it passes later
warning-as-error elaboration and the standard axiom audit.

Draft module:
`PoolAeneas/Proofs/FlashPositionVerticalDraft.lean`.

## Correct source path

Controller `flash_position` does not execute the Pool flash-loan
`ops.flash.terms` and `ops.flash.finalize` functions. It executes the Pool
strategy accounting leg with `charge_fee = false`, forwards the measured debt
receipt to the callback, measures collateral returned by the callback, and
supplies each positive collateral receipt.

Therefore `FlashVerticalSummary` is not valid evidence for `flash_position`.
It proves the separate fee-charging `flash_loan` path. Reusing its fee booking
or repayment-balance conclusions here would describe code that this endpoint
does not call.

## Draft theorem inventory

`flash_position_debt_leg_draft_spec` specializes the existing strategy proof
to `charge_fee = false`. If it elaborates, it establishes:

* successful execution proves asset-to-Ray representability;
* the fee and fee-share booking are exactly zero;
* debt shares are the exact positive ceiling;
* account debt and Pool borrowed shares increase identically;
* the Pool mutation's `actual_amount` and `amount_received` fields both equal
  the requested gross amount;
* Pool cash decreases by that exact amount;
* revenue and supplied shares remain unchanged;
* `PoolInv`, the entry-value ceiling, value ceiling and complete cache frame
  hold.

`flash_position_collateral_leg_draft_spec` reuses the Supply vertical for one
independently successful Pool Supply receipt. It preserves the exact share
floor, position/Pool share equality, cash receipt, remainder bounds, invariant,
entry ceiling and frame. Positivity follows only after a later Controller
bridge proves that the measured receipt passed to the Pool is positive.

`flash_position_one_collateral_source_draft_spec` packages one fee-free debt
leg and one independently successful collateral leg. It deliberately makes no
claim that the callback produced that collateral or that the Controller passed
the measured amount to Pool Supply.

The draft also contains extracted Pool-leg first results for negative amount,
negative incoming position and renewal failure after both validations, plus a
ceiling-versus-floor debt rounding negative control. These are not public
Controller error theorems.

## Smallest missing source lemma

A truthful whole-flow composition needs a Controller extraction/refinement
lemma with the following substance:

`flash_position_callback_measurement_links_pool_legs`:

1. the successful fee-free strategy result equals the Controller's measured
   debt-token receipt;
2. the forwarded receiver delta equals that measured receipt;
3. callback execution returns under the flash guard;
4. each collateral baseline/delta is measured exactly;
5. the positive deltas, in production iteration order, are exactly the amounts
   passed to the sequential Pool Supply calls;
6. zero deltas are omitted, every minimum is met, and at least one positive
   collateral remains;
7. the Controller commits the returned debt and supply positions and spoke
   usage deltas.

No current Aeneas Controller declaration models that callback/measurement
pipeline. Assuming the seven conclusions as a generic premise would merely
rename the missing endpoint proof, so this draft stops at the independent Pool
legs.

## Remaining linked Wasm/Host obligations

Even after the draft elaborates, the exact pinned artifacts must still prove:

1. public argument decoding, caller authorization, account ownership or
   creation, Position NFT effects, spoke binding and mode checks;
2. receiver Wasm validation, receiver/controller/Pool inequality, hub and
   flashloanability checks;
3. collateral/refund list limits, uniqueness, listed-asset checks, minimums
   and exact first-error precedence;
4. oracle/index reads and pre/post-callback risk checks;
5. flash-guard reentrancy behavior and exact callback authorization tree;
6. debt token measurement, forwarding, callback effects, collateral
   measurement, sequential supplies and listed-asset refunds;
7. the before/after `FlashPositionClosed` checks and optional account pruning;
8. Controller, Pool and Position NFT storage, TTL and exact unrelated-state
   frames;
9. emitted events and order;
10. exact Soroban errors, traps, Host budget failures and atomic outer rollback;
11. artifact hashes, native Protocol 28 replay and separately metered
    production correspondence for the same Wasm bytes.

Until these are composed through `LinkedArtifact.Satisfies` and
`LinkedLedger.runExport`, `flash_position` remains at zero whole-endpoint and
zero production-verification credit.
