-- Hand-written: external functions for `EntrypointsAeneas` (zero custom axioms; bridged to `SdkModels`).
module
public import SorobanLeanAeneas.CoreModels
public import SorobanLeanAeneas.SdkModels
public import Aeneas
public import EntrypointsAeneas.Types
public import PoolAeneas.FunsExternal
@[expose] public section
open Aeneas Aeneas.Std Result ControlFlow Error
open SorobanLeanAeneas
open entrypoints_aeneas
set_option linter.dupNamespace false
set_option linter.hashCommand false
set_option linter.unusedVariables false
set_option linter.style.whitespace false
set_option linter.style.setOption false
set_option linter.style.longLine false
set_option linter.internalConstructors false
set_option maxHeartbeats 1000000
set_option maxRecDepth 2048

def aeneas_entrypoints_shim.Env.Insts.CoreCloneClone.clone
    (e : aeneas_entrypoints_shim.Env) : Result aeneas_entrypoints_shim.Env := ok e
def entrypoints_aeneas.core.num.nonzero.NonZero.new
    (_ : entrypoints_aeneas.core.num.nonzero.ZeroablePrimitive Std.U64
      core.num.niche_types.NonZeroU64Inner) (x : Std.U64) :
    Result (Option (core.num.nonzero.NonZero Std.U64 core.num.niche_types.NonZeroU64Inner)) :=
  ok (if x.val = 0 then none else some x)
def entrypoints_aeneas.core.num.nonzero.NonZero.get
    (_ : entrypoints_aeneas.core.num.nonzero.ZeroablePrimitive Std.U64
      core.num.niche_types.NonZeroU64Inner)
    (x : core.num.nonzero.NonZero Std.U64 core.num.niche_types.NonZeroU64Inner) : Result Std.U64 :=
  ok x

/-! ## 1. Soroban Host: I256 (bridged to `SorobanLeanAeneas.SdkModels.I256`) -/

namespace aeneas_entrypoints_shim.I256
abbrev MIN : Int := SdkModels.I256.MIN
abbrev MAX : Int := SdkModels.I256.MAX
abbrev checked : Int → Result aeneas_entrypoints_shim.I256 := SdkModels.I256.checked
abbrev from_i128 : aeneas_entrypoints_shim.Env → Std.I128 → Result aeneas_entrypoints_shim.I256 := SdkModels.I256.from_i128
abbrev to_i128 : aeneas_entrypoints_shim.I256 → Result (Option Std.I128) := SdkModels.I256.to_i128
abbrev add : aeneas_entrypoints_shim.I256 → aeneas_entrypoints_shim.I256 → Result aeneas_entrypoints_shim.I256 := SdkModels.I256.add
abbrev sub : aeneas_entrypoints_shim.I256 → aeneas_entrypoints_shim.I256 → Result aeneas_entrypoints_shim.I256 := SdkModels.I256.sub
abbrev mul : aeneas_entrypoints_shim.I256 → aeneas_entrypoints_shim.I256 → Result aeneas_entrypoints_shim.I256 := SdkModels.I256.mul
abbrev div : aeneas_entrypoints_shim.I256 → aeneas_entrypoints_shim.I256 → Result aeneas_entrypoints_shim.I256 := SdkModels.I256.div
abbrev rem_euclid : aeneas_entrypoints_shim.I256 → aeneas_entrypoints_shim.I256 → Result aeneas_entrypoints_shim.I256 := SdkModels.I256.rem_euclid
abbrev Insts.CoreCmpPartialEqI256.eq : aeneas_entrypoints_shim.I256 → aeneas_entrypoints_shim.I256 → Result Bool := SdkModels.I256.eq
abbrev Insts.CoreCmpPartialOrdI256.partial_cmp : aeneas_entrypoints_shim.I256 → aeneas_entrypoints_shim.I256 → Result (Option Ordering) := SdkModels.I256.partial_cmp
end aeneas_entrypoints_shim.I256

