/-
The source-level arithmetic and ownership boundaries used by an existing-
account Credit liquidation.

This file deliberately does not model the public Soroban call, authorization,
the Pool fee-seizure child call, storage persistence, events, or transaction
rollback. Those effects remain obligations of the linked Soroban proof.
-/
import ControllerAeneas.Proofs.Apply
import ControllerAeneas.Proofs.Plan

open Aeneas Aeneas.Std Result
open Aeneas.Std.ControlFlow
open FixedPoint.Spec FixedPoint.HalfUpSpec
open controller_aeneas

namespace ControllerAeneas.Proofs

set_option maxHeartbeats 2000000

/-- The post-debit row used by the Credit loop's account write and event.
The event retains this row even when the account map removes it at zero. -/
noncomputable def creditShareDebitPosition (env : Env) (account : types.Account)
    (entry : types.SeizeEntry) : Result types.AccountPosition := do
  let position ← positions.get_supply_position_or_panic env account entry.hub_asset
  let remaining ← math.fp.Ray.checked_sub position.scaled_amount env entry.scaled_amount
  ok {position with scaled_amount := remaining}

/-- The seized borrower's in-memory account update for a Credit leg. -/
noncomputable def creditShareDebit (env : Env) (account : types.Account)
    (entry : types.SeizeEntry) : Result types.Account := do
  let position ← creditShareDebitPosition env account entry
  supply_position.update_or_remove_supply_position account entry.hub_asset position

/-- Add the exact positive fee from this seizure to the child request. -/
noncomputable def appendCreditFee (env : Env) (fees : List types.PoolSeizeEntry)
    (entry : types.SeizeEntry) : Result (List types.PoolSeizeEntry) := do
  let (fee, _) ← positions.liquidation.math.split_seized_shares env
    entry.scaled_amount entry.bonus_scaled entry.liquidation_fees
  if 0 < fee.val then
    ok (fees ++ [⟨entry.hub_asset, .Deposit, ⟨fee⟩⟩])
  else ok fees

private theorem bind_returned {input : Result α} {next : α → Result β} {out : β}
    (returned : input >>= next = ok out) :
    ∃ value, input = ok value ∧ next value = ok out := by
  cases input <;> simp_all

theorem credit_body_debits (env : Env) (account receiver : types.Account)
    (entry : types.SeizeEntry) (rest : List types.SeizeEntry) (ctx : context.Context)
    (fees : List types.PoolSeizeEntry) {out}
    (returned : positions.liquidation.apply.apply_liquidation_share_credit_loop.body
      env (entry :: rest) account receiver ctx fees = ok out) :
    ∃ nextAccount nextReceiver nextContext nextFees,
      out = cont (rest, nextAccount, nextReceiver, nextContext, nextFees) ∧
      creditShareDebit env account entry = ok nextAccount ∧
      appendCreditFee env fees entry = ok nextFees := by
  simp only [positions.liquidation.apply.apply_liquidation_share_credit_loop.body,
    aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
    bind_ok, ray_from_same] at returned
  obtain ⟨_, _, returned⟩ := bind_returned returned
  obtain ⟨⟨fee, receiverShares⟩, splitFee, returned⟩ := bind_returned returned
  obtain ⟨⟨⟩, _, returned⟩ := bind_returned returned
  obtain ⟨_, _, returned⟩ := bind_returned returned
  obtain ⟨_, _, returned⟩ := bind_returned returned
  obtain ⟨⟨⟩, _, returned⟩ := bind_returned returned
  obtain ⟨position, found, returned⟩ := bind_returned returned
  obtain ⟨remaining, subtracted, returned⟩ := bind_returned returned
  obtain ⟨nextAccount, updated, returned⟩ := bind_returned returned
  have debit : creditShareDebit env account entry = ok nextAccount := by
    simp only [creditShareDebit, creditShareDebitPosition, found, subtracted, updated, bind_ok]
  obtain ⟨_, _, returned⟩ := bind_returned returned
  obtain ⟨⟨nextReceiver, _⟩, _, returned⟩ := bind_returned returned
  obtain ⟨feePositive, checkedFee, returned⟩ := bind_returned returned
  have flag : decide (0 < fee.val) = feePositive := by
    simpa [ray_gt, math.fp.Ray.ZERO] using checkedFee
  subst feePositive
  by_cases positive : 0 < fee.val
  · simp only [positive, decide_true, ↓reduceIte] at returned
    obtain ⟨nextContext, _, returned⟩ := bind_returned returned
    obtain ⟨key, cloned, returned⟩ := bind_returned returned
    obtain ⟨raw, cast, returned⟩ := bind_returned returned
    obtain ⟨nextFees, pushed, finished⟩ := bind_returned returned
    have continued : out = cont (rest, nextAccount, nextReceiver, nextContext, nextFees) := by
      simpa only [ok.injEq] using finished.symm
    have cloneKey : types.HubAssetKey.Insts.CoreCloneClone.clone entry.hub_asset =
        ok entry.hub_asset := by
      cases entry.hub_asset
      simp [types.HubAssetKey.Insts.CoreCloneClone.clone, lift, core.clone.impls.CloneU32.clone,
        aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone]
    have keyEq := Result.ok_injective (cloneKey.symm.trans cloned)
    subst key
    have rawEq : fee = raw := by simpa [math.fp.Ray.raw] using cast
    subst raw
    exact ⟨nextAccount, nextReceiver, nextContext, nextFees, continued, debit,
      by simpa [appendCreditFee, splitFee, positive, aeneas_soroban_shim.Vec.push_back] using pushed⟩
  · simp only [positive, decide_false, Bool.false_eq_true, ↓reduceIte, ok.injEq] at returned
    exact ⟨nextAccount, nextReceiver, _, fees, returned.symm, debit,
      by simp [appendCreditFee, splitFee, positive]⟩

