# Transfer liquidation source boundary

`ControllerAeneas.Proofs.TransferSeizure` proves the source-level action list
built for Transfer liquidation before the external Pool withdraw batch.

| Theorem | Claim |
|---|---|
| `apply_transfer_loop_spec` | The loop preserves the account and modelled cache and appends one ordered Pool withdraw entry per seizure. Each entry carries the exact hub asset, requested token amount, prior held scaled position, and protocol fee. |
| `apply_liquidation_seizures_eq` | The extracted function is exactly action construction followed by `apply_withdraw_batch` with `WithdrawKind::Liquidation` and `PositionAction::LiqSeize`. |
| `apply_returned_plan_transfer_eq` | A returned plan with distinct supply-map keys supplies every position lookup required by the action builder. Only the explicit seizure-flag premise remains before the external batch. |

The proof deliberately stops at `positions.apply_withdraw_batch`, which is
opaque in the extraction. It does not prove Pool share burning, token payout,
fee booking, events, persistence, authorization, exact public errors, or
rollback. Those remain linked release-Wasm/Host obligations, so these theorems
receive source-level evidence only and no branch or endpoint credit.

## Validation

- `TransferSeizure.lean` elaborates with warnings treated as errors.
- The aggregate ControllerAeneas root audits 4,207 declarations and reports
  only `propext`, `Quot.sound`, and `Classical.choice`.
- A disposable mutation that forwarded `protocol_fee + 1` instead of the
  entry's exact protocol fee failed at the `TransferActionOf` head relation.
