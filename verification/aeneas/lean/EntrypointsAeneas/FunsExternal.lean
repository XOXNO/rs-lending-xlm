-- Hand-written: external functions left abstract by Aeneas for `EntrypointsAeneas`.
-- Zero custom axioms: every host/storage/token read is a Lean `opaque` with a
-- default inhabitant (`fail .panic` / `ok none` / `ok ()`), so theorems hold
-- universally over every possible return value. `I256` arithmetic is exact
-- 256-bit signed arithmetic bridged bit-for-bit to `SorobanLeanAeneas.HostBridge.I256`.
module
public import SorobanLeanAeneas.CoreModels
public import Aeneas
public import EntrypointsAeneas.Types
@[expose] public section
open Aeneas Aeneas.Std Result ControlFlow Error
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

/-! ## 1. Soroban Host: I256 (bridged to `SorobanLeanAeneas.HostBridge.I256`) -/

namespace aeneas_entrypoints_shim.I256

def MIN : Int := -2^255
def MAX : Int := 2^255 - 1

def checked (v : Int) : Result aeneas_entrypoints_shim.I256 :=
  if MIN ≤ v ∧ v ≤ MAX then ok v else fail .integerOverflow

def from_i128 (_ : aeneas_entrypoints_shim.Env) (i : Std.I128) :
    Result aeneas_entrypoints_shim.I256 :=
  ok (i.val : Int)

def to_i128 (v : aeneas_entrypoints_shim.I256) : Result (Option Std.I128) :=
  ok (IScalar.tryMkOpt .I128 v)

def add (a b : aeneas_entrypoints_shim.I256) : Result aeneas_entrypoints_shim.I256 :=
  checked ((a : Int) + b)

def sub (a b : aeneas_entrypoints_shim.I256) : Result aeneas_entrypoints_shim.I256 :=
  checked ((a : Int) - b)

def mul (a b : aeneas_entrypoints_shim.I256) : Result aeneas_entrypoints_shim.I256 :=
  checked ((a : Int) * b)

def div (a b : aeneas_entrypoints_shim.I256) : Result aeneas_entrypoints_shim.I256 :=
  if (b : Int) = 0 then fail .divisionByZero else checked (Int.tdiv a b)

def rem_euclid (a b : aeneas_entrypoints_shim.I256) : Result aeneas_entrypoints_shim.I256 :=
  if (b : Int) = 0 then fail .divisionByZero
  else if (a : Int) = MIN ∧ (b : Int) = -1 then fail .integerOverflow
  else ok (Int.emod a b)

def Insts.CoreCmpPartialEqI256.eq (a b : aeneas_entrypoints_shim.I256) : Result Bool :=
  ok (decide ((a : Int) = b))

def Insts.CoreCmpPartialOrdI256.partial_cmp (a b : aeneas_entrypoints_shim.I256) :
    Result (Option Ordering) :=
  ok (some (compare (a : Int) b))

end aeneas_entrypoints_shim.I256

/-! ## 2. Soroban SDK: Address, Bytes, Symbol, IntoVal -/

def aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone
    (a : aeneas_entrypoints_shim.Address) : Result aeneas_entrypoints_shim.Address :=
  ok a

def aeneas_entrypoints_shim.Address.Insts.CoreCmpPartialEqAddress.eq
    (a b : aeneas_entrypoints_shim.Address) : Result Bool :=
  ok (decide (a = b))

opaque aeneas_entrypoints_shim.Address.require_auth :
    aeneas_entrypoints_shim.Address → Result Unit :=
  fun _ => ok ()

opaque hostAddressExecutable :
    aeneas_entrypoints_shim.Address → Result (Option aeneas_entrypoints_shim.Executable) :=
  fun _ => ok none

def aeneas_entrypoints_shim.Address.executable
    (a : aeneas_entrypoints_shim.Address) :
    Result (Option aeneas_entrypoints_shim.Executable) :=
  hostAddressExecutable a

