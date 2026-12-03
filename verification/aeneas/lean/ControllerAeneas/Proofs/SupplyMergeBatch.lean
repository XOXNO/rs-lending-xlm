import ControllerAeneas.Funs

open Aeneas Aeneas.Std Result ControlFlow controller_aeneas

namespace ControllerAeneas.Proofs.SupplyMergeBatch

abbrev MergeState := types.Account × context.Context
abbrev MergePair := types.PoolSupplyEntry × types.PoolPositionMutation

noncomputable def mergeSupplyRow (env : aeneas_soroban_shim.Env)
    (state : MergeState) (pair : MergePair) : Result MergeState :=
  positions.supply_deposit.merge_supply_leg env state.1 pair.1.action pair.2 state.2

private theorem next_merge (env : aeneas_soroban_shim.Env)
    (entries : List types.PoolSupplyEntry) (results : List types.PoolPositionMutation)
    (account : types.Account) (cache : context.Context) :
    positions.supply_deposit.merge_supply_batch_loop ⟨entries, results⟩ env account cache = (do
      let step ← positions.supply_deposit.merge_supply_batch_loop.body env ⟨entries, results⟩ account cache
      match step with
      | .done result => ok result
      | .cont (rest, nextAccount, nextCache) =>
        positions.supply_deposit.merge_supply_batch_loop rest env nextAccount nextCache) := by
  conv => lhs; unfold positions.supply_deposit.merge_supply_batch_loop; rw [loop]
  congr 1
  funext result
  cases result <;> rfl

private theorem merge_loop_eq (env : aeneas_soroban_shim.Env)
    (entries : List types.PoolSupplyEntry) (results : List types.PoolPositionMutation)
    (account : types.Account) (cache : context.Context) :
    positions.supply_deposit.merge_supply_batch_loop ⟨entries, results⟩ env account cache =
      (entries.zip results).foldlM (mergeSupplyRow env) (account, cache) := by
  induction entries generalizing results account cache with
  | nil =>
    rw [next_merge]
    simp [positions.supply_deposit.merge_supply_batch_loop.body,
      core.iter.adapters.zip.Zip.Insts.CoreIterTraitsIteratorIteratorPair.next,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, pure_tc_eq]
  | cons entry entries ih =>
    cases results with
    | nil =>
      rw [next_merge]
      simp [positions.supply_deposit.merge_supply_batch_loop.body,
        core.iter.adapters.zip.Zip.Insts.CoreIterTraitsIteratorIteratorPair.next,
        aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, pure_tc_eq]
    | cons mutation results =>
      rw [next_merge]
      simp [positions.supply_deposit.merge_supply_batch_loop.body,
        core.iter.adapters.zip.Zip.Insts.CoreIterTraitsIteratorIteratorPair.next,
        aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
        mergeSupplyRow, Std.bind_assoc]
      congr 1
      funext pair
      obtain ⟨nextAccount, nextCache⟩ := pair
      simpa using ih results nextAccount nextCache

/-- The generated Controller merge checks both lengths before applying any
leg. Each pair is then merged in request order, threading account and Context. -/
theorem merge_supply_batch_eq (env : aeneas_soroban_shim.Env) (account : types.Account)
    (entries : List types.PoolSupplyEntry) (results : List types.PoolPositionMutation)
    (cache : context.Context) :
    positions.supply_deposit.merge_supply_batch env account entries results cache = (do
      let resultLength ← aeneas_soroban_shim.Vec.len results
      let entryLength ← aeneas_soroban_shim.Vec.len entries
      massert (resultLength = entryLength)
      (entries.zip results).foldlM (mergeSupplyRow env) (account, cache)) := by
  simp [positions.supply_deposit.merge_supply_batch, aeneas_soroban_shim.Vec.iter,
    core.iter.traits.iterator.Iterator.zip.trait_default,
    core.iter.traits.iterator.Iterator.zip.default, merge_loop_eq]

private theorem vector_length {α : Type} (rows : List α) (fits : rows.length < 2 ^ 32) :
    ∃ size, aeneas_soroban_shim.Vec.len rows = ok size ∧ size.val = rows.length := by
  unfold aeneas_soroban_shim.Vec.len UScalar.tryMk
  have bounded := UScalar.tryMkOpt_eq .U32 rows.length
  cases converted : UScalar.tryMkOpt .U32 rows.length with
  | none =>
    rw [converted] at bounded
    exact (bounded (by simpa [UScalar.inBounds, UScalarTy.numBits] using fits)).elim
  | some size =>
    rw [converted] at bounded
    exact ⟨size, rfl, bounded.1⟩

