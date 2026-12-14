-- External models for `ControllerAeneas` (`SorobanLeanAeneas.{CoreModels,SdkModels}`).
module
public import Aeneas
public import ControllerAeneas.Types
public import SorobanLeanAeneas.CoreModels
public import SorobanLeanAeneas.SdkModels
@[expose] public section
open Aeneas Aeneas.Std Result ControlFlow Error controller_aeneas
set_option linter.dupNamespace false
set_option linter.unusedVariables false
set_option linter.style.longLine false

namespace aeneas_controller_shim.I256
abbrev MIN : Int := SorobanLeanAeneas.SdkModels.I256.MIN
abbrev MAX : Int := SorobanLeanAeneas.SdkModels.I256.MAX
abbrev checked : Int → Result aeneas_controller_shim.I256 := SorobanLeanAeneas.SdkModels.I256.checked
abbrev from_i128 : aeneas_controller_shim.Env → Std.I128 → Result aeneas_controller_shim.I256 := SorobanLeanAeneas.SdkModels.I256.from_i128
abbrev to_i128 : aeneas_controller_shim.I256 → Result (Option Std.I128) := SorobanLeanAeneas.SdkModels.I256.to_i128
abbrev add : aeneas_controller_shim.I256 → aeneas_controller_shim.I256 → Result aeneas_controller_shim.I256 := SorobanLeanAeneas.SdkModels.I256.add
abbrev sub : aeneas_controller_shim.I256 → aeneas_controller_shim.I256 → Result aeneas_controller_shim.I256 := SorobanLeanAeneas.SdkModels.I256.sub
abbrev mul : aeneas_controller_shim.I256 → aeneas_controller_shim.I256 → Result aeneas_controller_shim.I256 := SorobanLeanAeneas.SdkModels.I256.mul
abbrev div : aeneas_controller_shim.I256 → aeneas_controller_shim.I256 → Result aeneas_controller_shim.I256 := SorobanLeanAeneas.SdkModels.I256.div
abbrev rem_euclid : aeneas_controller_shim.I256 → aeneas_controller_shim.I256 → Result aeneas_controller_shim.I256 := SorobanLeanAeneas.SdkModels.I256.rem_euclid
abbrev Insts.CoreCmpPartialEqI256.eq : aeneas_controller_shim.I256 → aeneas_controller_shim.I256 → Result Bool := SorobanLeanAeneas.SdkModels.I256.eq
abbrev Insts.CoreCmpPartialOrdI256.partial_cmp : aeneas_controller_shim.I256 → aeneas_controller_shim.I256 → Result (Option Ordering) := SorobanLeanAeneas.SdkModels.I256.partial_cmp
end aeneas_controller_shim.I256

def aeneas_controller_shim.Address.Insts.CoreCloneClone.clone (a : aeneas_controller_shim.Address) : Result aeneas_controller_shim.Address := ok a
def aeneas_controller_shim.Address.Insts.CoreCmpPartialEqAddress.eq (a b : aeneas_controller_shim.Address) : Result Bool := ok (decide (a = b))

-- Vec/Map: the `SorobanLeanAeneas.SdkModels` collection models (front-first list,
-- association list), as for `EntrypointsAeneas`. `Map.set` stays local below.
section
open SorobanLeanAeneas
abbrev aeneas_controller_shim.Vec.Insts.CoreCloneClone.clone {T : Type _} (_ : core.clone.Clone T) : aeneas_controller_shim.Vec T → Result (aeneas_controller_shim.Vec T) := SdkModels.Vec.clone
abbrev aeneas_controller_shim.Vec.new (T : Type _) : aeneas_controller_shim.Env → Result (aeneas_controller_shim.Vec T) := SdkModels.Vec.new T
abbrev aeneas_controller_shim.Vec.push_back {T : Type _} : aeneas_controller_shim.Vec T → T → Result (aeneas_controller_shim.Vec T) := SdkModels.Vec.push_back
abbrev aeneas_controller_shim.Vec.iter {T : Type _} : aeneas_controller_shim.Vec T → Result (aeneas_controller_shim.VecIter T) := SdkModels.Vec.iter
abbrev aeneas_controller_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next {T : Type _} : aeneas_controller_shim.VecIter T → Result (Option T × aeneas_controller_shim.VecIter T) := SdkModels.Vec.iter_next
abbrev aeneas_controller_shim.Vec.len {T : Type _} : aeneas_controller_shim.Vec T → Result Std.U32 := SdkModels.Vec.len
abbrev aeneas_controller_shim.Vec.is_empty {T : Type _} : aeneas_controller_shim.Vec T → Result Bool := SdkModels.Vec.is_empty
abbrev aeneas_controller_shim.Vec.get {T : Type _} : aeneas_controller_shim.Vec T → Std.U32 → Result (Option T) := SdkModels.Vec.get
abbrev aeneas_controller_shim.Vec.set {T : Type _} : aeneas_controller_shim.Vec T → Std.U32 → T → Result (aeneas_controller_shim.Vec T) := SdkModels.Vec.set
abbrev aeneas_controller_shim.Vec.remove {T : Type _} : aeneas_controller_shim.Vec T → Std.U32 → Result (Option Unit × aeneas_controller_shim.Vec T) := SdkModels.Vec.remove
abbrev aeneas_controller_shim.Vec.append {T : Type _} : aeneas_controller_shim.Vec T → aeneas_controller_shim.Vec T → Result (aeneas_controller_shim.Vec T) := SdkModels.Vec.append
abbrev aeneas_controller_shim.Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter {T : Type _} : aeneas_controller_shim.Vec T → Result (aeneas_controller_shim.VecIter T) := SdkModels.Vec.iter
abbrev ControllerShared0Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter {T : Type _} : aeneas_controller_shim.Vec T → Result (aeneas_controller_shim.VecIter T) := SdkModels.Vec.iter