/-- A successful extracted Credit loop derives both the borrower debits
and the exact ordered Pool request, with zero fees omitted. -/
theorem credit_loop_projections (env : Env) (entries : List types.SeizeEntry)
    (account receiver : types.Account) (ctx : context.Context) (fees : List types.PoolSeizeEntry)
    {out : types.Account × types.Account × context.Context × List types.PoolSeizeEntry}
    (returned : positions.liquidation.apply.apply_liquidation_share_credit_loop
      entries env account receiver ctx fees = ok out) :
    entries.foldlM (creditShareDebit env) account = ok out.1 ∧
      entries.foldlM (appendCreditFee env) fees = ok out.2.2.2 := by
  induction entries generalizing account receiver ctx fees with
  | nil =>
    unfold positions.liquidation.apply.apply_liquidation_share_credit_loop at returned
    rw [loop] at returned
    simp [positions.liquidation.apply.apply_liquidation_share_credit_loop.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next] at returned
    subst out
    exact ⟨rfl, rfl⟩
  | cons entry rest ih =>
    unfold positions.liquidation.apply.apply_liquidation_share_credit_loop at returned
    rw [loop] at returned
    obtain ⟨step, body, returned⟩ := bind_returned returned
    obtain ⟨nextAccount, nextReceiver, nextContext, nextFees, rfl, debit, fee⟩ :=
      credit_body_debits env account receiver entry rest ctx fees body
    simp only [List.foldlM_cons, debit, fee, bind_tc_ok]
    exact ih nextAccount nextReceiver nextContext nextFees returned

/-- The extracted fee list contains only positive deposit-side entries. -/
theorem credit_fee_entries_deposits (env : Env) (entries : List types.SeizeEntry)
    (before fees : List types.PoolSeizeEntry)
    (ran : entries.foldlM (appendCreditFee env) before = ok fees)
    (initial : ∀ fee ∈ before, fee.side = .Deposit ∧ 0 < fee.position.scaled_amount.val) :
    ∀ fee ∈ fees, fee.side = .Deposit ∧ 0 < fee.position.scaled_amount.val := by
  induction entries generalizing before with
  | nil =>
    change ok before = ok fees at ran
    rw [← Result.ok_injective ran]
    exact initial
  | cons entry rest ih =>
    rw [List.foldlM_cons] at ran
    obtain ⟨next, added, ran⟩ := bind_returned ran
    apply ih next ran
    unfold appendCreditFee at added
    obtain ⟨⟨amount, _⟩, _, added⟩ := bind_returned added
    by_cases positive : 0 < amount.val
    · have kept : before ++ [⟨entry.hub_asset, .Deposit, ⟨amount⟩⟩] = next := by
        simpa [positive] using added
      rw [← kept]
      intro fee member
      rcases List.mem_append.mp member with member | member
      · exact initial fee member
      · have same := List.mem_singleton.mp member
        subst fee
        exact ⟨rfl, positive⟩
    · have kept : before = next := by simpa [positive] using added
      rwa [← kept]

