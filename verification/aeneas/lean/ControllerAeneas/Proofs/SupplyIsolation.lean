import ControllerAeneas.Proofs.PositionLimits

open Aeneas Aeneas.Std Result controller_aeneas

namespace ControllerAeneas.Proofs.SupplyIsolation

abbrev Key := types.HubAssetKey
abbrev Payment := Key × I128

open Classical in
noncomputable def freshMarkets (held : List Key) (rows : List Payment) : List Key :=
  (rows.filter (fun row => decide (row.1 ∉ held))).map Prod.fst

private def includeSoleExisting (existing fresh : List α) : List α :=
  match existing with
    | [held] => fresh ++ [held]
    | _ => fresh

/-- Isolation is skipped on a top-up or with only one resulting position.
Otherwise check new markets in payment order, then the sole old market. -/
def isolationPlan (existing fresh : List α) : List α :=
  if fresh.isEmpty then []
  else if existing.length + fresh.length ≤ 1 then []
  else includeSoleExisting existing fresh

theorem isolation_plan_map (f : α → β) (existing fresh : List α) :
    isolationPlan (existing.map f) (fresh.map f) = (isolationPlan existing fresh).map f := by
  cases existing with
  | nil => simp [isolationPlan, includeSoleExisting]; split_ifs <;> simp
  | cons key rest =>
    cases rest <;> simp [isolationPlan, includeSoleExisting] <;> split_ifs <;> simp

/-- Every key in the scan comes from the held portfolio or the payment batch. -/
theorem isolation_plan_membership (existing : List Key) (rows : List Payment) {market : Key}
    (member : market ∈ isolationPlan existing (freshMarkets existing rows)) :
    market ∈ existing ∨ market ∈ rows.map Prod.fst := by
  classical
  have fromFresh (fresh : market ∈ freshMarkets existing rows) :
      market ∈ rows.map Prod.fst :=
    (List.filter_sublist.map Prod.fst).subset fresh
  unfold isolationPlan at member
  split at member
  · simp at member
  split at member
  · simp at member
  cases existing with
  | nil => exact Or.inr (fromFresh member)
  | cons key rest =>
    cases rest with
    | nil =>
      simp only [includeSoleExisting, List.mem_append] at member
      exact member.elim (fun fresh => Or.inr (fromFresh fresh)) Or.inl
    | cons next rest => exact Or.inr (fromFresh member)

/-- No Controller sync-cache key is visited twice during a Supply scan. -/
theorem isolation_plan_nodup (existing : List Key) (rows : List Payment)
    (unique : (rows.map Prod.fst).Nodup) :
    (isolationPlan existing (freshMarkets existing rows)).Nodup := by
  classical
  have freshUnique : (freshMarkets existing rows).Nodup :=
    unique.sublist (List.filter_sublist.map Prod.fst)
  have excludes (key : Key) (held : key ∈ existing) : key ∉ freshMarkets existing rows := by
    intro selected
    obtain ⟨row, member, rfl⟩ := List.mem_map.mp selected
    exact (of_decide_eq_true (List.mem_filter.mp member).2) held
  unfold isolationPlan
  split
  · simp
  split
  · simp
  cases existing with
  | nil => exact freshUnique
  | cons key more =>
    cases more with
    | nil =>
      simp [includeSoleExisting, List.nodup_append, freshUnique]
      intro market member equal
      subst market
      exact excludes key (by simp) member
    | cons next rest => exact freshUnique

private theorem collect_step (existing rows checked) :
    risk.validation.require_whole_unit_isolation_loop0 rows existing checked = (do
      let step ← risk.validation.require_whole_unit_isolation_loop0.body existing rows checked
      match step with
      | .done result => ok result
      | .cont (rest, next) => risk.validation.require_whole_unit_isolation_loop0 rest existing next) := by
  conv => lhs; unfold risk.validation.require_whole_unit_isolation_loop0; rw [loop]
  congr 1
  funext step
  cases step with
  | done result => rfl
  | cont args => rcases args with ⟨_, _⟩; rfl

