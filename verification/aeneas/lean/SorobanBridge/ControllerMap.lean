import SorobanBridge.NetSettlement
import EntrypointsAeneas.Proofs.PaymentsAndLegs
import ControllerAeneas.Proofs.NegativeAndCredit
import Audit

open Aeneas Aeneas.Std Result
open Classical
open SorobanLean.Host
open SorobanLeanAeneas
open entrypoints_aeneas
open EntrypointsAeneas.Proofs.PaymentsAndLegs
open SorobanBridge.NetSettlement

namespace SorobanBridge.ControllerMap

/-- The extracted address is a natural-number handle; its interpretation as
a production host address remains a separate correspondence obligation. -/
def encodedKey (encodeAddress : Nat → RuntimeVal)
    (key : common.types.pool.HubAssetKey) : RuntimeVal :=
  productionPositionKey { hubId := key.hub_id, asset := encodeAddress key.asset }

theorem encodedKey_injective (encodeAddress : Nat → RuntimeVal)
    (hAddress : Function.Injective encodeAddress) :
    Function.Injective (encodedKey encodeAddress) := by
  intro left right h
  cases left with
  | mk leftHub leftAsset =>
    cases right with
    | mk rightHub rightAsset =>
      have hFields := productionPositionKey_injective h
      have hHub : leftHub = rightHub := congrArg ProductionMarketKey.hubId hFields
      have hAsset : encodeAddress leftAsset = encodeAddress rightAsset :=
        congrArg ProductionMarketKey.asset hFields
      cases hHub
      cases hAddress hAsset
      rfl

def supplyRaw (p : common.types.pool.AccountPositionRaw) : RawSupplyPosition :=
  { scaledAmount := p.scaled_amount,
    liquidationThreshold := p.liquidation_threshold,
    liquidationBonus := p.liquidation_bonus,
    loanToValue := p.loan_to_value,
    liquidationFees := p.liquidation_fees }

def debtRaw (p : common.types.pool.DebtPositionRaw) : RawDebtPosition :=
  { scaledAmount := p.scaled_amount }

def supplyMap (encodeAddress : Nat → RuntimeVal)
    (m : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey
      common.types.pool.AccountPositionRaw) : RawSupplyMap :=
  m.map fun (key, p) => (encodedKey encodeAddress key, supplyRaw p)

def debtMap (encodeAddress : Nat → RuntimeVal)
    (m : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey
      common.types.pool.DebtPositionRaw) : RawDebtMap :=
  m.map fun (key, p) => (encodedKey encodeAddress key, debtRaw p)

def poolKey (key : common.types.pool.HubAssetKey) : pool_aeneas.types.pool.HubAssetKey :=
  { hub_id := key.hub_id, asset := key.asset }

def poolAction (action : common.types.pool.PoolAction) : pool_aeneas.types.pool.PoolAction :=
  { position := { scaled_amount := action.position.scaled_amount },
    amount := action.amount, hub_asset := poolKey action.hub_asset }

private theorem find_mapped {K V W : Type _} [DecidableEq K] (f : K → RuntimeVal)
    (hf : Function.Injective f) (g : V → W) (m : List (K × V)) (key : K) :
    ((m.map fun (k, v) => (f k, g v)).find?
      (fun p => decide (p.1 = f key))).map Prod.snd =
    ((m.find? (fun p => decide (p.1 = key))).map Prod.snd).map g := by
  classical
  induction m with
  | nil => rfl
  | cons head tail ih =>
    rcases head with ⟨k, v⟩
    by_cases h : k = key
    · subst k
      simp [List.find?]
    · have hEncoded : f k ≠ f key := fun eq => h (hf eq)
      simpa [List.find?, h, hEncoded, List.find?_map,
        Option.map_map, Function.comp_def] using ih

def encodedShares {V : Type _} (encodeAddress : Nat → RuntimeVal)
    (scaled : V → Std.I128)
    (m : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey V) : PositionMap :=
  m.map fun (key, value) => (encodedKey encodeAddress key, scaled value)