def aeneas_entrypoints_shim.Executable.Insts.CoreCmpPartialEqExecutable.eq
    (a b : aeneas_entrypoints_shim.Executable) : Result Bool :=
  match a, b with
  | .Wasm x, .Wasm y => ok (decide (x = y))
  | .StellarAsset, .StellarAsset => ok true
  | .Account, .Account => ok true
  | _, _ => ok false

def aeneas_entrypoints_shim.Bytes.is_empty
    (b : aeneas_entrypoints_shim.Bytes) : Result Bool :=
  ok (b : List Std.U8).isEmpty

def aeneas_entrypoints_shim.Symbol.new
    (_ : aeneas_entrypoints_shim.Env) (s : Str) : Result aeneas_entrypoints_shim.Symbol :=
  ok s

def TupleABCDE2F.Insts.Aeneas_entrypoints_shimIntoValEnvVecVal.into_val
    {A B C D E2 F : Type _} (_ : A × B × C × D × E2 × F) (_ : aeneas_entrypoints_shim.Env) :
    Result (aeneas_entrypoints_shim.Vec aeneas_entrypoints_shim.Val) :=
  ok []

/-! ## 3. Soroban SDK: Vec and Map -/

def aeneas_entrypoints_shim.Vec.new (T : Type _) (_ : aeneas_entrypoints_shim.Env) :
    Result (aeneas_entrypoints_shim.Vec T) :=
  ok ([] : List T)

def aeneas_entrypoints_shim.Vec.is_empty {T : Type _} (v : aeneas_entrypoints_shim.Vec T) :
    Result Bool :=
  ok (v : List T).isEmpty

def aeneas_entrypoints_shim.Vec.len {T : Type _} (v : aeneas_entrypoints_shim.Vec T) :
    Result Std.U32 :=
  UScalar.tryMk .U32 (v : List T).length

def aeneas_entrypoints_shim.Vec.get_unchecked {T : Type _}
    (v : aeneas_entrypoints_shim.Vec T) (i : Std.U32) : Result T :=
  match (v : List T)[i.val]? with
  | some x => ok x
  | none => fail .panic

def aeneas_entrypoints_shim.Vec.push_back {T : Type _}
    (v : aeneas_entrypoints_shim.Vec T) (x : T) : Result (aeneas_entrypoints_shim.Vec T) :=
  ok ((v : List T) ++ [x])

def aeneas_entrypoints_shim.Vec.iter {T : Type _} (v : aeneas_entrypoints_shim.Vec T) :
    Result (aeneas_entrypoints_shim.VecIter T) :=
  ok v

def aeneas_entrypoints_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next
    {T : Type _} (it : aeneas_entrypoints_shim.VecIter T) :
    Result ((Option T) × (aeneas_entrypoints_shim.VecIter T)) :=
  match (it : List T) with
  | [] => ok (none, [])
  | x :: xs => ok (some x, xs)

def aeneas_entrypoints_shim.Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter
    {T : Type _} (v : aeneas_entrypoints_shim.Vec T) :
    Result (aeneas_entrypoints_shim.VecIter T) :=
  ok v

def Shared0Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter
    {T : Type _} (v : aeneas_entrypoints_shim.Vec T) :
    Result (aeneas_entrypoints_shim.VecIter T) :=
  ok v

def aeneas_entrypoints_shim.Map.new (K : Type _) (V : Type _)
    (_ : aeneas_entrypoints_shim.Env) : Result (aeneas_entrypoints_shim.Map K V) :=
  ok ([] : List (K × V))

open Classical in
noncomputable def aeneas_entrypoints_shim.Map.get {K V : Type _}
    (m : aeneas_entrypoints_shim.Map K V) (k : K) : Result (Option V) :=
  ok (((m : List (K × V)).find? (fun e => decide (e.1 = k))).map Prod.snd)

open Classical in
noncomputable def mapSetAux {K V : Type _} (k : K) (v : V) : List (K × V) → List (K × V)
  | [] => [(k, v)]
  | (k', v') :: rest =>
    if k' = k then (k, v) :: rest else (k', v') :: mapSetAux k v rest