private theorem collect_normalized (held : List Key) (rows : List Payment) (checked : List Key)
    (unique : (rows.map Prod.fst).Nodup)
    (notChecked : ∀ key ∈ rows.map Prod.fst, key ∉ checked) :
    risk.validation.require_whole_unit_isolation_loop0 rows held checked =
      ok (checked ++ freshMarkets held rows) := by
  classical
  induction rows generalizing checked with
  | nil =>
    rw [collect_step]
    simp [risk.validation.require_whole_unit_isolation_loop0.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, freshMarkets]
  | cons row rest ih =>
    rcases row with ⟨key, amount⟩
    obtain ⟨distinct, tailUnique⟩ := List.nodup_cons.mp unique
    have keyUnseen := notChecked key (by simp)
    have unseen (target : Key) (member : target ∈ rest.map Prod.fst) : target ∉ checked :=
      notChecked target (by simp [member])
    have unseenAppend (target : Key) (member : target ∈ rest.map Prod.fst) : target ∉ checked ++ [key] := by
      have different : target ≠ key := fun equal => distinct (equal ▸ member)
      simp [different, unseen target member]
    rw [collect_step]
    by_cases existing : key ∈ held
    · simp [risk.validation.require_whole_unit_isolation_loop0.body,
        aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, aeneas_soroban_shim.Vec.contains,
        existing, ih checked tailUnique unseen, freshMarkets]
    · simp [risk.validation.require_whole_unit_isolation_loop0.body,
        aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, aeneas_soroban_shim.Vec.contains,
        existing, keyUnseen, aeneas_soroban_shim.Vec.push_back, ih (checked ++ [key]) tailUnique unseenAppend,
        freshMarkets, List.append_assoc]

/-- One reached Pool read followed by the extracted minimum-decimals check. -/
def checkMarket (cache : context.Context) (market : Key) : Result context.Context := do
  let (sync, next) ← context.Context.cached_pool_sync_data cache market
  massert (sync.params.asset_decimals ≥ constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS)
  ok next

private theorem scan_step (markets cache) :
    risk.validation.require_whole_unit_isolation_loop1 markets cache = (do
      let step ← risk.validation.require_whole_unit_isolation_loop1.body markets cache
      match step with
      | .done result => ok result
      | .cont (rest, next) => risk.validation.require_whole_unit_isolation_loop1 rest next) := by
  conv => lhs; unfold risk.validation.require_whole_unit_isolation_loop1; rw [loop]
  congr 1
  funext step
  cases step with
  | done result => rfl
  | cont args => rcases args with ⟨_, _⟩; rfl

private theorem scan_exact (markets : List Key) (cache : context.Context) :
    risk.validation.require_whole_unit_isolation_loop1 markets cache = markets.foldlM checkMarket cache := by
  induction markets generalizing cache with
  | nil =>
    rw [scan_step]
    simp [risk.validation.require_whole_unit_isolation_loop1.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next]
    rfl
  | cons key rest ih =>
    calc
      _ = (do
        let (sync, next) ← context.Context.cached_pool_sync_data cache key
        massert (sync.params.asset_decimals ≥ constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS)
        rest.foldlM checkMarket next) := by
          rw [scan_step]
          simp [risk.validation.require_whole_unit_isolation_loop1.body,
            aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, Std.bind_assoc]
          congr 1
          funext read
          rcases read with ⟨sync, next⟩
          simp [Std.bind_assoc, ih]
      _ = _ := by
        rw [List.foldlM_cons]
        change _ = (checkMarket cache key >>= fun next => rest.foldlM checkMarket next)
        simp only [checkMarket, Std.bind_tc_eq, Std.bind_assoc]
        congr 1
        funext read
        rcases read with ⟨sync, next⟩
        simp [Std.bind_assoc]

private theorem append_sole_exact (held fresh : List Key) (size : U32)
    (length : size.val = held.length) :
    (if size = 1#u32 then do
       let key ← aeneas_soroban_shim.Vec.get_unchecked held 0#u32
       aeneas_soroban_shim.Vec.push_back fresh key
     else ok fresh) = ok (includeSoleExisting held fresh) := by
  have one : size = 1#u32 ↔ held.length = 1 := by
    rw [← length]
    exact ⟨fun h => by rw [h]; rfl, fun h => UScalar.eq_of_val_eq h⟩
  cases held with
  | nil => simp [one, includeSoleExisting]
  | cons key rest =>
    cases rest <;>
      simp [one, includeSoleExisting, aeneas_soroban_shim.Vec.get_unchecked, aeneas_soroban_shim.Vec.push_back]