abbrev aeneas_controller_shim.Map.new (K V : Type _) : aeneas_controller_shim.Env → Result (aeneas_controller_shim.Map K V) := SdkModels.Map.new K V
noncomputable abbrev aeneas_controller_shim.Map.get {K V : Type _} : aeneas_controller_shim.Map K V → K → Result (Option V) := SdkModels.Map.get
abbrev aeneas_controller_shim.Map.len {K V : Type _} : aeneas_controller_shim.Map K V → Result Std.U32 := SdkModels.Map.len
abbrev aeneas_controller_shim.Map.is_empty {K V : Type _} : aeneas_controller_shim.Map K V → Result Bool := SdkModels.Map.is_empty
abbrev aeneas_controller_shim.Map.keys {K V : Type _} : aeneas_controller_shim.Map K V → Result (aeneas_controller_shim.Vec K) := SdkModels.Map.keys
abbrev aeneas_controller_shim.Map.iter {K V : Type _} : aeneas_controller_shim.Map K V → Result (aeneas_controller_shim.VecIter (K × V)) := SdkModels.Map.iter
end

open Classical in
noncomputable def aeneas_controller_shim.Map.set {K : Type _} {V : Type _} (m : aeneas_controller_shim.Map K V) (k : K) (v : V) : Result (aeneas_controller_shim.Map K V) :=
  if (m : List (K × V)).any (fun e => decide (e.1 = k)) then ok ((m : List (K × V)).map (fun e => if e.1 = k then (k, v) else e))
  else ok ((m : List (K × V)) ++ [(k, v)])