noncomputable def aeneas_entrypoints_shim.Map.set {K V : Type _}
    (m : aeneas_entrypoints_shim.Map K V) (k : K) (v : V) :
    Result (aeneas_entrypoints_shim.Map K V) :=
  ok (mapSetAux k v m)

def aeneas_entrypoints_shim.Map.is_empty {K V : Type _}
    (m : aeneas_entrypoints_shim.Map K V) : Result Bool :=
  ok (m : List (K × V)).isEmpty

open Classical in
noncomputable def aeneas_entrypoints_shim.Map.contains_key {K V : Type _}
    (m : aeneas_entrypoints_shim.Map K V) (k : K) : Result Bool :=
  ok ((m : List (K × V)).any (fun e => decide (e.1 = k)))

def aeneas_entrypoints_shim.Map.keys {K V : Type _}
    (m : aeneas_entrypoints_shim.Map K V) : Result (aeneas_entrypoints_shim.Vec K) :=
  ok ((m : List (K × V)).map Prod.fst)

/-! ## 4. Soroban Host: Env, Storage, Token Client -/

opaque hostCurrentContractAddress : Result aeneas_entrypoints_shim.Address := ok 0

def aeneas_entrypoints_shim.Env.current_contract_address
    (_ : aeneas_entrypoints_shim.Env) : Result aeneas_entrypoints_shim.Address :=
  hostCurrentContractAddress

opaque aeneas_entrypoints_shim.Env.invoke_contract (T : Type _) :
    aeneas_entrypoints_shim.Env → aeneas_entrypoints_shim.Address →
    aeneas_entrypoints_shim.Symbol → aeneas_entrypoints_shim.Vec aeneas_entrypoints_shim.Val →
    Result T :=
  fun _ _ _ _ => fail .panic

def common.token.authorize_transfer_as_current
    (_ : aeneas_entrypoints_shim.Env)
    (_ _ _ : aeneas_entrypoints_shim.Address) (_ : Std.I128) :
    Result Unit :=
  ok ()

def aeneas_entrypoints_shim.Env.storage (_ : aeneas_entrypoints_shim.Env) :
    Result aeneas_entrypoints_shim.Storage :=
  ok ()

def aeneas_entrypoints_shim.Storage.instance (_ : aeneas_entrypoints_shim.Storage) :
    Result aeneas_entrypoints_shim.Instance :=
  ok ()

def aeneas_entrypoints_shim.Storage.persistent (_ : aeneas_entrypoints_shim.Storage) :
    Result aeneas_entrypoints_shim.Persistent :=
  ok ()

opaque hostInstanceGet {K : Type _} (V : Type _) : K → Result (Option V) :=
  fun _ => ok none

def aeneas_entrypoints_shim.Instance.get {K : Type _} (V : Type _)
    (_ : aeneas_entrypoints_shim.Instance) (k : K) : Result (Option V) :=
  hostInstanceGet V k

def aeneas_entrypoints_shim.Instance.set {K V : Type _}
    (_ : aeneas_entrypoints_shim.Instance) (_ : K) (_ : V) : Result Unit :=
  ok ()

def aeneas_entrypoints_shim.Instance.extend_ttl
    (_ : aeneas_entrypoints_shim.Instance) (_ _ : Std.U32) : Result Unit :=
  ok ()

opaque hostPersistentHas {K : Type _} : K → Result Bool := fun _ => ok false

def aeneas_entrypoints_shim.Persistent.has {K : Type _}
    (_ : aeneas_entrypoints_shim.Persistent) (k : K) : Result Bool :=
  hostPersistentHas k

opaque hostPersistentGet {K : Type _} (V : Type _) : K → Result (Option V) :=
  fun _ => ok none

def aeneas_entrypoints_shim.Persistent.get {K : Type _} (V : Type _)
    (_ : aeneas_entrypoints_shim.Persistent) (k : K) : Result (Option V) :=
  hostPersistentGet V k