/-- The extracted isolation guard runs exactly the planned scan. For a
nonempty set of fresh markets, the prior position-limit check supplies
the bound for the generated addition of the two SDK vector lengths. -/
theorem isolation_exact (env : aeneas_soroban_shim.Env) (cache : context.Context)
    (account : types.Account) (rows : List Payment)
    (unique : (rows.map Prod.fst).Nodup)
    (fits : let held := PositionLimits.heldKeys account .Deposit
            let fresh := freshMarkets held rows
            fresh ≠ [] → held.length + fresh.length < 2 ^ 32) :
    let held := PositionLimits.heldKeys account .Deposit
    risk.validation.require_whole_unit_isolation env cache account rows =
      (isolationPlan held (freshMarkets held rows)).foldlM checkMarket cache := by
  dsimp only at fits ⊢
  let held := PositionLimits.heldKeys account .Deposit
  let fresh := freshMarkets held rows
  have collected : risk.validation.require_whole_unit_isolation_loop0 rows held [] = ok fresh := by
    simpa only [List.nil_append] using collect_normalized held rows [] unique (by simp)
  have heldModel : (account.supply_positions : List _).map Prod.fst = held := rfl
  unfold risk.validation.require_whole_unit_isolation
  simp only [aeneas_soroban_shim.Map.keys, heldModel, bind_ok, aeneas_soroban_shim.Vec.new,
    aeneas_soroban_shim.Vec.iter, collected]
  change _ = (isolationPlan held fresh).foldlM checkMarket cache
  by_cases empty : fresh = []
  · simp [empty, isolationPlan, aeneas_soroban_shim.Vec.is_empty, pure]
  · have bounded : held.length + fresh.length < 2 ^ 32 := fits empty
    obtain ⟨oldSize, oldRead, oldValue⟩ := PositionLimits.u32_length_exact held.length (by omega)
    obtain ⟨freshSize, freshRead, freshValue⟩ := PositionLimits.u32_length_exact fresh.length (by omega)
    have sumFits : oldSize.val + freshSize.val ≤ U32.max := by rw [oldValue, freshValue, U32.max_eq]; omega
    obtain ⟨total, totalRead, totalVal⟩ := spec_imp_eq_ok (U32.add_spec sumFits)
    have notEmpty : fresh.isEmpty = false := List.isEmpty_eq_false_iff.mpr empty
    have totalSmall : total ≤ 1#u32 ↔ held.length + fresh.length ≤ 1 := by
      simp [UScalar.le_equiv, show total.val = oldSize.val + freshSize.val from totalVal, oldValue, freshValue]
    simp only [aeneas_soroban_shim.Vec.is_empty, notEmpty, bind_ok,
      Bool.false_eq_true, ↓reduceIte, aeneas_soroban_shim.Vec.len, oldRead, freshRead, totalRead,
      totalSmall, isolationPlan]
    split
    · rfl
    · rw [append_sole_exact held fresh oldSize oldValue]
      simp [scan_exact]

/-- A reached low-decimal market stops the scan at that position. The
remaining Pool lookups lie beyond the rejected check. -/
theorem isolation_rejects_low_decimal
    {env cache account rows earlier market later reached sync after}
    (unique : (rows.map Prod.fst).Nodup)
    (fits : let held := PositionLimits.heldKeys account .Deposit
            let fresh := freshMarkets held rows
            fresh ≠ [] → held.length + fresh.length < 2 ^ 32)
    (plan : isolationPlan (PositionLimits.heldKeys account .Deposit)
      (freshMarkets (PositionLimits.heldKeys account .Deposit) rows) = earlier ++ market :: later)
    (passed : earlier.foldlM checkMarket cache = ok reached)
    (read : context.Context.cached_pool_sync_data reached market = ok (sync, after))
    (low : sync.params.asset_decimals < constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS) :
    risk.validation.require_whole_unit_isolation env cache account rows = fail .assertionFailure := by
  have rejects : checkMarket reached market = fail .assertionFailure := by
    have below : sync.params.asset_decimals.val < constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS.val := by
      simpa only [UScalar.lt_equiv] using low
    simp [checkMarket, read, massert, not_le_of_gt below]
  rw [isolation_exact env cache account rows unique fits, plan]
  simp [List.foldlM_append, passed, rejects]

end ControllerAeneas.Proofs.SupplyIsolation