/-! ## 2. Soroban SDK: Address, Bytes, Symbol, IntoVal, Vec, Map -/

def aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone (a : aeneas_entrypoints_shim.Address) : Result aeneas_entrypoints_shim.Address := ok a
def aeneas_entrypoints_shim.Address.Insts.CoreCmpPartialEqAddress.eq (a b : aeneas_entrypoints_shim.Address) : Result Bool := ok (decide (a = b))
opaque aeneas_entrypoints_shim.Address.require_auth : aeneas_entrypoints_shim.Address → Result Unit := fun _ => ok ()
opaque hostAddressExecutable : aeneas_entrypoints_shim.Address → Result (Option aeneas_entrypoints_shim.Executable) := fun _ => ok none
def aeneas_entrypoints_shim.Address.executable (a : aeneas_entrypoints_shim.Address) : Result (Option aeneas_entrypoints_shim.Executable) := hostAddressExecutable a

def aeneas_entrypoints_shim.Executable.Insts.CoreCmpPartialEqExecutable.eq (a b : aeneas_entrypoints_shim.Executable) : Result Bool :=
  match a, b with
  | .Wasm x, .Wasm y => ok (decide (x = y))
  | .StellarAsset, .StellarAsset | .Account, .Account => ok true
  | _, _ => ok false

abbrev aeneas_entrypoints_shim.Bytes.is_empty : aeneas_entrypoints_shim.Bytes → Result Bool := SdkModels.Bytes.is_empty
def aeneas_entrypoints_shim.Symbol.new (_ : aeneas_entrypoints_shim.Env) (s : Str) : Result aeneas_entrypoints_shim.Symbol := ok s
def TupleABCDE2F.Insts.Aeneas_entrypoints_shimIntoValEnvVecVal.into_val {A B C D E2 F : Type _} (_ : A × B × C × D × E2 × F) (_ : aeneas_entrypoints_shim.Env) : Result (aeneas_entrypoints_shim.Vec aeneas_entrypoints_shim.Val) := ok []

abbrev aeneas_entrypoints_shim.Vec.new (T : Type _) : aeneas_entrypoints_shim.Env → Result (aeneas_entrypoints_shim.Vec T) := SdkModels.Vec.new T
abbrev aeneas_entrypoints_shim.Vec.is_empty {T : Type _} : aeneas_entrypoints_shim.Vec T → Result Bool := SdkModels.Vec.is_empty
abbrev aeneas_entrypoints_shim.Vec.len {T : Type _} : aeneas_entrypoints_shim.Vec T → Result Std.U32 := SdkModels.Vec.len
def aeneas_entrypoints_shim.Vec.get_unchecked {T : Type _} (v : aeneas_entrypoints_shim.Vec T) (i : Std.U32) : Result T :=
  match (v : List T)[i.val]? with | some x => ok x | none => fail .panic
abbrev aeneas_entrypoints_shim.Vec.push_back {T : Type _} : aeneas_entrypoints_shim.Vec T → T → Result (aeneas_entrypoints_shim.Vec T) := SdkModels.Vec.push_back
abbrev aeneas_entrypoints_shim.Vec.iter {T : Type _} : aeneas_entrypoints_shim.Vec T → Result (aeneas_entrypoints_shim.VecIter T) := SdkModels.Vec.iter
abbrev aeneas_entrypoints_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next {T : Type _} : aeneas_entrypoints_shim.VecIter T → Result (Option T × aeneas_entrypoints_shim.VecIter T) := SdkModels.Vec.iter_next
abbrev aeneas_entrypoints_shim.Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter {T : Type _} : aeneas_entrypoints_shim.Vec T → Result (aeneas_entrypoints_shim.VecIter T) := SdkModels.Vec.iter
abbrev Shared0Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter {T : Type _} : aeneas_entrypoints_shim.Vec T → Result (aeneas_entrypoints_shim.VecIter T) := SdkModels.Vec.iter