def aeneas_entrypoints_shim.Persistent.set {K V : Type _}
    (_ : aeneas_entrypoints_shim.Persistent) (_ : K) (_ : V) : Result Unit :=
  ok ()

def aeneas_entrypoints_shim.Persistent.remove {K : Type _}
    (_ : aeneas_entrypoints_shim.Persistent) (_ : K) : Result Unit :=
  ok ()

def aeneas_entrypoints_shim.Persistent.extend_ttl {K : Type _}
    (_ : aeneas_entrypoints_shim.Persistent) (_ : K) (_ _ : Std.U32) : Result Unit :=
  ok ()

def aeneas_entrypoints_shim.token.Client.new
    (_ : aeneas_entrypoints_shim.Env) (tokenAddr : aeneas_entrypoints_shim.Address) :
    Result aeneas_entrypoints_shim.token.Client :=
  ok tokenAddr

opaque hostTokenBalance :
    aeneas_entrypoints_shim.Address → aeneas_entrypoints_shim.Address → Result Std.I128 :=
  fun _ _ => fail .panic

def aeneas_entrypoints_shim.token.Client.balance
    (tok : aeneas_entrypoints_shim.token.Client)
    (holder : aeneas_entrypoints_shim.Address) : Result Std.I128 :=
  hostTokenBalance tok holder

opaque hostTokenAllowance :
    aeneas_entrypoints_shim.Address → aeneas_entrypoints_shim.Address →
    aeneas_entrypoints_shim.Address → Result Std.I128 :=
  fun _ _ _ => fail .panic

def aeneas_entrypoints_shim.token.Client.allowance
    (tok : aeneas_entrypoints_shim.token.Client)
    (owner spender : aeneas_entrypoints_shim.Address) : Result Std.I128 :=
  hostTokenAllowance tok owner spender

opaque aeneas_entrypoints_shim.token.Client.transfer :
    aeneas_entrypoints_shim.token.Client → aeneas_entrypoints_shim.Address →
    aeneas_entrypoints_shim.Address → Std.I128 → Result Unit :=
  fun _ _ _ _ => ok ()

opaque aeneas_entrypoints_shim.token.Client.transfer_from :
    aeneas_entrypoints_shim.token.Client → aeneas_entrypoints_shim.Address →
    aeneas_entrypoints_shim.Address → aeneas_entrypoints_shim.Address →
    Std.I128 → Result Unit :=
  fun _ _ _ _ _ => ok ()

def aeneas_entrypoints_shim.token.StellarAssetClient.new
    (_ : aeneas_entrypoints_shim.Env) (tokenAddr : aeneas_entrypoints_shim.Address) :
    Result aeneas_entrypoints_shim.token.StellarAssetClient :=
  ok tokenAddr

def aeneas_entrypoints_shim.token.StellarAssetClient.try_trust
    (_ : aeneas_entrypoints_shim.token.StellarAssetClient)
    (_ : aeneas_entrypoints_shim.Address) :
    Result (core.result.Result
      (core.result.Result Unit aeneas_entrypoints_shim.Error)
      (core.result.Result aeneas_entrypoints_shim.Error aeneas_entrypoints_shim.Error)) :=
  ok (.Ok (.Ok ()))

/-! ## 5. Cross-Contract Interfaces & Opaque Contract Effects -/

opaque hostControllerTryAccountExists :
    controller_interface.ControllerClient → Std.U64 →
    Result (core.result.Result
      (core.result.Result Bool aeneas_entrypoints_shim.Error)
      (core.result.Result aeneas_entrypoints_shim.Error aeneas_entrypoints_shim.Error)) :=
  fun _ _ => fail .panic

def controller_interface.ControllerClient.try_account_exists
    (c : controller_interface.ControllerClient) (id : Std.U64) :
    Result (core.result.Result
      (core.result.Result Bool aeneas_entrypoints_shim.Error)
      (core.result.Result aeneas_entrypoints_shim.Error aeneas_entrypoints_shim.Error)) :=
  hostControllerTryAccountExists c id