/-- Every key's projected host share equals the share in the extracted
controller map; an absent entry contributes zero. -/
theorem encoded_share_eq_lookup {V : Type _}
    [DecidableEq common.types.pool.HubAssetKey]
    (encodeAddress : Nat → RuntimeVal)
    (hEncode : Function.Injective (encodedKey encodeAddress))
    (scaled : V → Std.I128)
    (m : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey V)
    (key : common.types.pool.HubAssetKey) :
    projectedShare (encodedKey encodeAddress key)
      (encodedShares encodeAddress scaled m) =
      (((m.find? (fun p => decide (p.1 = key))).map
        (fun p => scaled p.2)).getD 0#i128).val := by
  classical
  have hLookup := find_mapped (encodedKey encodeAddress) hEncode scaled m key
  simpa [projectedShare, lookup, encodedShares, List.map_map,
    Function.comp_def] using
    congrArg (fun x : Option Std.I128 => (x.getD 0#i128).val) hLookup

theorem encoded_share_after_upsert {V : Type _}
    (encodeAddress : Nat → RuntimeVal)
    (hEncode : Function.Injective (encodedKey encodeAddress))
    (scaled : V → Std.I128)
    (m updated : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey V)
    (key : common.types.pool.HubAssetKey) (value : V)
    (hRun : ctrl_strat_aeneas.account.upsert_or_remove_position m key (some value) =
      ok updated) :
    projectedShare (encodedKey encodeAddress key)
      (encodedShares encodeAddress scaled updated) = (scaled value).val := by
  classical
  have hGet : entrypoints_soroban_sdk_aeneas_shim.Map.get updated key = ok (some value) := by
    have h := upsert_raw_position_reads_written_value m key value
    rw [hRun] at h
    simpa using h
  have hLookup : (updated.find? (fun p => decide (p.1 = key))).map Prod.snd =
      some value := by
    simpa only [entrypoints_soroban_sdk_aeneas_shim.Map.get, SdkModels.Map.get,
      ok.injEq] using hGet
  have hScaled : (updated.find? (fun p => decide (p.1 = key))).map
      (fun p => scaled p.2) = some (scaled value) := by
    simpa [Option.map_map, Function.comp_def] using
      congrArg (Option.map scaled) hLookup
  rw [encoded_share_eq_lookup encodeAddress hEncode scaled updated key]
  rw [hScaled]
  rfl

theorem encoded_share_after_remove {V : Type _}
    (encodeAddress : Nat → RuntimeVal)
    (hEncode : Function.Injective (encodedKey encodeAddress))
    (scaled : V → Std.I128)
    (m updated : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey V)
    (key : common.types.pool.HubAssetKey)
    (hRun : ctrl_strat_aeneas.account.upsert_or_remove_position m key none =
      ok updated) :
    projectedShare (encodedKey encodeAddress key)
      (encodedShares encodeAddress scaled updated) = 0 := by
  classical
  have hGet : entrypoints_soroban_sdk_aeneas_shim.Map.get updated key = ok none := by
    have h := remove_raw_position_reads_none m key (V := V)
    rw [hRun] at h
    simpa using h
  have hLookup : (updated.find? (fun p => decide (p.1 = key))).map Prod.snd =
      none := by
    simpa only [entrypoints_soroban_sdk_aeneas_shim.Map.get, SdkModels.Map.get,
      ok.injEq] using hGet
  have hScaled : (updated.find? (fun p => decide (p.1 = key))).map
      (fun p => scaled p.2) = none := by
    simpa [Option.map_map, Function.comp_def] using
      congrArg (Option.map scaled) hLookup
  rw [encoded_share_eq_lookup encodeAddress hEncode scaled updated key]
  rw [hScaled]
  rfl

theorem encoded_share_after_upsert_other {V : Type _}
    (encodeAddress : Nat → RuntimeVal)
    (hEncode : Function.Injective (encodedKey encodeAddress))
    (scaled : V → Std.I128)
    (m updated : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey V)
    (key other : common.types.pool.HubAssetKey) (value : V)
    (hNe : other ≠ key)
    (hRun : ctrl_strat_aeneas.account.upsert_or_remove_position m key (some value) =
      ok updated) :
    projectedShare (encodedKey encodeAddress other)
      (encodedShares encodeAddress scaled updated) =
    projectedShare (encodedKey encodeAddress other)
      (encodedShares encodeAddress scaled m) := by
  classical
  have hGet := upsert_raw_position_frames_other m key other value hNe
  rw [hRun] at hGet
  simp [entrypoints_soroban_sdk_aeneas_shim.Map.get, SdkModels.Map.get] at hGet
  rw [encoded_share_eq_lookup encodeAddress hEncode scaled updated other,
    encoded_share_eq_lookup encodeAddress hEncode scaled m other]
  simpa [Option.map_map, Function.comp_def] using
    congrArg (fun x : Option V => x.map scaled |>.getD 0#i128 |>.val) hGet

theorem encoded_share_after_remove_other {V : Type _}
    (encodeAddress : Nat → RuntimeVal)
    (hEncode : Function.Injective (encodedKey encodeAddress))
    (scaled : V → Std.I128)
    (m updated : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey V)
    (key other : common.types.pool.HubAssetKey)
    (hNe : other ≠ key)
    (hRun : ctrl_strat_aeneas.account.upsert_or_remove_position m key none =
      ok updated) :
    projectedShare (encodedKey encodeAddress other)
      (encodedShares encodeAddress scaled updated) =
    projectedShare (encodedKey encodeAddress other)
      (encodedShares encodeAddress scaled m) := by
  classical
  have hGet := remove_raw_position_frames_other m key other hNe (V := V)
  rw [hRun] at hGet
  simp [entrypoints_soroban_sdk_aeneas_shim.Map.get, SdkModels.Map.get] at hGet
  rw [encoded_share_eq_lookup encodeAddress hEncode scaled updated other,
    encoded_share_eq_lookup encodeAddress hEncode scaled m other]
  simpa [Option.map_map, Function.comp_def] using
    congrArg (fun x : Option V => x.map scaled |>.getD 0#i128 |>.val) hGet

private theorem projected_supply_map_eq_encoded_shares
    (encodeAddress : Nat → RuntimeVal)
    (m : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey
      common.types.pool.AccountPositionRaw) :
    projectRawSupply (supplyMap encodeAddress m) =
      encodedShares encodeAddress (fun p => p.scaled_amount) m := by
  simp [projectRawSupply, supplyMap, supplyRaw, encodedShares,
    List.map_map, Function.comp_def]

private theorem projected_debt_map_eq_encoded_shares
    (encodeAddress : Nat → RuntimeVal)
    (m : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey
      common.types.pool.DebtPositionRaw) :
    projectRawDebt (debtMap encodeAddress m) =
      encodedShares encodeAddress (fun p => p.scaled_amount) m := by
  simp [projectRawDebt, debtMap, debtRaw, encodedShares,
    List.map_map, Function.comp_def]

/-- Source-extracted supply-map upsert/removal has the same selected share and
unrelated-market frame as the production-shaped storage projection. -/
theorem supply_update_projected_shares
    (encodeAddress : Nat → RuntimeVal)
    (hEncode : Function.Injective (encodedKey encodeAddress))
    (before after : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey
      common.types.pool.AccountPositionRaw)
    (key : common.types.pool.HubAssetKey)
    (value : Option common.types.pool.AccountPositionRaw)
    (hRun : ctrl_strat_aeneas.account.upsert_or_remove_position before key value =
      ok after) :
    projectedShare (encodedKey encodeAddress key)
      (projectRawSupply (supplyMap encodeAddress after)) =
        (match value with
        | none => 0
        | some raw => raw.scaled_amount.val)
    ∧ ∀ other, other ≠ key →
      projectedShare (encodedKey encodeAddress other)
        (projectRawSupply (supplyMap encodeAddress after)) =
      projectedShare (encodedKey encodeAddress other)
        (projectRawSupply (supplyMap encodeAddress before)) := by
  cases value with
  | none =>
    constructor
    · simpa only [projected_supply_map_eq_encoded_shares] using
        encoded_share_after_remove encodeAddress hEncode
          (fun p : common.types.pool.AccountPositionRaw => p.scaled_amount)
          before after key hRun
    · intro other hNe
      simpa only [projected_supply_map_eq_encoded_shares] using
        encoded_share_after_remove_other encodeAddress hEncode
          (fun p : common.types.pool.AccountPositionRaw => p.scaled_amount)
          before after key other hNe hRun
  | some raw =>
    constructor
    · simpa only [projected_supply_map_eq_encoded_shares] using
        encoded_share_after_upsert encodeAddress hEncode
          (fun p : common.types.pool.AccountPositionRaw => p.scaled_amount)
          before after key raw hRun
    · intro other hNe
      simpa only [projected_supply_map_eq_encoded_shares] using
        encoded_share_after_upsert_other encodeAddress hEncode
          (fun p : common.types.pool.AccountPositionRaw => p.scaled_amount)
          before after key other raw hNe hRun

/-- The debt-map branch has the same selected-share and other-market facts. -/
theorem debt_update_projected_shares
    (encodeAddress : Nat → RuntimeVal)
    (hEncode : Function.Injective (encodedKey encodeAddress))
    (before after : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey
      common.types.pool.DebtPositionRaw)
    (key : common.types.pool.HubAssetKey)
    (value : Option common.types.pool.DebtPositionRaw)
    (hRun : ctrl_strat_aeneas.account.upsert_or_remove_position before key value =
      ok after) :
    projectedShare (encodedKey encodeAddress key)
      (projectRawDebt (debtMap encodeAddress after)) =
        (match value with
        | none => 0
        | some raw => raw.scaled_amount.val)
    ∧ ∀ other, other ≠ key →
      projectedShare (encodedKey encodeAddress other)
        (projectRawDebt (debtMap encodeAddress after)) =
      projectedShare (encodedKey encodeAddress other)
        (projectRawDebt (debtMap encodeAddress before)) := by
  cases value with
  | none =>
    constructor
    · simpa only [projected_debt_map_eq_encoded_shares] using
        encoded_share_after_remove encodeAddress hEncode
          (fun p : common.types.pool.DebtPositionRaw => p.scaled_amount)
          before after key hRun
    · intro other hNe
      simpa only [projected_debt_map_eq_encoded_shares] using
        encoded_share_after_remove_other encodeAddress hEncode
          (fun p : common.types.pool.DebtPositionRaw => p.scaled_amount)
          before after key other hNe hRun
  | some raw =>
    constructor
    · simpa only [projected_debt_map_eq_encoded_shares] using
        encoded_share_after_upsert encodeAddress hEncode
          (fun p : common.types.pool.DebtPositionRaw => p.scaled_amount)
          before after key raw hRun
    · intro other hNe
      simpa only [projected_debt_map_eq_encoded_shares] using
        encoded_share_after_upsert_other encodeAddress hEncode
          (fun p : common.types.pool.DebtPositionRaw => p.scaled_amount)
          before after key other raw hNe hRun

def replacementSupply : Option common.types.pool.AccountPositionRaw → RawSupplyPosition
  | none =>
    { scaledAmount := 0#i128, liquidationThreshold := 0#u32,
      liquidationBonus := 0#u32, loanToValue := 0#u32,
      liquidationFees := 0#u32 }
  | some raw => supplyRaw raw

def replacementDebt : Option common.types.pool.DebtPositionRaw → RawDebtPosition
  | none => { scaledAmount := 0#i128 }
  | some raw => debtRaw raw

/-- Source map upsert/removal and the raw host replacement have the same
share at every queried market. This uses pointwise equality because Soroban
maps and the Lean replacement list can order entries differently. -/
theorem supply_update_matches_raw_replacement_shares
    (encodeAddress : Nat → RuntimeVal)
    (hEncode : Function.Injective (encodedKey encodeAddress))
    (before after : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey
      common.types.pool.AccountPositionRaw)
    (key query : common.types.pool.HubAssetKey)
    (value : Option common.types.pool.AccountPositionRaw)
    (hRun : ctrl_strat_aeneas.account.upsert_or_remove_position before key value =
      ok after) :
    projectedShare (encodedKey encodeAddress query)
      (projectRawSupply (supplyMap encodeAddress after)) =
    projectedShare (encodedKey encodeAddress query)
      (projectRawSupply (replaceRawSupply (encodedKey encodeAddress key)
        (replacementSupply value) (supplyMap encodeAddress before))) := by
  have hActual := supply_update_projected_shares encodeAddress hEncode
    before after key value hRun
  by_cases hQuery : query = key
  · subst query
    rw [hActual.1, projectedShare_rawSupply_replaced]
    cases value <;> rfl
  · have hEncoded : encodedKey encodeAddress query ≠ encodedKey encodeAddress key :=
      fun h => hQuery (hEncode h)
    rw [hActual.2 query hQuery, projectRawSupply_replace]
    simp [projectedShare, lookup_other_after_replace, hEncoded]

theorem debt_update_matches_raw_replacement_shares
    (encodeAddress : Nat → RuntimeVal)
    (hEncode : Function.Injective (encodedKey encodeAddress))
    (before after : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey
      common.types.pool.DebtPositionRaw)
    (key query : common.types.pool.HubAssetKey)
    (value : Option common.types.pool.DebtPositionRaw)
    (hRun : ctrl_strat_aeneas.account.upsert_or_remove_position before key value =
      ok after) :
    projectedShare (encodedKey encodeAddress query)
      (projectRawDebt (debtMap encodeAddress after)) =
    projectedShare (encodedKey encodeAddress query)
      (projectRawDebt (replaceRawDebt (encodedKey encodeAddress key)
        (replacementDebt value) (debtMap encodeAddress before))) := by
  have hActual := debt_update_projected_shares encodeAddress hEncode
    before after key value hRun
  by_cases hQuery : query = key
  · subst query
    rw [hActual.1, projectedShare_rawDebt_replaced]
    cases value <;> rfl
  · have hEncoded : encodedKey encodeAddress query ≠ encodedKey encodeAddress key :=
      fun h => hQuery (hEncode h)
    rw [hActual.2 query hQuery, projectRawDebt_replace]
    simp [projectedShare, lookup_other_after_replace, hEncoded]

/-- Extensional share correspondence tolerates different list orderings in
the extracted SDK map and the modeled host map. -/
def SupplySharesMatch (encodeAddress : Nat → RuntimeVal)
    (source : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey
      common.types.pool.AccountPositionRaw)
    (host : RawSupplyMap) : Prop :=
  ∀ key, projectedShare (encodedKey encodeAddress key)
    (projectRawSupply (supplyMap encodeAddress source)) =
    projectedShare (encodedKey encodeAddress key) (projectRawSupply host)

def DebtSharesMatch (encodeAddress : Nat → RuntimeVal)
    (source : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey
      common.types.pool.DebtPositionRaw)
    (host : RawDebtMap) : Prop :=
  ∀ key, projectedShare (encodedKey encodeAddress key)
    (projectRawDebt (debtMap encodeAddress source)) =
    projectedShare (encodedKey encodeAddress key) (projectRawDebt host)

theorem supply_match_after_update
    (encodeAddress : Nat → RuntimeVal)
    (hEncode : Function.Injective (encodedKey encodeAddress))
    (source updated : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey
      common.types.pool.AccountPositionRaw)
    (host : RawSupplyMap) (key : common.types.pool.HubAssetKey)
    (value : Option common.types.pool.AccountPositionRaw)
    (hBefore : SupplySharesMatch encodeAddress source host)
    (hRun : ctrl_strat_aeneas.account.upsert_or_remove_position source key value =
      ok updated) :
    SupplySharesMatch encodeAddress updated
      (replaceRawSupply (encodedKey encodeAddress key)
        (replacementSupply value) host) := by
  intro query
  have hActual := supply_update_projected_shares encodeAddress hEncode
    source updated key value hRun
  by_cases hQuery : query = key
  · subst query
    rw [hActual.1, projectedShare_rawSupply_replaced]
    cases value <;> rfl
  · have hEncoded : encodedKey encodeAddress query ≠ encodedKey encodeAddress key :=
      fun h => hQuery (hEncode h)
    rw [hActual.2 query hQuery, hBefore query, projectRawSupply_replace]
    simp [projectedShare, lookup_other_after_replace, hEncoded]

theorem debt_match_after_update
    (encodeAddress : Nat → RuntimeVal)
    (hEncode : Function.Injective (encodedKey encodeAddress))
    (source updated : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey
      common.types.pool.DebtPositionRaw)
    (host : RawDebtMap) (key : common.types.pool.HubAssetKey)
    (value : Option common.types.pool.DebtPositionRaw)
    (hBefore : DebtSharesMatch encodeAddress source host)
    (hRun : ctrl_strat_aeneas.account.upsert_or_remove_position source key value =
      ok updated) :
    DebtSharesMatch encodeAddress updated
      (replaceRawDebt (encodedKey encodeAddress key)
        (replacementDebt value) host) := by
  intro query
  have hActual := debt_update_projected_shares encodeAddress hEncode
    source updated key value hRun
  by_cases hQuery : query = key
  · subst query
    rw [hActual.1, projectedShare_rawDebt_replaced]
    cases value <;> rfl
  · have hEncoded : encodedKey encodeAddress query ≠ encodedKey encodeAddress key :=
      fun h => hQuery (hEncode h)
    rw [hActual.2 query hQuery, hBefore query, projectRawDebt_replace]
    simp [projectedShare, lookup_other_after_replace, hEncoded]

abbrev ControllerSupplyMap :=
  entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey
    common.types.pool.AccountPositionRaw

abbrev ControllerDebtMap :=
  entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey
    common.types.pool.DebtPositionRaw

/-- A finite sequence of actual extracted raw-map helper calls, paired with
the corresponding production-shaped replacement model. -/
inductive SupplyUpdateTrace (encodeAddress : Nat → RuntimeVal) :
    ControllerSupplyMap → RawSupplyMap →
    List (common.types.pool.HubAssetKey × Option common.types.pool.AccountPositionRaw) →
    ControllerSupplyMap → RawSupplyMap → Prop where
  | nil (source : ControllerSupplyMap) (host : RawSupplyMap) :
      SupplyUpdateTrace encodeAddress source host [] source host
  | cons (source middle finalSource : ControllerSupplyMap)
      (host finalHost : RawSupplyMap)
      (key : common.types.pool.HubAssetKey)
      (value : Option common.types.pool.AccountPositionRaw)
      (tail : List (common.types.pool.HubAssetKey × Option common.types.pool.AccountPositionRaw))
      (hRun : ctrl_strat_aeneas.account.upsert_or_remove_position source key value =
        ok middle)
      (hTail : SupplyUpdateTrace encodeAddress middle
        (replaceRawSupply (encodedKey encodeAddress key) (replacementSupply value) host)
        tail finalSource finalHost) :
      SupplyUpdateTrace encodeAddress source host ((key, value) :: tail)
        finalSource finalHost

inductive DebtUpdateTrace (encodeAddress : Nat → RuntimeVal) :
    ControllerDebtMap → RawDebtMap →
    List (common.types.pool.HubAssetKey × Option common.types.pool.DebtPositionRaw) →
    ControllerDebtMap → RawDebtMap → Prop where
  | nil (source : ControllerDebtMap) (host : RawDebtMap) :
      DebtUpdateTrace encodeAddress source host [] source host
  | cons (source middle finalSource : ControllerDebtMap)
      (host finalHost : RawDebtMap)
      (key : common.types.pool.HubAssetKey)
      (value : Option common.types.pool.DebtPositionRaw)
      (tail : List (common.types.pool.HubAssetKey × Option common.types.pool.DebtPositionRaw))
      (hRun : ctrl_strat_aeneas.account.upsert_or_remove_position source key value =
        ok middle)
      (hTail : DebtUpdateTrace encodeAddress middle
        (replaceRawDebt (encodedKey encodeAddress key) (replacementDebt value) host)
        tail finalSource finalHost) :
      DebtUpdateTrace encodeAddress source host ((key, value) :: tail)
        finalSource finalHost

/-- Arbitrarily many supply upserts and removals preserve the share relation
for every queried market, including repeated writes to the same key. -/
theorem supply_trace_preserves_match
    (encodeAddress : Nat → RuntimeVal)
    (hEncode : Function.Injective (encodedKey encodeAddress))
    {source finalSource : ControllerSupplyMap}
    {host finalHost : RawSupplyMap}
    {steps : List (common.types.pool.HubAssetKey ×
      Option common.types.pool.AccountPositionRaw)}
    (hTrace : SupplyUpdateTrace encodeAddress source host steps finalSource finalHost) :
    SupplySharesMatch encodeAddress source host →
      SupplySharesMatch encodeAddress finalSource finalHost := by
  induction hTrace with
  | nil => intro hInitial; exact hInitial
  | cons source middle finalSource host finalHost key value tail hRun hTail ih =>
    intro hInitial
    exact ih (supply_match_after_update encodeAddress hEncode source middle
      host key value hInitial hRun)

theorem debt_trace_preserves_match
    (encodeAddress : Nat → RuntimeVal)
    (hEncode : Function.Injective (encodedKey encodeAddress))
    {source finalSource : ControllerDebtMap}
    {host finalHost : RawDebtMap}
    {steps : List (common.types.pool.HubAssetKey ×
      Option common.types.pool.DebtPositionRaw)}
    (hTrace : DebtUpdateTrace encodeAddress source host steps finalSource finalHost) :
    DebtSharesMatch encodeAddress source host →
      DebtSharesMatch encodeAddress finalSource finalHost := by
  induction hTrace with
  | nil => intro hInitial; exact hInitial
  | cons source middle finalSource host finalHost key value tail hRun hTail ih =>
    intro hInitial
    exact ih (debt_match_after_update encodeAddress hEncode source middle
      host key value hInitial hRun)

theorem supply_share_of_extracted_get (encodeAddress : Nat → RuntimeVal)
    (hEncode : Function.Injective (encodedKey encodeAddress))
    (m : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey
      common.types.pool.AccountPositionRaw)
    (key : common.types.pool.HubAssetKey)
    (raw : common.types.pool.AccountPositionRaw)
    (hGet : entrypoints_soroban_sdk_aeneas_shim.Map.get m key = ok (some raw)) :
    projectedShare (encodedKey encodeAddress key)
      (projectRawSupply (supplyMap encodeAddress m)) = raw.scaled_amount.val := by
  classical
  have hLookup := find_mapped (encodedKey encodeAddress) hEncode
    (fun p : common.types.pool.AccountPositionRaw => p.scaled_amount) m key
  simp only [entrypoints_soroban_sdk_aeneas_shim.Map.get, SdkModels.Map.get,
    ok.injEq] at hGet
  simpa [projectedShare, lookup, projectRawSupply, supplyMap,
    supplyRaw, List.map_map, Function.comp_def, hGet] using
    congrArg (fun x : Option Std.I128 => (x.getD 0#i128).val) hLookup

theorem debt_share_of_extracted_get (encodeAddress : Nat → RuntimeVal)
    (hEncode : Function.Injective (encodedKey encodeAddress))
    (m : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey
      common.types.pool.DebtPositionRaw)
    (key : common.types.pool.HubAssetKey)
    (raw : common.types.pool.DebtPositionRaw)
    (hGet : entrypoints_soroban_sdk_aeneas_shim.Map.get m key = ok (some raw)) :
    projectedShare (encodedKey encodeAddress key)
      (projectRawDebt (debtMap encodeAddress m)) = raw.scaled_amount.val := by
  classical
  have hLookup := find_mapped (encodedKey encodeAddress) hEncode
    (fun p : common.types.pool.DebtPositionRaw => p.scaled_amount) m key
  simp only [entrypoints_soroban_sdk_aeneas_shim.Map.get, SdkModels.Map.get,
    ok.injEq] at hGet
  simpa [projectedShare, lookup, projectRawDebt, debtMap,
    debtRaw, List.map_map, Function.comp_def, hGet] using
    congrArg (fun x : Option Std.I128 => (x.getD 0#i128).val) hLookup

/-- After any sequence preserving the extensional map relation, the next
controller supply action reads the share in the current modeled host map. -/
theorem supply_action_matches_host_share_of_match
    (encodeAddress : Nat → RuntimeVal)
    (hEncode : Function.Injective (encodedKey encodeAddress))
    (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (account : common.types.controller.Account)
    (key : common.types.pool.HubAssetKey)
    (productionKey : ProductionMarketKey)
    (host : RawSupplyMap)
    (raw : common.types.pool.AccountPositionRaw)
    (position : common.types.pool.AccountPosition)
    (amount : Std.I128) (action : common.types.pool.PoolAction)
    (submitted : pool_aeneas.types.pool.PoolAction)
    (hKey : productionPositionKey productionKey = encodedKey encodeAddress key)
    (hMatch : SupplySharesMatch encodeAddress account.supply_positions host)
    (hGet : entrypoints_soroban_sdk_aeneas_shim.Map.get account.supply_positions key = ok (some raw))
    (hPosition : ctrl_strat_aeneas.positions.get_supply_position_or_panic env account key =
      ok position)
    (hAction : ctrl_strat_aeneas.positions.make_pool_action
      (core.convert.IntoFrom
        common.types.pool.ScaledPositionRaw.Insts.CoreConvertFromShared0AccountPosition)
      position amount key = ok action)
    (hSubmitted : submitted = poolAction action) :
    submitted.position.scaled_amount.val =
      projectedShare (productionPositionKey productionKey) (projectRawSupply host) := by
  have hShares := (supply_action_uses_stored_raw_share env account key raw position amount
    action hGet hPosition hAction).1
  have hStored := supply_share_of_extracted_get encodeAddress hEncode
    account.supply_positions key raw hGet
  simpa [hSubmitted, poolAction, hKey, hShares] using
    hStored.symm.trans (hMatch key)

theorem debt_action_matches_host_share_of_match
    (encodeAddress : Nat → RuntimeVal)
    (hEncode : Function.Injective (encodedKey encodeAddress))
    (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (account : common.types.controller.Account)
    (key : common.types.pool.HubAssetKey)
    (productionKey : ProductionMarketKey)
    (host : RawDebtMap)
    (raw : common.types.pool.DebtPositionRaw)
    (position : common.types.pool.DebtPosition)
    (amount : Std.I128) (action : common.types.pool.PoolAction)
    (submitted : pool_aeneas.types.pool.PoolAction)
    (hKey : productionPositionKey productionKey = encodedKey encodeAddress key)
    (hMatch : DebtSharesMatch encodeAddress account.borrow_positions host)
    (hGet : entrypoints_soroban_sdk_aeneas_shim.Map.get account.borrow_positions key = ok (some raw))
    (hPosition : ctrl_strat_aeneas.positions.get_debt_position_or_panic env account key =
      ok position)
    (hAction : ctrl_strat_aeneas.positions.make_pool_action
      (core.convert.IntoFrom
        common.types.pool.ScaledPositionRaw.Insts.CoreConvertFromShared0DebtPosition)
      position amount key = ok action)
    (hSubmitted : submitted = poolAction action) :
    submitted.position.scaled_amount.val =
      projectedShare (productionPositionKey productionKey) (projectRawDebt host) := by
  have hShares := (debt_action_uses_stored_raw_share env account key raw position amount
    action hGet hPosition hAction).1
  have hStored := debt_share_of_extracted_get encodeAddress hEncode
    account.borrow_positions key raw hGet
  simpa [hSubmitted, poolAction, hKey, hShares] using
    hStored.symm.trans (hMatch key)

/-- A following supply call sees the share after any finite sequence of
modeled source updates, provided its account and action are those returned by
the trace. -/
theorem supply_action_after_updates_matches_host_share
    (encodeAddress : Nat → RuntimeVal)
    (hEncode : Function.Injective (encodedKey encodeAddress))
    (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (initial : ControllerSupplyMap) (initialHost finalHost : RawSupplyMap)
    (steps : List (common.types.pool.HubAssetKey ×
      Option common.types.pool.AccountPositionRaw))
    (account : common.types.controller.Account)
    (key : common.types.pool.HubAssetKey)
    (productionKey : ProductionMarketKey)
    (raw : common.types.pool.AccountPositionRaw)
    (position : common.types.pool.AccountPosition)
    (amount : Std.I128) (action : common.types.pool.PoolAction)
    (submitted : pool_aeneas.types.pool.PoolAction)
    (hTrace : SupplyUpdateTrace encodeAddress initial initialHost steps
      account.supply_positions finalHost)
    (hInitial : SupplySharesMatch encodeAddress initial initialHost)
    (hKey : productionPositionKey productionKey = encodedKey encodeAddress key)
    (hGet : entrypoints_soroban_sdk_aeneas_shim.Map.get account.supply_positions key = ok (some raw))
    (hPosition : ctrl_strat_aeneas.positions.get_supply_position_or_panic env account key =
      ok position)
    (hAction : ctrl_strat_aeneas.positions.make_pool_action
      (core.convert.IntoFrom
        common.types.pool.ScaledPositionRaw.Insts.CoreConvertFromShared0AccountPosition)
      position amount key = ok action)
    (hSubmitted : submitted = poolAction action) :
    submitted.position.scaled_amount.val =
      projectedShare (productionPositionKey productionKey)
        (projectRawSupply finalHost) := by
  exact supply_action_matches_host_share_of_match encodeAddress hEncode env account
    key productionKey finalHost raw position amount action submitted hKey
    (supply_trace_preserves_match encodeAddress hEncode hTrace hInitial)
    hGet hPosition hAction hSubmitted

theorem debt_action_after_updates_matches_host_share
    (encodeAddress : Nat → RuntimeVal)
    (hEncode : Function.Injective (encodedKey encodeAddress))
    (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (initial : ControllerDebtMap) (initialHost finalHost : RawDebtMap)
    (steps : List (common.types.pool.HubAssetKey ×
      Option common.types.pool.DebtPositionRaw))
    (account : common.types.controller.Account)
    (key : common.types.pool.HubAssetKey)
    (productionKey : ProductionMarketKey)
    (raw : common.types.pool.DebtPositionRaw)
    (position : common.types.pool.DebtPosition)
    (amount : Std.I128) (action : common.types.pool.PoolAction)
    (submitted : pool_aeneas.types.pool.PoolAction)
    (hTrace : DebtUpdateTrace encodeAddress initial initialHost steps
      account.borrow_positions finalHost)
    (hInitial : DebtSharesMatch encodeAddress initial initialHost)
    (hKey : productionPositionKey productionKey = encodedKey encodeAddress key)
    (hGet : entrypoints_soroban_sdk_aeneas_shim.Map.get account.borrow_positions key = ok (some raw))
    (hPosition : ctrl_strat_aeneas.positions.get_debt_position_or_panic env account key =
      ok position)
    (hAction : ctrl_strat_aeneas.positions.make_pool_action
      (core.convert.IntoFrom
        common.types.pool.ScaledPositionRaw.Insts.CoreConvertFromShared0DebtPosition)
      position amount key = ok action)
    (hSubmitted : submitted = poolAction action) :
    submitted.position.scaled_amount.val =
      projectedShare (productionPositionKey productionKey)
        (projectRawDebt finalHost) := by
  exact debt_action_matches_host_share_of_match encodeAddress hEncode env account
    key productionKey finalHost raw position amount action submitted hKey
    (debt_trace_preserves_match encodeAddress hEncode hTrace hInitial)
    hGet hPosition hAction hSubmitted


/-- A pool action built from the controller's successful supply lookup has
the share stored in the production-shaped raw supply map, provided the host
map is the encoding of that controller account map. -/
theorem supply_action_matches_host_share
    (encodeAddress : Nat → RuntimeVal)
    (hEncode : Function.Injective (encodedKey encodeAddress))
    (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (account : common.types.controller.Account)
    (key : common.types.pool.HubAssetKey)
    (productionKey : ProductionMarketKey)
    (oldSupply : RawSupplyMap)
    (raw : common.types.pool.AccountPositionRaw)
    (position : common.types.pool.AccountPosition)
    (amount : Std.I128) (action : common.types.pool.PoolAction)
    (submitted : pool_aeneas.types.pool.PoolAction)
    (hKey : productionPositionKey productionKey = encodedKey encodeAddress key)
    (hHost : oldSupply = supplyMap encodeAddress account.supply_positions)
    (hGet : entrypoints_soroban_sdk_aeneas_shim.Map.get account.supply_positions key = ok (some raw))
    (hPosition : ctrl_strat_aeneas.positions.get_supply_position_or_panic env account key =
      ok position)
    (hAction : ctrl_strat_aeneas.positions.make_pool_action
      (core.convert.IntoFrom
        common.types.pool.ScaledPositionRaw.Insts.CoreConvertFromShared0AccountPosition)
      position amount key = ok action)
    (hSubmitted : submitted = poolAction action) :
    submitted.position.scaled_amount.val =
      projectedShare (productionPositionKey productionKey) (projectRawSupply oldSupply) := by
  have hShares := (supply_action_uses_stored_raw_share env account key raw position amount
    action hGet hPosition hAction).1
  have hStored := supply_share_of_extracted_get encodeAddress hEncode
    account.supply_positions key raw hGet
  simpa [hSubmitted, poolAction, hHost, hKey, hShares] using hStored.symm

/-- The corresponding debt action reads exactly the scaled debt share from
the production-shaped host map under the same explicit map relation. -/
theorem debt_action_matches_host_share
    (encodeAddress : Nat → RuntimeVal)
    (hEncode : Function.Injective (encodedKey encodeAddress))
    (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (account : common.types.controller.Account)
    (key : common.types.pool.HubAssetKey)
    (productionKey : ProductionMarketKey)
    (oldDebt : RawDebtMap)
    (raw : common.types.pool.DebtPositionRaw)
    (position : common.types.pool.DebtPosition)
    (amount : Std.I128) (action : common.types.pool.PoolAction)
    (submitted : pool_aeneas.types.pool.PoolAction)
    (hKey : productionPositionKey productionKey = encodedKey encodeAddress key)
    (hHost : oldDebt = debtMap encodeAddress account.borrow_positions)
    (hGet : entrypoints_soroban_sdk_aeneas_shim.Map.get account.borrow_positions key = ok (some raw))
    (hPosition : ctrl_strat_aeneas.positions.get_debt_position_or_panic env account key =
      ok position)
    (hAction : ctrl_strat_aeneas.positions.make_pool_action
      (core.convert.IntoFrom
        common.types.pool.ScaledPositionRaw.Insts.CoreConvertFromShared0DebtPosition)
      position amount key = ok action)
    (hSubmitted : submitted = poolAction action) :
    submitted.position.scaled_amount.val =
      projectedShare (productionPositionKey productionKey) (projectRawDebt oldDebt) := by
  have hShares := (debt_action_uses_stored_raw_share env account key raw position amount
    action hGet hPosition hAction).1
  have hStored := debt_share_of_extracted_get encodeAddress hEncode
    account.borrow_positions key raw hGet
  simpa [hSubmitted, poolAction, hHost, hKey, hShares] using hStored.symm

/-! The controller liquidation extraction and the entrypoint extraction use
distinct Lean copies of the shared Rust types. This projection joins the
receiver account returned by the former to the production-shaped raw supply
map used by the storage bridge. -/

def creditReceiverKey (encodeAddress : Nat → RuntimeVal)
    (key : controller_aeneas.types.HubAssetKey) : RuntimeVal :=
  productionPositionKey {
    hubId := key.hub_id,
    asset := encodeAddress key.asset }

theorem creditReceiverKey_injective (encodeAddress : Nat → RuntimeVal)
    (hAddress : Function.Injective encodeAddress) :
    Function.Injective (creditReceiverKey encodeAddress) := by
  intro left right h
  cases left with
  | mk leftHub leftAsset =>
    cases right with
    | mk rightHub rightAsset =>
      have hFields := productionPositionKey_injective h
      have hHub : leftHub = rightHub :=
        congrArg ProductionMarketKey.hubId hFields
      have hAsset : encodeAddress leftAsset = encodeAddress rightAsset :=
        congrArg ProductionMarketKey.asset hFields
      cases hHub
      cases hAddress hAsset
      rfl

def creditReceiverSupplyMap (encodeAddress : Nat → RuntimeVal)
    (receiver : controller_aeneas.types.Account) : RawSupplyMap :=
  receiver.supply_positions.map fun (key, raw) =>
    (creditReceiverKey encodeAddress key,
      { scaledAmount := raw.scaled_amount,
        liquidationThreshold := raw.liquidation_threshold,
        liquidationBonus := raw.liquidation_bonus,
        loanToValue := raw.loan_to_value,
        liquidationFees := raw.liquidation_fees })

def creditReceiverEntrypointSupply
    (receiver : controller_aeneas.types.Account) :
    entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey
      common.types.pool.AccountPositionRaw :=
  receiver.supply_positions.map fun (key, raw) =>
    ({ hub_id := key.hub_id, asset := key.asset },
      { scaled_amount := raw.scaled_amount,
        liquidation_threshold := raw.liquidation_threshold,
        liquidation_bonus := raw.liquidation_bonus,
        loan_to_value := raw.loan_to_value,
        liquidation_fees := raw.liquidation_fees })

def creditReceiverEntrypointDebt
    (receiver : controller_aeneas.types.Account) :
    entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey
      common.types.pool.DebtPositionRaw :=
  receiver.borrow_positions.map fun (key, raw) =>
    ({ hub_id := key.hub_id, asset := key.asset },
      { scaled_amount := raw.scaled_amount })

def creditReceiverEntrypointAccount
    (receiver : controller_aeneas.types.Account)
    (mode : common.types.shared.PositionMode) :
    common.types.controller.Account :=
  { owner := receiver.owner,
    spoke_id := receiver.spoke_id,
    mode,
    supply_positions := creditReceiverEntrypointSupply receiver,
    borrow_positions := creditReceiverEntrypointDebt receiver }

theorem credit_receiver_supply_conversion_eq_raw_map
    (encodeAddress : Nat → RuntimeVal)
    (receiver : controller_aeneas.types.Account) :
    supplyMap encodeAddress (creditReceiverEntrypointSupply receiver) =
      creditReceiverSupplyMap encodeAddress receiver := by
  simp [supplyMap, creditReceiverEntrypointSupply,
    creditReceiverSupplyMap, supplyRaw, encodedKey, creditReceiverKey,
    List.map_map, Function.comp_def]

/-- Source setter and production-shaped host writer select the same
empty-map removal or nonempty-map set branch, with corresponding payloads.
The SDK `Persistent.set/remove` effect is still a trusted boundary. -/
theorem credit_receiver_setter_host_dispatch_matches
    (encodeAddress : Nat → RuntimeVal)
    (sourceEnv : entrypoints_soroban_sdk_aeneas_shim.Env)
    (hostEnv : EnvState) (controller : Auth.ContractId)
    (receiverId : Std.U64)
    (receiver : controller_aeneas.types.Account) :
    match receiver.supply_positions with
    | [] =>
        ctrl_strat_aeneas.storage.set_supply_positions sourceEnv receiverId
          (creditReceiverEntrypointSupply receiver) =
            entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.remove ⟨0#u64⟩
              (common.types.controller.ControllerKey.SupplyPositions receiverId) ∧
        writeRawSupply hostEnv controller receiverId
          (creditReceiverSupplyMap encodeAddress receiver) =
            CrossContract.storageRemoveOn hostEnv controller rawSupplyCodec receiverId
    | _ :: _ =>
        ctrl_strat_aeneas.storage.set_supply_positions sourceEnv receiverId
          (creditReceiverEntrypointSupply receiver) =
            entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.set ⟨0#u64⟩
              (common.types.controller.ControllerKey.SupplyPositions receiverId)
              (creditReceiverEntrypointSupply receiver) ∧
        writeRawSupply hostEnv controller receiverId
          (creditReceiverSupplyMap encodeAddress receiver) =
            CrossContract.storageSetOn hostEnv controller rawSupplyCodec receiverId
              (creditReceiverSupplyMap encodeAddress receiver) := by
  cases hPositions : receiver.supply_positions with
  | nil =>
      constructor
      · simpa [creditReceiverEntrypointSupply, hPositions] using
          set_supply_positions_empty_removes_slot sourceEnv receiverId
      · simp [writeRawSupply, creditReceiverSupplyMap, hPositions]
  | cons head tail =>
      constructor
      · cases hImage : creditReceiverEntrypointSupply receiver with
        | nil => simp [creditReceiverEntrypointSupply, hPositions] at hImage
        | cons first rest =>
            simpa [hImage] using
              set_supply_positions_nonempty_writes_slot sourceEnv receiverId first rest
      · simp [writeRawSupply, creditReceiverSupplyMap, hPositions]

/-- The extracted supply-side finalizer passes the converted receiver's
entire raw map to the production setter. This identifies the precise source
argument before any claim about the Soroban host effect. -/
theorem credit_receiver_finalizer_setter_argument
    (encodeAddress : Nat → RuntimeVal)
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (receiverId : Std.U64)
    (receiver : controller_aeneas.types.Account)
    (mode : common.types.shared.PositionMode)
    (cache cache2 : ctrl_strat_aeneas.context.Context)
    (hFinal : ctrl_strat_aeneas.positions.finalize_position_flow env
      receiverId (creditReceiverEntrypointAccount receiver mode) cache
        .Supply false = ok cache2) :
    ctrl_strat_aeneas.storage.set_supply_positions env receiverId
      (creditReceiverEntrypointSupply receiver) = ok () ∧
    supplyMap encodeAddress (creditReceiverEntrypointSupply receiver) =
      creditReceiverSupplyMap encodeAddress receiver := by
  refine ⟨?_, credit_receiver_supply_conversion_eq_raw_map
    encodeAddress receiver⟩
  exact finalize_supply_writes_returned_map env receiverId
    (creditReceiverEntrypointAccount receiver mode) cache cache2 false hFinal

/-- The production-shaped projection of the extracted receiver map carries
the exact same selected scaled balance. -/
theorem credit_receiver_projected_share
    (encodeAddress : Nat → RuntimeVal)
    (hAddress : Function.Injective encodeAddress)
    (receiver : controller_aeneas.types.Account)
    (key : controller_aeneas.types.HubAssetKey) :
    projectedShare (creditReceiverKey encodeAddress key)
      (projectRawSupply (creditReceiverSupplyMap encodeAddress receiver)) =
        ControllerAeneas.Proofs.receiverSupplyScaled receiver key := by
  classical
  have hLookup := find_mapped (creditReceiverKey encodeAddress)
    (creditReceiverKey_injective encodeAddress hAddress)
    (fun raw : controller_aeneas.types.AccountPositionRaw => raw.scaled_amount)
    receiver.supply_positions key
  simp only [Option.map_map, Function.comp_def] at hLookup
  have hRight :
      (((receiver.supply_positions.find?
        (fun p => decide (p.1 = key))).map
        (fun p => p.2.scaled_amount)).getD 0#i128).val =
        ControllerAeneas.Proofs.receiverSupplyScaled receiver key := by
    unfold ControllerAeneas.Proofs.receiverSupplyScaled
    cases h : receiver.supply_positions.find? (fun p => decide (p.1 = key)) with
    | none => simp [ControllerAeneas.Proofs.mapLookup, h]
    | some pair =>
        rcases pair with ⟨k, raw⟩
        simp [ControllerAeneas.Proofs.mapLookup, h]
  have hProjected :=
    (congrArg (fun x : Option Std.I128 => (x.getD 0#i128).val) hLookup).trans hRight
  simpa [projectedShare, lookup, projectRawSupply,
    creditReceiverSupplyMap, List.map_map,
    Function.comp_def] using hProjected

/-- A successful extracted credit batch changes the projected raw receiver
map by exactly the sum of its split credits at the queried market key. -/
theorem credit_receiver_projected_batch_delta
    (encodeAddress : Nat → RuntimeVal)
    (hAddress : Function.Injective encodeAddress)
    (env : controller_soroban_sdk_aeneas_shim.Env)
    (account receiver account1 receiver1 : controller_aeneas.types.Account)
    (cache cache1 : controller_aeneas.context.Context)
    (seized : controller_soroban_sdk_aeneas_shim.Vec
      controller_aeneas.types.SeizeEntry)
    (hNonneg : ∀ key raw,
      ControllerAeneas.Proofs.mapLookup receiver.supply_positions key = some raw →
        0 ≤ raw.scaled_amount.val)
    (hApply : controller_aeneas.positions.liquidation.apply.apply_liquidation_share_credit
      env account receiver seized cache = ok (account1, receiver1, cache1))
    (key : controller_aeneas.types.HubAssetKey) :
    projectedShare (creditReceiverKey encodeAddress key)
      (projectRawSupply (creditReceiverSupplyMap encodeAddress receiver1)) =
    projectedShare (creditReceiverKey encodeAddress key)
      (projectRawSupply (creditReceiverSupplyMap encodeAddress receiver)) +
      ((((seized : List controller_aeneas.types.SeizeEntry).filter
        (fun e => decide (e.hub_asset = key))).map
        (ControllerAeneas.Proofs.receiverCreditValue env)).sum) := by
  rw [credit_receiver_projected_share encodeAddress hAddress receiver1 key,
    credit_receiver_projected_share encodeAddress hAddress receiver key]
  exact ControllerAeneas.Proofs.apply_liquidation_share_credit_receiver_map_balance
    env account receiver account1 receiver1 cache cache1 seized hNonneg hApply key

/-- With the actual extracted finalizer given the receiver returned by the
credit batch, its setter receives an account map whose selected shares have
increased by exactly the batch's calculated credit for that market. -/
theorem credit_receiver_source_setter_reconciles
    (encodeAddress : Nat → RuntimeVal)
    (hAddress : Function.Injective encodeAddress)
    (creditEnv : controller_soroban_sdk_aeneas_shim.Env)
    (account receiver account1 receiver1 : controller_aeneas.types.Account)
    (creditCache creditCache1 : controller_aeneas.context.Context)
    (seized : controller_soroban_sdk_aeneas_shim.Vec controller_aeneas.types.SeizeEntry)
    (hNonneg : ∀ key raw,
      ControllerAeneas.Proofs.mapLookup receiver.supply_positions key = some raw →
        0 ≤ raw.scaled_amount.val)
    (hApply : controller_aeneas.positions.liquidation.apply.apply_liquidation_share_credit
      creditEnv account receiver seized creditCache =
        ok (account1, receiver1, creditCache1))
    (entryEnv : entrypoints_soroban_sdk_aeneas_shim.Env) (receiverId : Std.U64)
    (mode : common.types.shared.PositionMode)
    (entryCache entryCache1 : ctrl_strat_aeneas.context.Context)
    (hFinal : ctrl_strat_aeneas.positions.finalize_position_flow entryEnv
      receiverId (creditReceiverEntrypointAccount receiver1 mode) entryCache
        .Supply false = ok entryCache1)
    (key : controller_aeneas.types.HubAssetKey) :
    ctrl_strat_aeneas.storage.set_supply_positions entryEnv receiverId
      (creditReceiverEntrypointSupply receiver1) = ok () ∧
    projectedShare (creditReceiverKey encodeAddress key)
      (projectRawSupply (supplyMap encodeAddress
        (creditReceiverEntrypointSupply receiver1))) =
      projectedShare (creditReceiverKey encodeAddress key)
        (projectRawSupply (creditReceiverSupplyMap encodeAddress receiver)) +
      ((((seized : List controller_aeneas.types.SeizeEntry).filter
        (fun e => decide (e.hub_asset = key))).map
        (ControllerAeneas.Proofs.receiverCreditValue creditEnv)).sum) := by
  have hSetter := (credit_receiver_finalizer_setter_argument encodeAddress
    entryEnv receiverId receiver1 mode entryCache entryCache1 hFinal).1
  refine ⟨hSetter, ?_⟩
  rw [credit_receiver_supply_conversion_eq_raw_map]
  exact credit_receiver_projected_batch_delta encodeAddress hAddress
    creditEnv account receiver account1 receiver1 creditCache creditCache1
    seized hNonneg hApply key

/-- If the production-shaped receiver map returned by the extracted credit
batch is the value committed by the host supply-map write, the host readback
returns that exact map and its share delta is the source-proved credit sum. -/
theorem credit_receiver_host_write_reads_batch_delta
    (encodeAddress : Nat → RuntimeVal)
    (hAddress : Function.Injective encodeAddress)
    (env : controller_soroban_sdk_aeneas_shim.Env)
    (account receiver account1 receiver1 : controller_aeneas.types.Account)
    (cache cache1 : controller_aeneas.context.Context)
    (seized : controller_soroban_sdk_aeneas_shim.Vec controller_aeneas.types.SeizeEntry)
    (hNonneg : ∀ key raw,
      ControllerAeneas.Proofs.mapLookup receiver.supply_positions key = some raw →
        0 ≤ raw.scaled_amount.val)
    (hApply : controller_aeneas.positions.liquidation.apply.apply_liquidation_share_credit
      env account receiver seized cache = ok (account1, receiver1, cache1))
    (controller : Auth.ContractId) (receiverId : Std.U64)
    (before after : EnvState)
    (hBefore : readRawSupply before controller receiverId =
      ok (creditReceiverSupplyMap encodeAddress receiver))
    (hWrite : writeRawSupply before controller receiverId
      (creditReceiverSupplyMap encodeAddress receiver1) = ok after)
    (key : controller_aeneas.types.HubAssetKey) :
    readRawSupply before controller receiverId =
      ok (creditReceiverSupplyMap encodeAddress receiver) ∧
    readRawSupply after controller receiverId =
      ok (creditReceiverSupplyMap encodeAddress receiver1) ∧
    projectedShare (creditReceiverKey encodeAddress key)
      (projectRawSupply (creditReceiverSupplyMap encodeAddress receiver1)) =
      projectedShare (creditReceiverKey encodeAddress key)
        (projectRawSupply (creditReceiverSupplyMap encodeAddress receiver)) +
      ((((seized : List controller_aeneas.types.SeizeEntry).filter
        (fun e => decide (e.hub_asset = key))).map
        (ControllerAeneas.Proofs.receiverCreditValue env)).sum) := by
  exact ⟨hBefore, readRawSupply_after_write hWrite,
    credit_receiver_projected_batch_delta encodeAddress hAddress env
      account receiver account1 receiver1 cache cache1 seized hNonneg
      hApply key⟩

/-- A later call with the committed store and read permission loads the
receiver map written after the source-proved credit batch. -/
theorem credit_receiver_fresh_call_reads_committed
    (encodeAddress : Nat → RuntimeVal)
    (receiver1 : controller_aeneas.types.Account)
    (controller : Auth.ContractId) (receiverId : Std.U64)
    (before after fresh : EnvState)
    (hWrite : writeRawSupply before controller receiverId
      (creditReceiverSupplyMap encodeAddress receiver1) = ok after)
    (hAfterReadable : after.ctx.storage.footprint
      ⟨controller, .persistent, rawSupplyCodec.encodeKey receiverId⟩ =
        some .readOnly ∨
      after.ctx.storage.footprint
      ⟨controller, .persistent, rawSupplyCodec.encodeKey receiverId⟩ =
        some .readWrite)
    (hFreshStore : fresh.state.store = after.state.store)
    (hFreshReadable : fresh.ctx.storage.footprint
      ⟨controller, .persistent, rawSupplyCodec.encodeKey receiverId⟩ =
        some .readOnly ∨
      fresh.ctx.storage.footprint
      ⟨controller, .persistent, rawSupplyCodec.encodeKey receiverId⟩ =
        some .readWrite) :
    readRawSupply fresh controller receiverId =
      ok (creditReceiverSupplyMap encodeAddress receiver1) := by
  have hAfter := readRawSupply_after_write hWrite
  have hStored :=
    (readRawSupply_eq_store_of_readable after controller receiverId
      hAfterReadable).symm.trans hAfter
  rw [readRawSupply_eq_store_of_readable fresh controller receiverId
    hFreshReadable, hFreshStore]
  exact hStored

/-- Source credit, extracted finalization, and host persistence compose across
the call boundary. The host write equality is the remaining SDK effect
correspondence premise; no successful source setter is treated as a write by
itself. -/
theorem credit_receiver_source_to_fresh_call_reconciles
    (encodeAddress : Nat → RuntimeVal)
    (hAddress : Function.Injective encodeAddress)
    (creditEnv : controller_soroban_sdk_aeneas_shim.Env)
    (account receiver account1 receiver1 : controller_aeneas.types.Account)
    (creditCache creditCache1 : controller_aeneas.context.Context)
    (seized : controller_soroban_sdk_aeneas_shim.Vec controller_aeneas.types.SeizeEntry)
    (hNonneg : ∀ key raw,
      ControllerAeneas.Proofs.mapLookup receiver.supply_positions key = some raw →
        0 ≤ raw.scaled_amount.val)
    (hApply : controller_aeneas.positions.liquidation.apply.apply_liquidation_share_credit
      creditEnv account receiver seized creditCache =
        ok (account1, receiver1, creditCache1))
    (entryEnv : entrypoints_soroban_sdk_aeneas_shim.Env) (receiverId : Std.U64)
    (mode : common.types.shared.PositionMode)
    (entryCache entryCache1 : ctrl_strat_aeneas.context.Context)
    (hFinal : ctrl_strat_aeneas.positions.finalize_position_flow entryEnv
      receiverId (creditReceiverEntrypointAccount receiver1 mode) entryCache
        .Supply false = ok entryCache1)
    (controller : Auth.ContractId) (before after fresh : EnvState)
    (hWrite : writeRawSupply before controller receiverId
      (creditReceiverSupplyMap encodeAddress receiver1) = ok after)
    (hAfterReadable : after.ctx.storage.footprint
      ⟨controller, .persistent, rawSupplyCodec.encodeKey receiverId⟩ =
        some .readOnly ∨
      after.ctx.storage.footprint
      ⟨controller, .persistent, rawSupplyCodec.encodeKey receiverId⟩ =
        some .readWrite)
    (hFreshStore : fresh.state.store = after.state.store)
    (hFreshReadable : fresh.ctx.storage.footprint
      ⟨controller, .persistent, rawSupplyCodec.encodeKey receiverId⟩ =
        some .readOnly ∨
      fresh.ctx.storage.footprint
      ⟨controller, .persistent, rawSupplyCodec.encodeKey receiverId⟩ =
        some .readWrite)
    (key : controller_aeneas.types.HubAssetKey) :
    ctrl_strat_aeneas.storage.set_supply_positions entryEnv receiverId
      (creditReceiverEntrypointSupply receiver1) = ok () ∧
    readRawSupply fresh controller receiverId =
      ok (creditReceiverSupplyMap encodeAddress receiver1) ∧
    projectedShare (creditReceiverKey encodeAddress key)
      (projectRawSupply (creditReceiverSupplyMap encodeAddress receiver1)) =
      projectedShare (creditReceiverKey encodeAddress key)
        (projectRawSupply (creditReceiverSupplyMap encodeAddress receiver)) +
      ((((seized : List controller_aeneas.types.SeizeEntry).filter
        (fun e => decide (e.hub_asset = key))).map
        (ControllerAeneas.Proofs.receiverCreditValue creditEnv)).sum) := by
  have hSource := credit_receiver_source_setter_reconciles encodeAddress
    hAddress creditEnv account receiver account1 receiver1 creditCache
    creditCache1 seized hNonneg hApply entryEnv receiverId mode entryCache
    entryCache1 hFinal key
  refine ⟨hSource.1, ?_, ?_⟩
  · exact credit_receiver_fresh_call_reads_committed encodeAddress receiver1
      controller receiverId before after fresh hWrite hAfterReadable
      hFreshStore hFreshReadable
  · simpa [credit_receiver_supply_conversion_eq_raw_map] using hSource.2

end SorobanBridge.ControllerMap

#assert_module_standard_axioms