abbrev aeneas_entrypoints_shim.Map.new (K V : Type _) : aeneas_entrypoints_shim.Env → Result (aeneas_entrypoints_shim.Map K V) := SdkModels.Map.new K V
noncomputable abbrev aeneas_entrypoints_shim.Map.get {K V : Type _} : aeneas_entrypoints_shim.Map K V → K → Result (Option V) := SdkModels.Map.get
noncomputable abbrev mapSetAux {K V : Type _} : K → V → List (K × V) → List (K × V) := SdkModels.Map.setAux
noncomputable abbrev aeneas_entrypoints_shim.Map.set {K V : Type _} : aeneas_entrypoints_shim.Map K V → K → V → Result (aeneas_entrypoints_shim.Map K V) := SdkModels.Map.set
noncomputable abbrev aeneas_entrypoints_shim.Map.remove {K V : Type _} : aeneas_entrypoints_shim.Map K V → K → Result (Option Unit × aeneas_entrypoints_shim.Map K V) := SdkModels.Map.remove
abbrev aeneas_entrypoints_shim.Map.is_empty {K V : Type _} : aeneas_entrypoints_shim.Map K V → Result Bool := SdkModels.Map.is_empty
noncomputable abbrev aeneas_entrypoints_shim.Map.contains_key {K V : Type _} : aeneas_entrypoints_shim.Map K V → K → Result Bool := SdkModels.Map.contains_key
abbrev aeneas_entrypoints_shim.Map.keys {K V : Type _} : aeneas_entrypoints_shim.Map K V → Result (aeneas_entrypoints_shim.Vec K) := SdkModels.Map.keys

/-! ## 3. Soroban Host: Env, Storage, Token Client -/

opaque hostCurrentContractAddress : Result aeneas_entrypoints_shim.Address := ok 0
def aeneas_entrypoints_shim.Env.current_contract_address (_ : aeneas_entrypoints_shim.Env) : Result aeneas_entrypoints_shim.Address := hostCurrentContractAddress
opaque aeneas_entrypoints_shim.Env.invoke_contract (T : Type _) : aeneas_entrypoints_shim.Env → aeneas_entrypoints_shim.Address → aeneas_entrypoints_shim.Symbol → aeneas_entrypoints_shim.Vec aeneas_entrypoints_shim.Val → Result T := fun _ _ _ _ => fail .panic
def common.token.authorize_transfer_as_current (_ : aeneas_entrypoints_shim.Env) (_ _ _ : aeneas_entrypoints_shim.Address) (_ : Std.I128) : Result Unit := ok ()

def aeneas_entrypoints_shim.Env.storage (_ : aeneas_entrypoints_shim.Env) : Result aeneas_entrypoints_shim.Storage := ok ()
def aeneas_entrypoints_shim.Storage.instance (_ : aeneas_entrypoints_shim.Storage) : Result aeneas_entrypoints_shim.Instance := ok ()
def aeneas_entrypoints_shim.Storage.persistent (_ : aeneas_entrypoints_shim.Storage) : Result aeneas_entrypoints_shim.Persistent := ok ()

opaque hostInstanceGet {K : Type _} (V : Type _) : K → Result (Option V) := fun _ => ok none
def aeneas_entrypoints_shim.Instance.get {K : Type _} (V : Type _) (_ : aeneas_entrypoints_shim.Instance) (k : K) : Result (Option V) := hostInstanceGet V k
def aeneas_entrypoints_shim.Instance.set {K V : Type _} (_ : aeneas_entrypoints_shim.Instance) (_ : K) (_ : V) : Result Unit := ok ()
def aeneas_entrypoints_shim.Instance.extend_ttl (_ : aeneas_entrypoints_shim.Instance) (_ _ : Std.U32) : Result Unit := ok ()