def swap_aggregator_interface.SwapAggregatorClient.new
    (_env : aeneas_entrypoints_shim.Env) (addr : aeneas_entrypoints_shim.Address) :
    Result swap_aggregator_interface.SwapAggregatorClient :=
  ok addr

opaque swap_aggregator_interface.SwapAggregatorClient.execute_strategy :
    swap_aggregator_interface.SwapAggregatorClient →
    aeneas_entrypoints_shim.Address → Std.I128 →
    aeneas_entrypoints_shim.Bytes → Result Std.I128 :=
  fun _ _ _ _ => fail .panic

/-! ### Controller strategy opaque hooks -/

def ctrl_strat_aeneas.storage.set_flash_loan_ongoing
    (_ : aeneas_entrypoints_shim.Env) (_ : Bool) : Result Unit :=
  ok ()

opaque ctrlFlashLoanOngoing : Result Bool := ok false

def ctrl_strat_aeneas.storage.is_flash_loan_ongoing
    (_ : aeneas_entrypoints_shim.Env) : Result Bool :=
  ctrlFlashLoanOngoing

opaque ctrl_strat_aeneas.context.Context.cached_pool_address :
    ctrl_strat_aeneas.context.Context →
    Result (aeneas_entrypoints_shim.Address × ctrl_strat_aeneas.context.Context) :=
  fun ctx => ok (0, ctx)

def ctrl_strat_aeneas.context.Context.new (_ : aeneas_entrypoints_shim.Env) :
    Result ctrl_strat_aeneas.context.Context :=
  ok ()

def ctrl_strat_aeneas.context.Context.env (_ : ctrl_strat_aeneas.context.Context) :
    Result aeneas_entrypoints_shim.Env :=
  ok ()

def ctrl_strat_aeneas.context.Context.fetch_prices
    (ctx : ctrl_strat_aeneas.context.Context)
    (_ : aeneas_entrypoints_shim.Vec aeneas_entrypoints_shim.Address) :
    Result ctrl_strat_aeneas.context.Context :=
  ok ctx

opaque ctrl_strat_aeneas.config.require_hub_active :
    aeneas_entrypoints_shim.Env → Std.U32 → Result Unit :=
  fun _ _ => ok ()

opaque ctrl_strat_aeneas.external.pool.pool_flash_loan_call :
    aeneas_entrypoints_shim.Env → aeneas_entrypoints_shim.Address →
    common.types.pool.HubAssetKey → aeneas_entrypoints_shim.Address →
    aeneas_entrypoints_shim.Address → Std.I128 → aeneas_entrypoints_shim.Bytes → Result Std.I128 :=
  fun _ _ _ _ _ _ _ => fail .panic

opaque ctrl_strat_aeneas.external.pool.pool_withdraw_call :
    aeneas_entrypoints_shim.Env → aeneas_entrypoints_shim.Address →
    aeneas_entrypoints_shim.Address → Bool →
    aeneas_entrypoints_shim.Vec common.types.pool.PoolWithdrawEntry →
    Result (aeneas_entrypoints_shim.Vec common.types.pool.PoolPositionMutation) :=
  fun _ _ _ _ _ => fail .panic

opaque ctrl_strat_aeneas.external.pool.pool_net_settle_call :
    aeneas_entrypoints_shim.Env → aeneas_entrypoints_shim.Address →
    common.types.pool.PoolNetSettleEntry → Result common.types.pool.PoolNetSettleResult :=
  fun _ _ _ => fail .panic

opaque ctrl_strat_aeneas.account.require_owner_or_delegate :
    aeneas_entrypoints_shim.Env → Std.U64 → aeneas_entrypoints_shim.Address →
    aeneas_entrypoints_shim.Address → Result Unit :=
  fun _ _ _ _ => ok ()