opaque poolIndex : types.HubAssetKey → types.MarketIndexRaw := fun _ => { borrow_index := 0#i128, supply_index := 0#i128 }
opaque oraclePrice : aeneas_controller_shim.Address → Option types.PriceFeedRaw := fun _ => none
def external.fetch_market_index (_ : aeneas_controller_shim.Env) (k : types.HubAssetKey) : Result types.MarketIndexRaw := ok (poolIndex k)

open Classical in
noncomputable def loadOne (ctx : context.Context) (k : types.HubAssetKey) : Result context.Context :=
  let withPrice : Result context.Context :=
    if (ctx.token_prices : List _).any (fun e => decide (e.1 = k.asset)) then ok ctx
    else match oraclePrice k.asset with
      | some p => ok { ctx with token_prices := (ctx.token_prices : List _) ++ [(k.asset, p)] }
      | none => fail .panic
  do
    let c ← withPrice
    if (c.market_indexes : List _).any (fun e => decide (e.1 = k)) then ok c
    else ok { c with market_indexes := (c.market_indexes : List _) ++ [(k, poolIndex k)] }

noncomputable def context.Context.load_markets (ctx : context.Context) (keys : aeneas_controller_shim.Vec types.HubAssetKey) : Result context.Context :=
  (keys : List types.HubAssetKey).foldlM loadOne ctx

opaque poolAddress : aeneas_controller_shim.Address := 0
def context.Context.cached_pool_address (ctx : context.Context) : Result (aeneas_controller_shim.Address × context.Context) := ok (poolAddress, ctx)
opaque spokeConfigOf : Std.U32 → Option types.SpokeConfig := fun _ => none
def context.Context.spoke_config (ctx : context.Context) (spoke : Std.U32) : Result (types.SpokeConfig × context.Context) :=
  match spokeConfigOf spoke with | some c => ok (c, ctx) | none => fail .panic
opaque spokeAssetConfig : Std.U32 → types.HubAssetKey → Option types.AssetConfig := fun _ _ => none
def context.Context.require_spoke_asset (ctx : context.Context) (spoke : Std.U32) (k : types.HubAssetKey) : Result (types.AssetConfig × context.Context) :=
  match spokeAssetConfig spoke k with | some c => ok (c, ctx) | none => fail .panic
opaque spokeExitOk : Std.U32 → spoke_usage.UsageSide → types.HubAssetKey → math.fp.Ray → Bool := fun _ _ _ _ => true
def context.Context.apply_spoke_exit (ctx : context.Context) (spoke : Std.U32) (side : spoke_usage.UsageSide) (k : types.HubAssetKey) (d : math.fp.Ray) : Result context.Context :=
  if spokeExitOk spoke side k d then ok ctx else fail .panic
def context.Context.record_supply_position_update (ctx : context.Context) (_ : events.ControllerPositionAction) (_ : types.HubAssetKey) (_ _ : Std.I128) (_ : types.AccountPosition) : Result context.Context := ok ctx
opaque spokeFlagsAllow : Std.U32 → types.HubAssetKey → positions.ControllerFreezePolicy → Bool := fun _ _ _ => true
def positions.enforce_spoke_asset_flags (_ : aeneas_controller_shim.Env) (ctx : context.Context) (spoke : Std.U32) (k : types.HubAssetKey) (p : positions.ControllerFreezePolicy) : Result context.Context :=
  if spokeFlagsAllow spoke k p then ok ctx else fail .panic
opaque transferReceived : aeneas_controller_shim.Address → aeneas_controller_shim.Address → aeneas_controller_shim.Address → Std.I128 → Std.I128 := fun _ _ _ a => a
def payment_legs.transfer_amount_measured (_ : aeneas_controller_shim.Env) (asset src dst : aeneas_controller_shim.Address) (amount : Std.I128) (_ : errors.ControllerGenericError) : Result Std.I128 :=
  if 0 < amount.val then ok (transferReceived asset src dst amount) else fail .panic

opaque positions.apply_repay_batch : aeneas_controller_shim.Env → types.Account → aeneas_controller_shim.Address → events.ControllerPositionAction → aeneas_controller_shim.Vec types.PoolAction → context.Context →
    Result (aeneas_controller_shim.Vec types.PoolPositionMutation × types.Account × context.Context)
opaque positions.apply_withdraw_batch : aeneas_controller_shim.Env → types.Account → aeneas_controller_shim.Address → positions.ControllerWithdrawKind → events.ControllerPositionAction → aeneas_controller_shim.Vec types.PoolWithdrawEntry → context.Context →
    Result (aeneas_controller_shim.Vec types.PoolPositionMutation × types.Account × context.Context)
opaque external.pool.pool_seize_positions_call : aeneas_controller_shim.Env → aeneas_controller_shim.Address → aeneas_controller_shim.Vec types.PoolSeizeEntry → Result Unit
opaque account_store.cleanup_account_if_empty : aeneas_controller_shim.Env → types.Account → Std.U64 → Result Unit
open Classical in
/-- Production `account::update_or_remove_supply_position` removes a zero
scaled position and otherwise writes its raw fields into the in-memory map.
This is the explicit host interpretation of the opaque extraction boundary. -/
noncomputable def account_store.update_or_remove_supply_position
    (account : types.Account) (key : types.HubAssetKey)
    (position : types.AccountPosition) : Result types.Account := do
  if position.scaled_amount.val = 0 then
    ok { account with supply_positions :=
      (account.supply_positions : List (types.HubAssetKey ×
        types.AccountPositionRaw)).filter (fun entry => entry.1 ≠ key) }
  else
    let threshold ← lift (IScalar.hcast .U32 position.liquidation_threshold)
    let bonus ← lift (IScalar.hcast .U32 position.liquidation_bonus)
    let ltv ← lift (IScalar.hcast .U32 position.loan_to_value)
    let fees ← lift (IScalar.hcast .U32 position.liquidation_fees)
    let raw : types.AccountPositionRaw := {
      scaled_amount := position.scaled_amount,
      liquidation_threshold := threshold,
      liquidation_bonus := bonus,
      loan_to_value := ltv,
      liquidation_fees := fees }
    let positions ← aeneas_controller_shim.Map.set account.supply_positions
      key raw
    ok { account with supply_positions := positions }
opaque positions.liquidation.bad_debt.execute_bad_debt_cleanup : aeneas_controller_shim.Env → context.Context → Std.U64 → types.Account → risk.totals.AccountRiskTotals → Result context.Context
opaque positions.liquidation.math.repays_every_debt_leg : aeneas_controller_shim.Env → types.Account → aeneas_controller_shim.Vec types.RepayEntry → context.Context → Result (Bool × context.Context)