opaque hostPersistentHas {K : Type _} : K → Result Bool := fun _ => ok false
def aeneas_entrypoints_shim.Persistent.has {K : Type _} (_ : aeneas_entrypoints_shim.Persistent) (k : K) : Result Bool := hostPersistentHas k
opaque hostPersistentGet {K : Type _} (V : Type _) : K → Result (Option V) := fun _ => ok none
def aeneas_entrypoints_shim.Persistent.get {K : Type _} (V : Type _) (_ : aeneas_entrypoints_shim.Persistent) (k : K) : Result (Option V) := hostPersistentGet V k
def aeneas_entrypoints_shim.Persistent.set {K V : Type _} (_ : aeneas_entrypoints_shim.Persistent) (_ : K) (_ : V) : Result Unit := ok ()
def aeneas_entrypoints_shim.Persistent.remove {K : Type _} (_ : aeneas_entrypoints_shim.Persistent) (_ : K) : Result Unit := ok ()
def aeneas_entrypoints_shim.Persistent.extend_ttl {K : Type _} (_ : aeneas_entrypoints_shim.Persistent) (_ : K) (_ _ : Std.U32) : Result Unit := ok ()

def aeneas_entrypoints_shim.token.Client.new (_ : aeneas_entrypoints_shim.Env) (tokenAddr : aeneas_entrypoints_shim.Address) : Result aeneas_entrypoints_shim.token.Client := ok tokenAddr
opaque hostTokenBalance : aeneas_entrypoints_shim.Address → aeneas_entrypoints_shim.Address → Result Std.I128 := fun _ _ => fail .panic
def aeneas_entrypoints_shim.token.Client.balance (tok : aeneas_entrypoints_shim.token.Client) (holder : aeneas_entrypoints_shim.Address) : Result Std.I128 := hostTokenBalance tok holder
opaque hostTokenAllowance : aeneas_entrypoints_shim.Address → aeneas_entrypoints_shim.Address → aeneas_entrypoints_shim.Address → Result Std.I128 := fun _ _ _ => fail .panic
def aeneas_entrypoints_shim.token.Client.allowance (tok : aeneas_entrypoints_shim.token.Client) (owner spender : aeneas_entrypoints_shim.Address) : Result Std.I128 := hostTokenAllowance tok owner spender
opaque aeneas_entrypoints_shim.token.Client.transfer : aeneas_entrypoints_shim.token.Client → aeneas_entrypoints_shim.Address → aeneas_entrypoints_shim.Address → Std.I128 → Result Unit := fun _ _ _ _ => ok ()
opaque aeneas_entrypoints_shim.token.Client.transfer_from : aeneas_entrypoints_shim.token.Client → aeneas_entrypoints_shim.Address → aeneas_entrypoints_shim.Address → aeneas_entrypoints_shim.Address → Std.I128 → Result Unit := fun _ _ _ _ _ => ok ()
def aeneas_entrypoints_shim.token.StellarAssetClient.new (_ : aeneas_entrypoints_shim.Env) (tokenAddr : aeneas_entrypoints_shim.Address) : Result aeneas_entrypoints_shim.token.StellarAssetClient := ok tokenAddr
def aeneas_entrypoints_shim.token.StellarAssetClient.try_trust (_ : aeneas_entrypoints_shim.token.StellarAssetClient) (_ : aeneas_entrypoints_shim.Address) :
    Result (core.result.Result (core.result.Result Unit aeneas_entrypoints_shim.Error) (core.result.Result aeneas_entrypoints_shim.Error aeneas_entrypoints_shim.Error)) :=
  ok (.Ok (.Ok ()))

/-! ## 4. Cross-Contract Interfaces & Opaque Contract Effects -/

opaque hostControllerTryAccountExists : controller_interface.ControllerClient → Std.U64 →
    Result (core.result.Result (core.result.Result Bool aeneas_entrypoints_shim.Error) (core.result.Result aeneas_entrypoints_shim.Error aeneas_entrypoints_shim.Error)) :=
  fun _ _ => fail .panic