/-- The typed batch rejects a length mismatch, or runs the full zipped fold
if lengths agree. These bounds hold for SDK vectors whose lengths fit u32. -/
theorem merge_supply_batch_outcome {env account cache} {entries : List types.PoolSupplyEntry}
    {results : List types.PoolPositionMutation}
    (entriesFit : entries.length < 2 ^ 32) (resultsFit : results.length < 2 ^ 32) :
    positions.supply_deposit.merge_supply_batch env account entries results cache =
      if results.length = entries.length then
        (entries.zip results).foldlM (mergeSupplyRow env) (account, cache)
      else fail .assertionFailure := by
  obtain ⟨entryLength, countedEntries, exactEntries⟩ := vector_length entries entriesFit
  obtain ⟨resultLength, countedResults, exactResults⟩ := vector_length results resultsFit
  have sizes : resultLength = entryLength ↔ results.length = entries.length := by
    constructor
    · intro equal
      simpa only [← exactResults, ← exactEntries] using congrArg (·.val) equal
    · intro equal
      exact UScalar.eq_of_val_eq (exactResults.trans (equal.trans exactEntries.symm))
  rw [merge_supply_batch_eq]
  by_cases equal : results.length = entries.length <;>
    simp [countedEntries, countedResults, massert, sizes, equal]

/-- A mismatched result vector rejects before the first merge. The
extraction represents the source `InternalError` assertion as an assertion failure. -/
theorem merge_supply_batch_length_mismatch {env account cache} {entries : List types.PoolSupplyEntry}
    {results : List types.PoolPositionMutation}
    (entriesFit : entries.length < 2 ^ 32) (resultsFit : results.length < 2 ^ 32)
    (misaligned : results.length ≠ entries.length) :
    positions.supply_deposit.merge_supply_batch env account entries results cache =
      fail .assertionFailure := by
  rw [merge_supply_batch_outcome entriesFit resultsFit, ite_eq_right misaligned]

private theorem fold_rejects_at_first {α β : Type} (merge : β → α → Result β)
    (rows : List α) (initial : β) (error : Error) :
    rows.foldlM merge initial = fail error ↔
      ∃ (before : List α) (row : α) (after : List α) (state : β),
        rows = before ++ row :: after ∧ before.foldlM merge initial = ok state ∧
        merge state row = fail error := by
  constructor
  · intro rejected
    induction rows generalizing initial with
    | nil => simp [pure_tc_eq] at rejected
    | cons row rest ih =>
      rw [List.foldlM_cons] at rejected
      cases current : merge initial row with
      | ret next =>
        rw [current, bind_tc_ok] at rejected
        obtain ⟨before, failed, after, state, rfl, prefixMerged, firstFailure⟩ := ih next rejected
        exact ⟨row :: before, failed, after, state, rfl,
          by simpa [current] using prefixMerged, firstFailure⟩
      | vis effect continuation =>
        cases effect with
        | fail raised =>
          have err : merge initial row = fail raised := by
            rw [current, Result.fail_eq_vis]
            congr 1
            funext impossible
            exact impossible.elim
          rw [err, bind_tc_fail] at rejected
          exact ⟨[], row, rest, initial, rfl, rfl, err.trans rejected⟩
      | div => rw [current, bind_tc_div] at rejected; simp at rejected
  · rintro ⟨before, row, after, state, rfl, prefixMerged, firstFailure⟩
    rw [List.foldlM_append, prefixMerged, bind_tc_ok, List.foldlM_cons, firstFailure, bind_tc_fail]

/-- With equal representable lengths, a generated failure comes from the
first failing paired leg. The witness contains the exact state after its
successful prefix. Later pairs do not run. -/
theorem merge_supply_batch_first_error {env account cache error}
    {entries : List types.PoolSupplyEntry} {results : List types.PoolPositionMutation}
    (fits : entries.length < 2 ^ 32) (aligned : results.length = entries.length) :
    positions.supply_deposit.merge_supply_batch env account entries results cache = fail error ↔
      ∃ (before : List MergePair) (row : MergePair) (after : List MergePair) (state : MergeState),
        entries.zip results = before ++ row :: after ∧
        before.foldlM (mergeSupplyRow env) (account, cache) = ok state ∧
        mergeSupplyRow env state row = fail error := by
  rw [merge_supply_batch_outcome fits (aligned.trans_lt fits), ite_eq_left aligned]
  exact fold_rejects_at_first (mergeSupplyRow env) _ _ error

end ControllerAeneas.Proofs.SupplyMergeBatch