/-- Successful Credit application returns exactly the account obtained by
applying the checked share debits to the borrower, in the supplied seizure
order. A fee call may affect success and context, but its result carries no
additional borrower account. -/
theorem applied_share_credit_debits (env : Env) (account receiver : types.Account)
    (entries : List types.SeizeEntry) (ctx : context.Context)
    {out : types.Account × types.Account × context.Context}
    (returned : positions.liquidation.apply.apply_liquidation_share_credit
      env account receiver entries ctx = ok out) :
    entries.foldlM (creditShareDebit env) account = ok out.1 := by
  simp only [positions.liquidation.apply.apply_liquidation_share_credit,
    aeneas_soroban_shim.Vec.new, aeneas_soroban_shim.Vec.iter, bind_ok] at returned
  obtain ⟨⟨nextAccount, nextReceiver, nextContext, fees⟩, loopResult, returned⟩ :=
    bind_returned returned
  have folded := (credit_loop_projections env entries account receiver ctx [] loopResult).1
  simp only [aeneas_soroban_shim.Vec.is_empty, bind_ok] at returned
  change (if (fees : List _).isEmpty then ok (nextAccount, nextReceiver, nextContext)
    else do
      let (pool, finalContext) ← context.Context.cached_pool_address nextContext
      external.pool.pool_seize_positions_call env pool fees
      ok (nextAccount, nextReceiver, finalContext)) = ok out at returned
  split at returned
  · exact folded.trans (congrArg (fun r : types.Account × types.Account × context.Context =>
      ok r.1) (by simpa only [ok.injEq] using returned))
  · obtain ⟨⟨_, _⟩, _, returned⟩ := bind_returned returned
    obtain ⟨⟨⟩, _, returned⟩ := bind_returned returned
    exact folded.trans (congrArg (fun r : types.Account × types.Account × context.Context =>
      ok r.1) (by simpa only [ok.injEq] using returned))

open Classical in
/-- A debit against a held row subtracts exactly the permitted scaled shares.
Only that row changes, and its original risk parameters are preserved if
the new balance is nonzero. -/
theorem creditShareDebit_raw_row (env : Env) (account : types.Account)
    (entry : types.SeizeEntry) (raw : types.AccountPositionRaw)
    (found : mapLookup account.supply_positions entry.hub_asset = some raw)
    (nonnegative : 0 ≤ entry.scaled_amount.val)
    (withinHoldings : entry.scaled_amount.val ≤ raw.scaled_amount.val) :
    ∃ remaining : Std.I128,
      remaining.val = raw.scaled_amount.val - entry.scaled_amount.val ∧
      creditShareDebit env account entry = (do
        let updated := {raw with scaled_amount := remaining}
        let rows ←
          if remaining = 0#i128 then
            ok ((account.supply_positions : List _).filter
              (fun row => decide (row.1 ≠ entry.hub_asset)))
          else
            aeneas_soroban_shim.Map.set account.supply_positions entry.hub_asset updated
        ok {account with supply_positions := rows}) := by
  have cloned : types.HubAssetKey.Insts.CoreCloneClone.clone entry.hub_asset = ok entry.hub_asset := by
    cases entry.hub_asset
    simp [types.HubAssetKey.Insts.CoreCloneClone.clone, lift, core.clone.impls.CloneU32.clone,
      aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone]
  obtain ⟨pos, converted, shares, lt, bonus, ltv, fees⟩ :=
    spec_imp_eq_ok (account_position_from_spec raw)
  have read : positions.get_supply_position_or_panic env account entry.hub_asset = ok pos := by
    simp [positions.get_supply_position_or_panic, cloned, map_get_eq, found,
      core.option.Option.unwrap_or_else, core.convert.IntoFrom.into, converted]
  obtain ⟨remaining, subtracted, difference⟩ := spec_imp_eq_ok
    (sz_ray_checked_sub_val env pos.scaled_amount entry.scaled_amount nonnegative
      (shares ▸ withinHoldings))
  have castBack (x : Std.I128) (u : Std.U32) (same : x.val = u.val) :
      IScalar.hcast .U32 x = u := by
    apply UScalar.eq_of_val_eq
    rw [IScalar.hcast_val_eq, same]
    have bound := u.hBounds
    simp only [UScalarTy.numBits] at bound ⊢
    rw [Int.emod_eq_of_lt (by omega) (by omega)]
    simp
  refine ⟨remaining, shares ▸ difference, ?_⟩
  simp only [creditShareDebit, creditShareDebitPosition, read, subtracted, bind_ok, update_or_remove_supply_position_exact,
    supply_position_row_exact]
  by_cases zero : remaining = 0#i128 <;>
    simp [zero, castBack _ _ lt, castBack _ _ bonus, castBack _ _ ltv, castBack _ _ fees]