def controller_interface.ControllerClient.try_account_exists (c : controller_interface.ControllerClient) (id : Std.U64) :
    Result (core.result.Result (core.result.Result Bool aeneas_entrypoints_shim.Error) (core.result.Result aeneas_entrypoints_shim.Error aeneas_entrypoints_shim.Error)) :=
  hostControllerTryAccountExists c id
def swap_aggregator_interface.SwapAggregatorClient.new (_ : aeneas_entrypoints_shim.Env) (addr : aeneas_entrypoints_shim.Address) : Result swap_aggregator_interface.SwapAggregatorClient := ok addr
opaque swap_aggregator_interface.SwapAggregatorClient.execute_strategy : swap_aggregator_interface.SwapAggregatorClient → aeneas_entrypoints_shim.Address → Std.I128 → aeneas_entrypoints_shim.Bytes → Result Std.I128 := fun _ _ _ _ => fail .panic

def ctrl_strat_aeneas.storage.set_flash_loan_ongoing (_ : aeneas_entrypoints_shim.Env) (_ : Bool) : Result Unit := ok ()
opaque ctrl_strat_aeneas.storage.renew_user_account : aeneas_entrypoints_shim.Env → Std.U64 → Result Unit := fun _ _ => ok ()
opaque ctrl_strat_aeneas.account.cleanup_account_if_empty : aeneas_entrypoints_shim.Env → common.types.controller.Account → Std.U64 → Result Unit := fun _ _ _ => ok ()
opaque ctrlFlashLoanOngoing : Result Bool := ok false
def ctrl_strat_aeneas.storage.is_flash_loan_ongoing (_ : aeneas_entrypoints_shim.Env) : Result Bool := ctrlFlashLoanOngoing
opaque ctrl_strat_aeneas.context.Context.cached_pool_address : ctrl_strat_aeneas.context.Context → Result (aeneas_entrypoints_shim.Address × ctrl_strat_aeneas.context.Context) := fun ctx => ok (0, ctx)
def ctrl_strat_aeneas.context.Context.new (_ : aeneas_entrypoints_shim.Env) : Result ctrl_strat_aeneas.context.Context := ok ()
def ctrl_strat_aeneas.context.Context.env (_ : ctrl_strat_aeneas.context.Context) : Result aeneas_entrypoints_shim.Env := ok ()
def ctrl_strat_aeneas.context.Context.fetch_prices (ctx : ctrl_strat_aeneas.context.Context) (_ : aeneas_entrypoints_shim.Vec aeneas_entrypoints_shim.Address) : Result ctrl_strat_aeneas.context.Context := ok ctx
opaque ctrl_strat_aeneas.context.Context.persist_spoke_usage : ctrl_strat_aeneas.context.Context → Result ctrl_strat_aeneas.context.Context := fun ctx => ok ctx
opaque ctrl_strat_aeneas.context.Context.emit_position_batch : ctrl_strat_aeneas.context.Context → Std.U64 → common.types.controller.Account → Result ctrl_strat_aeneas.context.Context := fun ctx _ _ => ok ctx
opaque ctrl_strat_aeneas.config.require_hub_active : aeneas_entrypoints_shim.Env → Std.U32 → Result Unit := fun _ _ => ok ()
opaque ctrl_strat_aeneas.external.pool.pool_flash_loan_call : aeneas_entrypoints_shim.Env → aeneas_entrypoints_shim.Address → common.types.pool.HubAssetKey → aeneas_entrypoints_shim.Address → aeneas_entrypoints_shim.Address → Std.I128 → aeneas_entrypoints_shim.Bytes → Result Std.I128 := fun _ _ _ _ _ _ _ => fail .panic
opaque ctrl_strat_aeneas.external.pool.pool_withdraw_call : aeneas_entrypoints_shim.Env → aeneas_entrypoints_shim.Address → aeneas_entrypoints_shim.Address → Bool → aeneas_entrypoints_shim.Vec common.types.pool.PoolWithdrawEntry → Result (aeneas_entrypoints_shim.Vec common.types.pool.PoolPositionMutation) := fun _ _ _ _ _ => fail .panic
opaque ctrl_strat_aeneas.external.pool.pool_net_settle_call : aeneas_entrypoints_shim.Env → aeneas_entrypoints_shim.Address → common.types.pool.PoolNetSettleEntry → Result common.types.pool.PoolNetSettleResult := fun _ _ _ => fail .panic
opaque ctrl_strat_aeneas.account.require_owner_or_delegate : aeneas_entrypoints_shim.Env → Std.U64 → aeneas_entrypoints_shim.Address → aeneas_entrypoints_shim.Address → Result Unit := fun _ _ _ _ => ok ()
opaque ctrl_strat_aeneas.positions.supply.process_deposit : aeneas_entrypoints_shim.Env → aeneas_entrypoints_shim.Address → common.types.controller.Account → aeneas_entrypoints_shim.Vec (common.types.pool.HubAssetKey × Std.I128) → ctrl_strat_aeneas.context.Context → Result (common.types.controller.Account × ctrl_strat_aeneas.context.Context) := fun _ _ _ _ _ => fail .panic
opaque ctrl_strat_aeneas.positions.enforce_post_pool_solvency : aeneas_entrypoints_shim.Env → ctrl_strat_aeneas.context.Context → common.types.controller.Account → Result (Bool × ctrl_strat_aeneas.context.Context × common.types.controller.Account) := fun _ _ _ => fail .panic
def ctrl_strat_aeneas.risk.account_price_assets (_ : aeneas_entrypoints_shim.Env) (_ : common.types.controller.Account) (extra : aeneas_entrypoints_shim.Vec aeneas_entrypoints_shim.Address) : Result (aeneas_entrypoints_shim.Vec aeneas_entrypoints_shim.Address) := ok extra
opaque ctrl_strat_aeneas.storage.get_swap_aggregator : aeneas_entrypoints_shim.Env → Result aeneas_entrypoints_shim.Address := fun _ => ok 0
opaque ctrl_strat_aeneas.storage.get_account : aeneas_entrypoints_shim.Env → Std.U64 → Result common.types.controller.Account := fun _ _ => fail .panic
opaque ctrl_strat_aeneas.positions.require_can_supply : aeneas_entrypoints_shim.Env → ctrl_strat_aeneas.context.Context → Std.U32 → common.types.pool.HubAssetKey → Result ctrl_strat_aeneas.context.Context := fun _ ctx _ _ => ok ctx
opaque ctrl_strat_aeneas.positions.borrow_into_controller : aeneas_entrypoints_shim.Env → common.types.controller.Account → common.types.pool.HubAssetKey → Std.I128 → Bool → ctrl_strat_aeneas.events.PositionAction → ctrl_strat_aeneas.context.Context → Result (Std.I128 × common.types.controller.Account × ctrl_strat_aeneas.context.Context) := fun _ _ _ _ _ _ _ => fail .panic
opaque ctrl_strat_aeneas.positions.repay_prefunded_position : aeneas_entrypoints_shim.Env → common.types.controller.Account → aeneas_entrypoints_shim.Address → ctrl_strat_aeneas.events.PositionAction → ctrl_strat_aeneas.positions.RepaymentRequest → ctrl_strat_aeneas.context.Context → Result (common.types.pool.PoolPositionMutation × common.types.controller.Account × ctrl_strat_aeneas.context.Context) := fun _ _ _ _ _ _ => fail .panic
opaque ctrl_strat_aeneas.positions.execute_withdrawal : aeneas_entrypoints_shim.Env → common.types.controller.Account → aeneas_entrypoints_shim.Address → ctrl_strat_aeneas.events.PositionAction → ctrl_strat_aeneas.positions.WithdrawalRequest → ctrl_strat_aeneas.context.Context → Result (common.types.pool.PoolPositionMutation × common.types.controller.Account × ctrl_strat_aeneas.context.Context) := fun _ _ _ _ _ _ => fail .panic
opaque ctrl_strat_aeneas.positions.merge_debt_leg : aeneas_entrypoints_shim.Env → common.types.controller.Account → ctrl_strat_aeneas.events.PositionAction → common.types.pool.HubAssetKey → ctrl_strat_aeneas.positions.LegDirection → ctrl_strat_aeneas.positions.LegOutcome → ctrl_strat_aeneas.context.Context → Result (common.types.controller.Account × ctrl_strat_aeneas.context.Context) := fun _ _ _ _ _ _ _ => fail .panic
opaque ctrl_strat_aeneas.positions.merge_withdraw_leg : aeneas_entrypoints_shim.Env → common.types.controller.Account → ctrl_strat_aeneas.events.PositionAction → common.types.pool.HubAssetKey → ctrl_strat_aeneas.positions.WithdrawKind → ctrl_strat_aeneas.positions.LegOutcome → ctrl_strat_aeneas.context.Context → Result (common.types.controller.Account × ctrl_strat_aeneas.context.Context) := fun _ _ _ _ _ _ _ => fail .panic
opaque ctrl_strat_aeneas.positions.enforce_spoke_asset_flags : aeneas_entrypoints_shim.Env → ctrl_strat_aeneas.context.Context → Std.U32 → common.types.pool.HubAssetKey → ctrl_strat_aeneas.positions.FreezePolicy → Result ctrl_strat_aeneas.context.Context := fun _ ctx _ _ _ => ok ctx
opaque ctrl_strat_aeneas.strategies.legs.withdraw_collateral_to_controller : aeneas_entrypoints_shim.Env → common.types.controller.Account → ctrl_strat_aeneas.context.Context → ctrl_strat_aeneas.strategies.legs.StrategyWithdraw → Result (Std.I128 × common.types.controller.Account × ctrl_strat_aeneas.context.Context) := fun _ _ _ _ => fail .panic