opaque ctrl_strat_aeneas.positions.supply.process_deposit :
    aeneas_entrypoints_shim.Env → aeneas_entrypoints_shim.Address →
    common.types.controller.Account →
    aeneas_entrypoints_shim.Vec (common.types.pool.HubAssetKey × Std.I128) →
    ctrl_strat_aeneas.context.Context →
    Result (common.types.controller.Account × ctrl_strat_aeneas.context.Context) :=
  fun _ _ _ _ _ => fail .panic

def ctrl_strat_aeneas.positions.finalize_position_flow
    (_ : aeneas_entrypoints_shim.Env) (_ : Std.U64) (_ : common.types.controller.Account)
    (ctx : ctrl_strat_aeneas.context.Context) (_ : ctrl_strat_aeneas.positions.PositionSides)
    (_ : Bool) : Result ctrl_strat_aeneas.context.Context :=
  ok ctx

opaque ctrl_strat_aeneas.positions.enforce_post_pool_solvency :
    aeneas_entrypoints_shim.Env → ctrl_strat_aeneas.context.Context →
    common.types.controller.Account →
    Result (Bool × ctrl_strat_aeneas.context.Context × common.types.controller.Account) :=
  fun _ _ _ => fail .panic

def ctrl_strat_aeneas.risk.account_price_assets
    (_ : aeneas_entrypoints_shim.Env) (_ : common.types.controller.Account)
    (extra : aeneas_entrypoints_shim.Vec aeneas_entrypoints_shim.Address) :
    Result (aeneas_entrypoints_shim.Vec aeneas_entrypoints_shim.Address) :=
  ok extra

opaque ctrl_strat_aeneas.storage.get_swap_aggregator :
    aeneas_entrypoints_shim.Env → Result aeneas_entrypoints_shim.Address :=
  fun _ => ok 0

opaque ctrl_strat_aeneas.storage.get_account :
    aeneas_entrypoints_shim.Env → Std.U64 → Result common.types.controller.Account :=
  fun _ _ => fail .panic

opaque ctrl_strat_aeneas.positions.require_can_supply :
    aeneas_entrypoints_shim.Env → ctrl_strat_aeneas.context.Context →
    Std.U32 → common.types.pool.HubAssetKey → Result ctrl_strat_aeneas.context.Context :=
  fun _ ctx _ _ => ok ctx

opaque ctrl_strat_aeneas.positions.borrow_into_controller :
    aeneas_entrypoints_shim.Env → common.types.controller.Account →
    common.types.pool.HubAssetKey → Std.I128 → Bool →
    ctrl_strat_aeneas.events.PositionAction → ctrl_strat_aeneas.context.Context →
    Result (Std.I128 × common.types.controller.Account × ctrl_strat_aeneas.context.Context) :=
  fun _ _ _ _ _ _ _ => fail .panic

opaque ctrl_strat_aeneas.positions.repay_prefunded_position :
    aeneas_entrypoints_shim.Env → common.types.controller.Account →
    aeneas_entrypoints_shim.Address → ctrl_strat_aeneas.events.PositionAction →
    ctrl_strat_aeneas.positions.RepaymentRequest → ctrl_strat_aeneas.context.Context →
    Result (common.types.pool.PoolPositionMutation × common.types.controller.Account ×
      ctrl_strat_aeneas.context.Context) :=
  fun _ _ _ _ _ _ => fail .panic

opaque ctrl_strat_aeneas.positions.execute_withdrawal :
    aeneas_entrypoints_shim.Env → common.types.controller.Account →
    aeneas_entrypoints_shim.Address → ctrl_strat_aeneas.events.PositionAction →
    ctrl_strat_aeneas.positions.WithdrawalRequest → ctrl_strat_aeneas.context.Context →
    Result (common.types.pool.PoolPositionMutation × common.types.controller.Account ×
      ctrl_strat_aeneas.context.Context) :=
  fun _ _ _ _ _ _ => fail .panic