open Classical in
/-- On a map with a unique row for the seized key, keep the prefix and
suffix in order while replacing that row or dropping it at zero. -/
theorem creditShareDebit_at_row (env : Env) (account : types.Account)
    (entry : types.SeizeEntry) (raw : types.AccountPositionRaw)
    (before after : List (types.HubAssetKey × types.AccountPositionRaw))
    (rows : account.supply_positions = before ++ (entry.hub_asset, raw) :: after)
    (unique : entry.hub_asset ∉ (before ++ after).map Prod.fst)
    (nonnegative : 0 ≤ entry.scaled_amount.val)
    (withinHoldings : entry.scaled_amount.val ≤ raw.scaled_amount.val) :
    ∃ updated : types.AccountPositionRaw,
      updated.scaled_amount.val = raw.scaled_amount.val - entry.scaled_amount.val ∧
      updated.liquidation_threshold = raw.liquidation_threshold ∧
      creditShareDebit env account entry =
        ok {account with supply_positions :=
          before ++ ([(entry.hub_asset, updated)].filter
            (fun row => row.2.scaled_amount != 0#i128)) ++ after} := by
  have different (row : types.HubAssetKey × types.AccountPositionRaw)
      (member : row ∈ before ++ after) : row.1 ≠ entry.hub_asset :=
    fun equal => unique (List.mem_map.mpr ⟨row, member, equal⟩)
  have beforeNe : ∀ row ∈ before, row.1 ≠ entry.hub_asset :=
    fun row member => different row (List.mem_append_left _ member)
  have afterNe : ∀ row ∈ after, row.1 ≠ entry.hub_asset :=
    fun row member => different row (List.mem_append_right _ member)
  have absent : before.find? (fun row => decide (row.1 = entry.hub_asset)) = none :=
    List.find?_eq_none.mpr (fun row member => by simpa using beforeNe row member)
  have found : mapLookup account.supply_positions entry.hub_asset = some raw := by
    rw [rows]
    simp [mapLookup, List.find?_append, absent]
  obtain ⟨remaining, difference, update⟩ :=
    creditShareDebit_raw_row env account entry raw found nonnegative withinHoldings
  refine ⟨{raw with scaled_amount := remaining}, difference, rfl, ?_⟩
  rw [update, rows]
  by_cases zero : remaining = 0#i128
  · have keepBefore : before.filter (fun row => decide (row.1 ≠ entry.hub_asset)) = before :=
      List.filter_eq_self.mpr (fun row member => by simp [beforeNe row member])
    have keepAfter : after.filter (fun row => decide (row.1 ≠ entry.hub_asset)) = after :=
      List.filter_eq_self.mpr (fun row member => by simp [afterNe row member])
    simp only [decide_not] at keepBefore keepAfter
    simp [zero, keepBefore, keepAfter]
  · have keep (orig : List (types.HubAssetKey × types.AccountPositionRaw))
        (keys : ∀ row ∈ orig, row.1 ≠ entry.hub_asset) :
        orig.map (fun row => if row.1 = entry.hub_asset then
          (entry.hub_asset, {raw with scaled_amount := remaining}) else row) = orig := by
      conv => rhs; rw [← List.map_id orig]
      exact List.map_congr_left (fun row member => by simp [keys row member])
    simp [zero, aeneas_soroban_shim.Map.set, List.any_append, keep before beforeNe,
      keep after afterNe]

/-- The share debits preserve the borrow map and account metadata. -/
theorem credit_debits_account_frame (env : Env) (entries : List types.SeizeEntry)
    (account out : types.Account)
    (debits : entries.foldlM (creditShareDebit env) account = ok out) :
    out = {account with supply_positions := out.supply_positions} := by
  induction entries generalizing account with
  | nil =>
    change ok account = ok out at debits
    have same : account = out := by simpa only [ok.injEq] using debits
    subst out
    rfl
  | cons entry rest ih =>
    simp only [List.foldlM_cons] at debits
    obtain ⟨next, debit, restDebits⟩ := bind_returned debits
    unfold creditShareDebit at debit
    obtain ⟨_, _, debit⟩ := bind_returned debit
    rw [update_or_remove_supply_position_exact] at debit
    obtain ⟨_, _, debit⟩ := bind_returned debit
    obtain ⟨rows, _, debit⟩ := bind_returned debit
    have nextEq : next = {account with supply_positions := rows} := by
      simpa only [ok.injEq] using debit.symm
    have finalEq := ih next restDebits
    conv at finalEq => rhs; rw [nextEq]
    exact finalEq

/-- Recover the ordered post-debit rows used to publish the borrower's
gross seizure deltas. Each leg starts from the previous leg's account. -/
noncomputable def creditSeizureRows (env : Env) (account : types.Account) :
    List types.SeizeEntry → Result (types.Account × List (types.SeizeEntry × types.AccountPosition))
  | [] => ok (account, [])
  | entry :: rest => do
    let position ← creditShareDebitPosition env account entry
    let next ← supply_position.update_or_remove_supply_position account entry.hub_asset position
    let (final, positions) ← creditSeizureRows env next rest
    ok (final, (entry, position) :: positions)

theorem credit_seizure_rows_from_debits (env : Env) (entries : List types.SeizeEntry)
    (account out : types.Account)
    (debits : entries.foldlM (creditShareDebit env) account = ok out) :
    ∃ rows, creditSeizureRows env account entries = ok (out, rows) ∧ rows.map Prod.fst = entries := by
  induction entries generalizing account with
  | nil =>
    change ok account = ok out at debits
    obtain rfl := ok.injEq.mp debits
    exact ⟨[], rfl, rfl⟩
  | cons entry rest ih =>
    rw [List.foldlM_cons] at debits
    obtain ⟨next, head, tail⟩ := bind_returned debits
    unfold creditShareDebit at head
    obtain ⟨position, computed, written⟩ := bind_returned head
    obtain ⟨rows, traced, ordered⟩ := ih next tail
    refine ⟨(entry, position) :: rows, ?_, by simp [ordered]⟩
    simp only [creditSeizureRows, computed, written, traced, bind_ok]
    rfl

/-- Credit seizure preserves the borrower's debt map, owner and spoke ID.
In particular, the later health check uses the debt map passed to Credit
application by the repayment stage. -/
theorem applied_share_credit_account_frame (env : Env) (account receiver : types.Account)
    (entries : List types.SeizeEntry) (ctx : context.Context)
    {out : types.Account × types.Account × context.Context}
    (returned : positions.liquidation.apply.apply_liquidation_share_credit
      env account receiver entries ctx = ok out) :
    out.1 = {account with supply_positions := out.1.supply_positions} :=
  credit_debits_account_frame env entries account out.1
    (applied_share_credit_debits env account receiver entries ctx returned)

/-! ## Exact share split used by Credit -/

/-- The Credit allocation consumes every seized share exactly.  The protocol
fee is the ceiling of the bonus-share fee, never exceeds the bonus, and the
receiver therefore keeps at least the non-bonus part of the seizure. -/
theorem existing_credit_split_spec (env : Env) (seized bonus : math.fp.Ray)
    (feeRate : Std.U32) (bonusNonnegative : 0 ≤ bonus.val)
    (bonusBounded : bonus.val ≤ seized.val) (feeAdmitted : (feeRate.val : Int) < 10^4) :
    positions.liquidation.math.split_seized_shares env seized bonus feeRate ⦃ allocation =>
      IsCeil (bonus.val * feeRate.val) (10^4) allocation.1.val ∧
      allocation.1.val + allocation.2.val = seized.val ∧
      0 ≤ allocation.1.val ∧ allocation.1.val ≤ bonus.val ∧
      0 ≤ allocation.2.val ∧ allocation.2.val ≤ seized.val ∧
      seized.val - bonus.val ≤ allocation.2.val ⦄ := by
  apply WP.spec_mono
    (split_seized_shares_spec env seized bonus feeRate
      bonusNonnegative bonusBounded feeAdmitted)
  rintro allocation ⟨exactFee, conservation, feeNonnegative, feeWithinBonus,
    creditNonnegative, creditWithinSeizure⟩
  exact ⟨exactFee, conservation, feeNonnegative, feeWithinBonus,
    creditNonnegative, creditWithinSeizure, by omega⟩

/-- The split theorem constrains a concrete returning execution: splitting a
100-share seizure with 20 bonus shares and a 50% fee on the bonus returns an
allocation whose two components still sum to all 100 seized shares. -/
theorem existing_credit_split_nonvacuous :
    ∃ allocation,
      positions.liquidation.math.split_seized_shares default
        (100#i128 : math.fp.Ray) (20#i128 : math.fp.Ray) 5000#u32 = ok allocation ∧
      allocation.1.val + allocation.2.val = 100 := by
  obtain ⟨allocation, returns, -, conservation, -, -, -, -, -⟩ := spec_imp_eq_ok
    (existing_credit_split_spec default (100#i128 : math.fp.Ray) (20#i128 : math.fp.Ray)
      5000#u32 (by norm_num) (by norm_num) (by norm_num))
  exact ⟨allocation, returns, conservation⟩

/-- The extracted event calculation reads the final receiver position only
when the net share credit is nonzero. Its token-unit amount uses the same
share split as settlement, followed by index multiplication and asset flooring. -/
theorem share_credit_update_spec (env : Env) (receiver : types.Account) (entry : types.SeizeEntry)
    {fee net : math.fp.Ray}
    (splitShares : positions.liquidation.math.split_seized_shares env entry.scaled_amount
      entry.bonus_scaled entry.liquidation_fees = ok (fee, net))
    (nonnegative : 0 ≤ net.val) :
    (net = 0#i128 → positions.liquidation.apply.share_credit_update env receiver entry = ok none) ∧
    (∀ position : types.AccountPosition, net ≠ 0#i128 →
      positions.get_supply_position_or_panic env receiver entry.hub_asset = ok position →
      0 ≤ entry.market_index.supply_index.val → entry.feed.asset_decimals.val ≤ 27 →
      huD (net.val * entry.market_index.supply_index.val) (10^27) < 2^127 →
      positions.liquidation.apply.share_credit_update env receiver entry ⦃ event =>
        ∃ amount, event = some (position, amount) ∧ amount.val =
          huD (net.val * entry.market_index.supply_index.val) (10^27) /
            10^(27 - entry.feed.asset_decimals.val) ⦄) := by
  have credited : positions.liquidation.apply.credited_shares env entry = ok net := by
    simp [positions.liquidation.apply.credited_shares, ray_from_same, splitShares]
  unfold positions.liquidation.apply.share_credit_update
  simp only [credited, bind_ok, sz_ray_eq, math.fp.Ray.ZERO]
  refine ⟨fun zero => by simp [zero], ?_⟩
  intro position nonzero read indexNonnegative decimals fits
  have nonzeroValue : net.val ≠ (0#i128 : Std.I128).val :=
    fun same => nonzero (IScalar.eq_of_val_eq same)
  simp only [nonzeroValue, decide_false, Bool.false_eq_true, ↓reduceIte, read, bind_ok, ray_from_same]
  step with sz_ray_mul_val env net entry.market_index.supply_index nonnegative indexNonnegative fits
    as ⟨assets, assetsValue⟩
  have assetsNonnegative : 0 ≤ assets.val := by
    rw [assetsValue]
    exact sz_huD_nonneg _ _ (by norm_num) (Int.mul_nonneg nonnegative indexNonnegative)
  step with sz_to_asset_floor_val env assets entry.feed.asset_decimals decimals assetsNonnegative
    as ⟨amount, amountValue⟩
  exact ⟨amount, rfl, by rw [amountValue, assetsValue]⟩

/-! ## Returned plan to exact Credit allocation -/

/-- Every Credit split selected from a returned liquidation plan is backed by
one held supply position.  The plan entry is positive and no larger than that
position; its fee and receiver allocation then conserve the entry exactly.

The `Nodup` premise is the list-model form of the Soroban `Map` key
uniqueness enforced by the host. -/
theorem existing_credit_plan_entry_spec (env : Env) (account : types.Account)
    (payments : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128))
    (cache cache' : context.Context) (plan : positions.liquidation.math.LiquidationPlan)
    (keysUnique : ((account.supply_positions :
      List (types.HubAssetKey × types.AccountPositionRaw)).map Prod.fst).Nodup)
    (planReturns : positions.liquidation.plan.build_liquidation_plan
      env account payments cache = ok (plan, cache'))
    (entry : types.SeizeEntry) (entryInPlan : entry ∈ (plan.seized : List types.SeizeEntry))
    (bonusNonnegative : 0 ≤ entry.bonus_scaled.val)
    (bonusBounded : entry.bonus_scaled.val ≤ entry.scaled_amount.val)
    (feeAdmitted : (entry.liquidation_fees.val : Int) < 10^4) :
    ∃ position : types.AccountPositionRaw,
      mapLookup account.supply_positions entry.hub_asset = some position ∧
      0 < entry.scaled_amount.val ∧
      entry.scaled_amount.val ≤ position.scaled_amount.val ∧
      positions.liquidation.math.split_seized_shares env entry.scaled_amount
        entry.bonus_scaled entry.liquidation_fees ⦃ allocation =>
          IsCeil (entry.bonus_scaled.val * entry.liquidation_fees.val) (10^4)
            allocation.1.val ∧
          allocation.1.val + allocation.2.val = entry.scaled_amount.val ∧
          0 ≤ allocation.1.val ∧ allocation.1.val ≤ entry.bonus_scaled.val ∧
          0 ≤ allocation.2.val ∧ allocation.2.val ≤ entry.scaled_amount.val ∧
          entry.scaled_amount.val - entry.bonus_scaled.val ≤ allocation.2.val ⦄ := by
  obtain ⟨entriesWithinHoldings, -⟩ :=
    build_liquidation_plan_seized_le_held env account payments cache cache' plan
      keysUnique planReturns
  obtain ⟨position, lookupPosition, entryPositive, entryWithinPosition⟩ :=
    entriesWithinHoldings entry entryInPlan
  exact ⟨position, lookupPosition, entryPositive, entryWithinPosition,
    existing_credit_split_spec env entry.scaled_amount entry.bonus_scaled
      entry.liquidation_fees bonusNonnegative bonusBounded feeAdmitted⟩

/-! ## Short-receipt scaling preserves the holding bound -/

/-- A short receipt cannot turn a plan-valid Credit seizure into an
over-seizure.  The scaled entry stays below the original entry and therefore
below the held position.  Its exact fee-plus-receiver conservation is over
the scaled seizure, not the pre-scaling plan value. -/
theorem existing_credit_scaled_plan_entry_spec (env : Env) (account : types.Account)
    (payments : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128))
    (cache cache' : context.Context) (plan : positions.liquidation.math.LiquidationPlan)
    (keysUnique : ((account.supply_positions :
      List (types.HubAssetKey × types.AccountPositionRaw)).map Prod.fst).Nodup)
    (planReturns : positions.liquidation.plan.build_liquidation_plan
      env account payments cache = ok (plan, cache'))
    {received planned : Int} {entry permitted : types.SeizeEntry}
    (entryInPlan : entry ∈ (plan.seized : List types.SeizeEntry))
    (scaled : ScaledEntry received planned entry permitted)
    (receivedNonnegative : 0 ≤ received) (shortReceipt : received < planned)
    (amountNonnegative : 0 ≤ entry.amount.val)
    (bonusNonnegative : 0 ≤ entry.bonus_scaled.val)
    (bonusBounded : entry.bonus_scaled.val ≤ entry.scaled_amount.val)
    (feeAdmitted : (entry.liquidation_fees.val : Int) < 10^4) :
    ∃ position : types.AccountPositionRaw, ∃ fee credit : math.fp.Ray,
      mapLookup account.supply_positions entry.hub_asset = some position ∧
      0 ≤ permitted.scaled_amount.val ∧
      permitted.scaled_amount.val ≤ entry.scaled_amount.val ∧
      permitted.scaled_amount.val ≤ position.scaled_amount.val ∧
      positions.liquidation.math.split_seized_shares env permitted.scaled_amount
        permitted.bonus_scaled permitted.liquidation_fees = ok (fee, credit) ∧
      IsCeil (permitted.bonus_scaled.val * entry.liquidation_fees.val) (10^4) fee.val ∧
      fee.val + credit.val = permitted.scaled_amount.val ∧
      0 ≤ fee.val ∧ fee.val ≤ permitted.bonus_scaled.val ∧
      0 ≤ credit.val ∧ credit.val ≤ permitted.scaled_amount.val := by
  obtain ⟨entriesWithinHoldings, -⟩ :=
    build_liquidation_plan_seized_le_held env account payments cache cache' plan
      keysUnique planReturns
  obtain ⟨position, lookupPosition, entryPositive, entryWithinPosition⟩ :=
    entriesWithinHoldings entry entryInPlan
  obtain ⟨-, -, -, scaledWithinEntry, -, -⟩ :=
    scaled.proportional receivedNonnegative shortReceipt entryPositive.le amountNonnegative
  have scaledWithinPosition : permitted.scaled_amount.val ≤ position.scaled_amount.val :=
    le_trans scaledWithinEntry entryWithinPosition
  obtain ⟨fee, credit, splitReturns, exactFee, conservation, feeNonnegative,
    feeWithinBonus, creditNonnegative, creditWithinSeizure⟩ :=
    scaled_entry_credit_fee_exact env scaled receivedNonnegative shortReceipt
      amountNonnegative bonusNonnegative bonusBounded feeAdmitted
  have scaledNonnegative : 0 ≤ permitted.scaled_amount.val := by omega
  exact ⟨position, fee, credit, lookupPosition, scaledNonnegative, scaledWithinEntry,
    scaledWithinPosition, splitReturns, exactFee, conservation, feeNonnegative,
    feeWithinBonus, creditNonnegative, creditWithinSeizure⟩

/-! ## Receiver ownership boundary -/

/-- A non-empty existing-account Credit application cannot return successfully
unless the receiver and liquidated account belong to the same spoke. -/
theorem existing_credit_nonempty_requires_same_spoke (env : Env)
    (account receiver : types.Account) (seized : List types.SeizeEntry)
    (cache : context.Context) (result : types.Account × types.Account × context.Context)
    (nonempty : seized ≠ [])
    (completed : positions.liquidation.apply.apply_liquidation_share_credit
      env account receiver seized cache = ok result) :
    receiver.spoke_id = account.spoke_id := by
  cases seized with
  | nil => exact (nonempty rfl).elim
  | cons entry remaining =>
    exact applied_share_credit_requires_same_spoke
      env account receiver entry remaining cache result completed

/-- Consequently a wrong-spoke existing Credit is a rejection: it cannot
return an updated account pair.  The extraction reports an assertion failure;
the public contract error code is proved only by the linked Wasm theorem. -/
theorem existing_credit_wrong_spoke_cannot_return (env : Env)
    (account receiver : types.Account) (entry : types.SeizeEntry)
    (remaining : List types.SeizeEntry) (cache : context.Context)
    (result : types.Account × types.Account × context.Context)
    (wrongSpoke : receiver.spoke_id ≠ account.spoke_id) :
    positions.liquidation.apply.apply_liquidation_share_credit
      env account receiver (entry :: remaining) cache ≠ ok result := by
  intro completed
  exact wrongSpoke (applied_share_credit_requires_same_spoke
    env account receiver entry remaining cache result completed)

end ControllerAeneas.Proofs