opaque pool_ops_aeneas.ops.synced_market : aeneas_entrypoints_shim.Env → common.types.pool.HubAssetKey → Result pool_ops_aeneas.market_cache.Cache := fun _ _ => fail .panic
opaque pool_ops_aeneas.time.now_ms : aeneas_entrypoints_shim.Env → Result Std.U64 := fun _ => fail .panic
opaque pool_ops_aeneas.storage.read_params :
    aeneas_entrypoints_shim.Env → common.types.pool.HubAssetKey →
    Result common.types.pool.MarketParamsRaw := fun _ _ => fail .panic
opaque pool_ops_aeneas.storage.market_exists : aeneas_entrypoints_shim.Env → common.types.pool.HubAssetKey → Result Bool := fun _ _ => ok false
opaque pool_ops_aeneas.storage.write_rate_model : aeneas_entrypoints_shim.Env → common.types.pool.HubAssetKey → common.types.pool.InterestRateModel → Result common.types.pool.MarketParamsRaw := fun _ _ _ => fail .panic
def pool_ops_aeneas.storage.renew_market (_ : aeneas_entrypoints_shim.Env) (_ : common.types.pool.HubAssetKey) : Result Unit := ok ()
def pool_ops_aeneas.storage.write_params (_ : aeneas_entrypoints_shim.Env) (_ : common.types.pool.HubAssetKey) (_ : common.types.pool.MarketParamsRaw) : Result Unit := ok ()
def pool_ops_aeneas.events.emit_market_state (_ : aeneas_entrypoints_shim.Env) (_ : common.types.pool.MarketStateSnapshot) : Result Unit := ok ()
def pool_ops_aeneas.events.emit_market_value_ceiling
    (_ : aeneas_entrypoints_shim.Env) (_ : common.types.pool.HubAssetKey) : Result Unit := ok ()
def pool_ops_aeneas.events.emit_market_params (_ : aeneas_entrypoints_shim.Env) (_ : Std.U32) (_ : aeneas_entrypoints_shim.Address) (_ : common.types.pool.MarketParamsRaw) : Result Unit := ok ()