opaque ctrl_strat_aeneas.positions.merge_debt_leg :
    aeneas_entrypoints_shim.Env → common.types.controller.Account →
    ctrl_strat_aeneas.events.PositionAction → common.types.pool.HubAssetKey →
    ctrl_strat_aeneas.positions.LegDirection → ctrl_strat_aeneas.positions.LegOutcome →
    ctrl_strat_aeneas.context.Context →
    Result (common.types.controller.Account × ctrl_strat_aeneas.context.Context) :=
  fun _ _ _ _ _ _ _ => fail .panic

opaque ctrl_strat_aeneas.positions.merge_withdraw_leg :
    aeneas_entrypoints_shim.Env → common.types.controller.Account →
    ctrl_strat_aeneas.events.PositionAction → common.types.pool.HubAssetKey →
    ctrl_strat_aeneas.positions.WithdrawKind → ctrl_strat_aeneas.positions.LegOutcome →
    ctrl_strat_aeneas.context.Context →
    Result (common.types.controller.Account × ctrl_strat_aeneas.context.Context) :=
  fun _ _ _ _ _ _ _ => fail .panic

opaque ctrl_strat_aeneas.positions.enforce_spoke_asset_flags :
    aeneas_entrypoints_shim.Env → ctrl_strat_aeneas.context.Context →
    Std.U32 → common.types.pool.HubAssetKey → ctrl_strat_aeneas.positions.FreezePolicy →
    Result ctrl_strat_aeneas.context.Context :=
  fun _ ctx _ _ _ => ok ctx

opaque ctrl_strat_aeneas.strategies.legs.withdraw_collateral_to_controller :
    aeneas_entrypoints_shim.Env → common.types.controller.Account →
    ctrl_strat_aeneas.context.Context → ctrl_strat_aeneas.strategies.legs.StrategyWithdraw →
    Result (Std.I128 × common.types.controller.Account × ctrl_strat_aeneas.context.Context) :=
  fun _ _ _ _ => fail .panic

/-! ### Pool storage, time, events, and `synced_market` -/

opaque pool_ops_aeneas.ops.synced_market :
    aeneas_entrypoints_shim.Env → common.types.pool.HubAssetKey →
    Result pool_ops_aeneas.market_cache.Cache :=
  fun _ _ => fail .panic

opaque pool_ops_aeneas.time.now_ms :
    aeneas_entrypoints_shim.Env → Result Std.U64 :=
  fun _ => fail .panic

opaque pool_ops_aeneas.storage.market_exists :
    aeneas_entrypoints_shim.Env → common.types.pool.HubAssetKey → Result Bool :=
  fun _ _ => ok false

opaque pool_ops_aeneas.storage.write_rate_model :
    aeneas_entrypoints_shim.Env → common.types.pool.HubAssetKey →
    common.types.pool.InterestRateModel → Result common.types.pool.MarketParamsRaw :=
  fun _ _ _ => fail .panic

def pool_ops_aeneas.storage.renew_market
    (_ : aeneas_entrypoints_shim.Env) (_ : common.types.pool.HubAssetKey) : Result Unit :=
  ok ()

def pool_ops_aeneas.storage.write_state
    (_ : aeneas_entrypoints_shim.Env) (_ : common.types.pool.HubAssetKey)
    (_ : common.types.pool.PoolStateRaw) : Result Unit :=
  ok ()

def pool_ops_aeneas.storage.write_params
    (_ : aeneas_entrypoints_shim.Env) (_ : common.types.pool.HubAssetKey)
    (_ : common.types.pool.MarketParamsRaw) : Result Unit :=
  ok ()

def pool_ops_aeneas.events.emit_market_state
    (_ : aeneas_entrypoints_shim.Env) (_ : common.types.pool.MarketStateSnapshot) : Result Unit :=
  ok ()

def pool_ops_aeneas.events.emit_market_params
    (_ : aeneas_entrypoints_shim.Env) (_ : Std.U32) (_ : aeneas_entrypoints_shim.Address)
    (_ : common.types.pool.MarketParamsRaw) : Result Unit :=
  ok ()
