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

def entrypoints_soroban_sdk_aeneas_shim.Env.Insts.CoreCloneClone.clone
    (e : entrypoints_soroban_sdk_aeneas_shim.Env) : Result entrypoints_soroban_sdk_aeneas_shim.Env := ok e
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

namespace entrypoints_soroban_sdk_aeneas_shim.I256
abbrev MIN : Int := SdkModels.I256.MIN
abbrev MAX : Int := SdkModels.I256.MAX
abbrev checked : Int → Result entrypoints_soroban_sdk_aeneas_shim.I256 := SdkModels.I256.checked
abbrev from_i128 : entrypoints_soroban_sdk_aeneas_shim.Env → Std.I128 → Result entrypoints_soroban_sdk_aeneas_shim.I256 := SdkModels.I256.from_i128
abbrev to_i128 : entrypoints_soroban_sdk_aeneas_shim.I256 → Result (Option Std.I128) := SdkModels.I256.to_i128
abbrev add : entrypoints_soroban_sdk_aeneas_shim.I256 → entrypoints_soroban_sdk_aeneas_shim.I256 → Result entrypoints_soroban_sdk_aeneas_shim.I256 := SdkModels.I256.add
abbrev sub : entrypoints_soroban_sdk_aeneas_shim.I256 → entrypoints_soroban_sdk_aeneas_shim.I256 → Result entrypoints_soroban_sdk_aeneas_shim.I256 := SdkModels.I256.sub
abbrev mul : entrypoints_soroban_sdk_aeneas_shim.I256 → entrypoints_soroban_sdk_aeneas_shim.I256 → Result entrypoints_soroban_sdk_aeneas_shim.I256 := SdkModels.I256.mul
abbrev div : entrypoints_soroban_sdk_aeneas_shim.I256 → entrypoints_soroban_sdk_aeneas_shim.I256 → Result entrypoints_soroban_sdk_aeneas_shim.I256 := SdkModels.I256.div
abbrev rem_euclid : entrypoints_soroban_sdk_aeneas_shim.I256 → entrypoints_soroban_sdk_aeneas_shim.I256 → Result entrypoints_soroban_sdk_aeneas_shim.I256 := SdkModels.I256.rem_euclid
abbrev Insts.CoreCmpPartialEqI256.eq : entrypoints_soroban_sdk_aeneas_shim.I256 → entrypoints_soroban_sdk_aeneas_shim.I256 → Result Bool := SdkModels.I256.eq
abbrev Insts.CoreCmpPartialOrdI256.partial_cmp : entrypoints_soroban_sdk_aeneas_shim.I256 → entrypoints_soroban_sdk_aeneas_shim.I256 → Result (Option Ordering) := SdkModels.I256.partial_cmp
end entrypoints_soroban_sdk_aeneas_shim.I256

/-! ## 2. Soroban SDK: Address, Bytes, Symbol, IntoVal, Vec, Map -/

def entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone (a : entrypoints_soroban_sdk_aeneas_shim.Address) : Result entrypoints_soroban_sdk_aeneas_shim.Address := ok a
def entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCmpPartialEqAddress.eq (a b : entrypoints_soroban_sdk_aeneas_shim.Address) : Result Bool := ok (decide (a = b))
opaque entrypoints_soroban_sdk_aeneas_shim.Address.require_auth : entrypoints_soroban_sdk_aeneas_shim.Address → Result Unit := fun _ => ok ()
opaque hostAddressExecutable : entrypoints_soroban_sdk_aeneas_shim.Address → Result (Option entrypoints_soroban_sdk_aeneas_shim.Executable) := fun _ => ok none
def entrypoints_soroban_sdk_aeneas_shim.Address.executable (a : entrypoints_soroban_sdk_aeneas_shim.Address) : Result (Option entrypoints_soroban_sdk_aeneas_shim.Executable) := hostAddressExecutable a

def entrypoints_soroban_sdk_aeneas_shim.Executable.Insts.CoreCmpPartialEqExecutable.eq (a b : entrypoints_soroban_sdk_aeneas_shim.Executable) : Result Bool :=
  match a, b with
  | .Wasm x, .Wasm y => ok (decide (x = y))
  | .StellarAsset, .StellarAsset | .Account, .Account => ok true
  | _, _ => ok false

abbrev entrypoints_soroban_sdk_aeneas_shim.Bytes.is_empty : entrypoints_soroban_sdk_aeneas_shim.Bytes → Result Bool := SdkModels.Bytes.is_empty
def entrypoints_soroban_sdk_aeneas_shim.Symbol.new (_ : entrypoints_soroban_sdk_aeneas_shim.Env) (s : Str) : Result entrypoints_soroban_sdk_aeneas_shim.Symbol := ok s
def TupleT0T1T2T3T4T5.Insts.Entrypoints_soroban_sdk_aeneas_shimIntoValEnvVecVal.into_val {A B C D E2 F : Type _} (_ : A × B × C × D × E2 × F) (_ : entrypoints_soroban_sdk_aeneas_shim.Env) : Result (entrypoints_soroban_sdk_aeneas_shim.Vec entrypoints_soroban_sdk_aeneas_shim.Val) := ok []

abbrev entrypoints_soroban_sdk_aeneas_shim.Vec.new (T : Type _) : entrypoints_soroban_sdk_aeneas_shim.Env → Result (entrypoints_soroban_sdk_aeneas_shim.Vec T) := SdkModels.Vec.new T
abbrev entrypoints_soroban_sdk_aeneas_shim.Vec.is_empty {T : Type _} : entrypoints_soroban_sdk_aeneas_shim.Vec T → Result Bool := SdkModels.Vec.is_empty
abbrev entrypoints_soroban_sdk_aeneas_shim.Vec.len {T : Type _} : entrypoints_soroban_sdk_aeneas_shim.Vec T → Result Std.U32 := SdkModels.Vec.len
def entrypoints_soroban_sdk_aeneas_shim.Vec.get_unchecked {T : Type _} (v : entrypoints_soroban_sdk_aeneas_shim.Vec T) (i : Std.U32) : Result T :=
  match (v : List T)[i.val]? with | some x => ok x | none => fail .panic
abbrev entrypoints_soroban_sdk_aeneas_shim.Vec.push_back {T : Type _} : entrypoints_soroban_sdk_aeneas_shim.Vec T → T → Result (entrypoints_soroban_sdk_aeneas_shim.Vec T) := SdkModels.Vec.push_back
abbrev entrypoints_soroban_sdk_aeneas_shim.Vec.iter {T : Type _} : entrypoints_soroban_sdk_aeneas_shim.Vec T → Result (entrypoints_soroban_sdk_aeneas_shim.VecIter T) := SdkModels.Vec.iter
abbrev entrypoints_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next {T : Type _} : entrypoints_soroban_sdk_aeneas_shim.VecIter T → Result (Option T × entrypoints_soroban_sdk_aeneas_shim.VecIter T) := SdkModels.Vec.iter_next
abbrev entrypoints_soroban_sdk_aeneas_shim.Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter {T : Type _} : entrypoints_soroban_sdk_aeneas_shim.Vec T → Result (entrypoints_soroban_sdk_aeneas_shim.VecIter T) := SdkModels.Vec.iter
abbrev Shared0Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter {T : Type _} : entrypoints_soroban_sdk_aeneas_shim.Vec T → Result (entrypoints_soroban_sdk_aeneas_shim.VecIter T) := SdkModels.Vec.iter

abbrev entrypoints_soroban_sdk_aeneas_shim.Map.new (K V : Type _) : entrypoints_soroban_sdk_aeneas_shim.Env → Result (entrypoints_soroban_sdk_aeneas_shim.Map K V) := SdkModels.Map.new K V
noncomputable abbrev entrypoints_soroban_sdk_aeneas_shim.Map.get {K V : Type _} : entrypoints_soroban_sdk_aeneas_shim.Map K V → K → Result (Option V) := SdkModels.Map.get
noncomputable abbrev mapSetAux {K V : Type _} : K → V → List (K × V) → List (K × V) := SdkModels.Map.setAux
noncomputable abbrev entrypoints_soroban_sdk_aeneas_shim.Map.set {K V : Type _} : entrypoints_soroban_sdk_aeneas_shim.Map K V → K → V → Result (entrypoints_soroban_sdk_aeneas_shim.Map K V) := SdkModels.Map.set
noncomputable abbrev entrypoints_soroban_sdk_aeneas_shim.Map.remove {K V : Type _} : entrypoints_soroban_sdk_aeneas_shim.Map K V → K → Result (Option Unit × entrypoints_soroban_sdk_aeneas_shim.Map K V) := SdkModels.Map.remove
abbrev entrypoints_soroban_sdk_aeneas_shim.Map.is_empty {K V : Type _} : entrypoints_soroban_sdk_aeneas_shim.Map K V → Result Bool := SdkModels.Map.is_empty
noncomputable abbrev entrypoints_soroban_sdk_aeneas_shim.Map.contains_key {K V : Type _} : entrypoints_soroban_sdk_aeneas_shim.Map K V → K → Result Bool := SdkModels.Map.contains_key
abbrev entrypoints_soroban_sdk_aeneas_shim.Map.keys {K V : Type _} : entrypoints_soroban_sdk_aeneas_shim.Map K V → Result (entrypoints_soroban_sdk_aeneas_shim.Vec K) := SdkModels.Map.keys

/-! ## 3. Soroban Host: Env, Storage, Token Client -/

opaque hostCurrentContractAddress : Result entrypoints_soroban_sdk_aeneas_shim.Address := ok 0
def entrypoints_soroban_sdk_aeneas_shim.Env.current_contract_address (_ : entrypoints_soroban_sdk_aeneas_shim.Env) : Result entrypoints_soroban_sdk_aeneas_shim.Address := hostCurrentContractAddress
opaque entrypoints_soroban_sdk_aeneas_shim.Env.invoke_contract (T : Type _) : entrypoints_soroban_sdk_aeneas_shim.Env → entrypoints_soroban_sdk_aeneas_shim.Address → entrypoints_soroban_sdk_aeneas_shim.Symbol → entrypoints_soroban_sdk_aeneas_shim.Vec entrypoints_soroban_sdk_aeneas_shim.Val → Result T := fun _ _ _ _ => fail .panic
def common.token.authorize_transfer_as_current (_ : entrypoints_soroban_sdk_aeneas_shim.Env) (_ _ _ : entrypoints_soroban_sdk_aeneas_shim.Address) (_ : Std.I128) : Result Unit := ok ()

def entrypoints_soroban_sdk_aeneas_shim.Env.storage (_ : entrypoints_soroban_sdk_aeneas_shim.Env) : Result entrypoints_soroban_sdk_aeneas_shim.storage.Storage := ok ⟨0#u64⟩
def entrypoints_soroban_sdk_aeneas_shim.storage.Storage.instance (_ : entrypoints_soroban_sdk_aeneas_shim.storage.Storage) : Result entrypoints_soroban_sdk_aeneas_shim.storage.Instance := ok ⟨0#u64⟩
def entrypoints_soroban_sdk_aeneas_shim.storage.Storage.persistent (_ : entrypoints_soroban_sdk_aeneas_shim.storage.Storage) : Result entrypoints_soroban_sdk_aeneas_shim.storage.Persistent := ok ⟨0#u64⟩

opaque hostInstanceGet {K : Type _} (V : Type _) : K → Result (Option V) := fun _ => ok none
def entrypoints_soroban_sdk_aeneas_shim.storage.Instance.get {K : Type _} (V : Type _) (_ : entrypoints_soroban_sdk_aeneas_shim.storage.Instance) (k : K) : Result (Option V) := hostInstanceGet V k
def entrypoints_soroban_sdk_aeneas_shim.storage.Instance.set {K V : Type _} (_ : entrypoints_soroban_sdk_aeneas_shim.storage.Instance) (_ : K) (_ : V) : Result Unit := ok ()
def entrypoints_soroban_sdk_aeneas_shim.storage.Instance.extend_ttl (_ : entrypoints_soroban_sdk_aeneas_shim.storage.Instance) (_ _ : Std.U32) : Result Unit := ok ()

opaque hostPersistentHas {K : Type _} : K → Result Bool := fun _ => ok false
def entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.has {K : Type _} (_ : entrypoints_soroban_sdk_aeneas_shim.storage.Persistent) (k : K) : Result Bool := hostPersistentHas k
opaque hostPersistentGet {K : Type _} (V : Type _) : K → Result (Option V) := fun _ => ok none
def entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.get {K : Type _} (V : Type _) (_ : entrypoints_soroban_sdk_aeneas_shim.storage.Persistent) (k : K) : Result (Option V) := hostPersistentGet V k
def entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.set {K V : Type _} (_ : entrypoints_soroban_sdk_aeneas_shim.storage.Persistent) (_ : K) (_ : V) : Result Unit := ok ()
def entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.remove {K : Type _} (_ : entrypoints_soroban_sdk_aeneas_shim.storage.Persistent) (_ : K) : Result Unit := ok ()
def entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.extend_ttl {K : Type _} (_ : entrypoints_soroban_sdk_aeneas_shim.storage.Persistent) (_ : K) (_ _ : Std.U32) : Result Unit := ok ()

def entrypoints_soroban_sdk_aeneas_shim.token.Client.new (_ : entrypoints_soroban_sdk_aeneas_shim.Env) (tokenAddr : entrypoints_soroban_sdk_aeneas_shim.Address) : Result entrypoints_soroban_sdk_aeneas_shim.token.Client := ok tokenAddr
opaque hostTokenBalance : entrypoints_soroban_sdk_aeneas_shim.Address → entrypoints_soroban_sdk_aeneas_shim.Address → Result Std.I128 := fun _ _ => fail .panic
def entrypoints_soroban_sdk_aeneas_shim.token.Client.balance (tok : entrypoints_soroban_sdk_aeneas_shim.token.Client) (holder : entrypoints_soroban_sdk_aeneas_shim.Address) : Result Std.I128 := hostTokenBalance tok holder
opaque hostTokenAllowance : entrypoints_soroban_sdk_aeneas_shim.Address → entrypoints_soroban_sdk_aeneas_shim.Address → entrypoints_soroban_sdk_aeneas_shim.Address → Result Std.I128 := fun _ _ _ => fail .panic
def entrypoints_soroban_sdk_aeneas_shim.token.Client.allowance (tok : entrypoints_soroban_sdk_aeneas_shim.token.Client) (owner spender : entrypoints_soroban_sdk_aeneas_shim.Address) : Result Std.I128 := hostTokenAllowance tok owner spender
def entrypoints_soroban_sdk_aeneas_shim.MuxedAddress.Insts.CoreConvertFromShared0Address.from (a : entrypoints_soroban_sdk_aeneas_shim.Address) : Result entrypoints_soroban_sdk_aeneas_shim.MuxedAddress := ok a
/-- Host SEP-41 `transfer` on the resolved muxed recipient. -/
opaque hostTokenTransfer : entrypoints_soroban_sdk_aeneas_shim.token.Client → entrypoints_soroban_sdk_aeneas_shim.Address → entrypoints_soroban_sdk_aeneas_shim.MuxedAddress → Std.I128 → Result Unit := fun _ _ _ _ => ok ()
def entrypoints_soroban_sdk_aeneas_shim.token.Client.transfer {T1 : Type _} (into : core.convert.Into T1 entrypoints_soroban_sdk_aeneas_shim.MuxedAddress)
    (tok : entrypoints_soroban_sdk_aeneas_shim.token.Client) (src : entrypoints_soroban_sdk_aeneas_shim.Address) (dst : T1) (amount : Std.I128) : Result Unit := do
  let m ← into.into dst
  hostTokenTransfer tok src m amount
opaque entrypoints_soroban_sdk_aeneas_shim.token.Client.transfer_from : entrypoints_soroban_sdk_aeneas_shim.token.Client → entrypoints_soroban_sdk_aeneas_shim.Address → entrypoints_soroban_sdk_aeneas_shim.Address → entrypoints_soroban_sdk_aeneas_shim.Address → Std.I128 → Result Unit := fun _ _ _ _ _ => ok ()
def entrypoints_soroban_sdk_aeneas_shim.token.StellarAssetClient.new (_ : entrypoints_soroban_sdk_aeneas_shim.Env) (tokenAddr : entrypoints_soroban_sdk_aeneas_shim.Address) : Result entrypoints_soroban_sdk_aeneas_shim.token.StellarAssetClient := ok tokenAddr
def entrypoints_soroban_sdk_aeneas_shim.StellarAssetClient.try_trust (_ : entrypoints_soroban_sdk_aeneas_shim.token.StellarAssetClient) (_ : entrypoints_soroban_sdk_aeneas_shim.Address) :
    Result (core.result.Result (core.result.Result Unit entrypoints_soroban_sdk_aeneas_shim.ConversionError) (core.result.Result entrypoints_soroban_sdk_aeneas_shim.Error entrypoints_soroban_sdk_aeneas_shim.InvokeError)) :=
  ok (.Ok (.Ok ()))

/-! ## 4. Cross-Contract Interfaces & Opaque Contract Effects -/

opaque hostControllerTryAccountExists : controller_interface.ControllerClient → Std.U64 →
    Result (core.result.Result (core.result.Result Bool entrypoints_soroban_sdk_aeneas_shim.ConversionError) (core.result.Result entrypoints_soroban_sdk_aeneas_shim.Error entrypoints_soroban_sdk_aeneas_shim.InvokeError)) :=
  fun _ _ => fail .panic
def controller_interface.ControllerClient.try_account_exists (c : controller_interface.ControllerClient) (id : Std.U64) :
    Result (core.result.Result (core.result.Result Bool entrypoints_soroban_sdk_aeneas_shim.ConversionError) (core.result.Result entrypoints_soroban_sdk_aeneas_shim.Error entrypoints_soroban_sdk_aeneas_shim.InvokeError)) :=
  hostControllerTryAccountExists c id
def swap_aggregator_interface.SwapAggregatorClient.new (_ : entrypoints_soroban_sdk_aeneas_shim.Env) (addr : entrypoints_soroban_sdk_aeneas_shim.Address) : Result swap_aggregator_interface.SwapAggregatorClient := ok addr
opaque swap_aggregator_interface.SwapAggregatorClient.execute_strategy : swap_aggregator_interface.SwapAggregatorClient → entrypoints_soroban_sdk_aeneas_shim.Address → Std.I128 → entrypoints_soroban_sdk_aeneas_shim.Bytes → Result Std.I128 := fun _ _ _ _ => fail .panic

def ctrl_strat_aeneas.storage.set_flash_loan_ongoing (_ : entrypoints_soroban_sdk_aeneas_shim.Env) (_ : Bool) : Result Unit := ok ()
opaque ctrl_strat_aeneas.storage.renew_user_account : entrypoints_soroban_sdk_aeneas_shim.Env → Std.U64 → Result Unit := fun _ _ => ok ()
opaque ctrl_strat_aeneas.account.cleanup_account_if_empty : entrypoints_soroban_sdk_aeneas_shim.Env → common.types.controller.Account → Std.U64 → Result Unit := fun _ _ _ => ok ()
opaque ctrlFlashLoanOngoing : Result Bool := ok false
def ctrl_strat_aeneas.storage.is_flash_loan_ongoing (_ : entrypoints_soroban_sdk_aeneas_shim.Env) : Result Bool := ctrlFlashLoanOngoing
opaque ctrl_strat_aeneas.context.Context.cached_pool_address : ctrl_strat_aeneas.context.Context → Result (entrypoints_soroban_sdk_aeneas_shim.Address × ctrl_strat_aeneas.context.Context) := fun ctx => ok (0, ctx)
def ctrl_strat_aeneas.context.Context.new (_ : entrypoints_soroban_sdk_aeneas_shim.Env) : Result ctrl_strat_aeneas.context.Context := ok ()
def ctrl_strat_aeneas.context.Context.env (_ : ctrl_strat_aeneas.context.Context) : Result entrypoints_soroban_sdk_aeneas_shim.Env := ok ()
def ctrl_strat_aeneas.context.Context.fetch_prices (ctx : ctrl_strat_aeneas.context.Context) (_ : entrypoints_soroban_sdk_aeneas_shim.Vec entrypoints_soroban_sdk_aeneas_shim.Address) : Result ctrl_strat_aeneas.context.Context := ok ctx
opaque ctrl_strat_aeneas.context.Context.persist_spoke_usage : ctrl_strat_aeneas.context.Context → Result ctrl_strat_aeneas.context.Context := fun ctx => ok ctx
opaque ctrl_strat_aeneas.context.Context.emit_position_batch : ctrl_strat_aeneas.context.Context → Std.U64 → common.types.controller.Account → Result ctrl_strat_aeneas.context.Context := fun ctx _ _ => ok ctx
opaque ctrl_strat_aeneas.config.require_hub_active : entrypoints_soroban_sdk_aeneas_shim.Env → Std.U32 → Result Unit := fun _ _ => ok ()
opaque ctrl_strat_aeneas.external.pool.pool_flash_loan_call : entrypoints_soroban_sdk_aeneas_shim.Env → entrypoints_soroban_sdk_aeneas_shim.Address → common.types.pool.HubAssetKey → entrypoints_soroban_sdk_aeneas_shim.Address → entrypoints_soroban_sdk_aeneas_shim.Address → Std.I128 → entrypoints_soroban_sdk_aeneas_shim.Bytes → Result Std.I128 := fun _ _ _ _ _ _ _ => fail .panic
opaque ctrl_strat_aeneas.external.pool.pool_withdraw_call : entrypoints_soroban_sdk_aeneas_shim.Env → entrypoints_soroban_sdk_aeneas_shim.Address → entrypoints_soroban_sdk_aeneas_shim.Address → Bool → entrypoints_soroban_sdk_aeneas_shim.Vec common.types.pool.PoolWithdrawEntry → Result (entrypoints_soroban_sdk_aeneas_shim.Vec common.types.pool.PoolPositionMutation) := fun _ _ _ _ _ => fail .panic
opaque ctrl_strat_aeneas.external.pool.pool_net_settle_call : entrypoints_soroban_sdk_aeneas_shim.Env → entrypoints_soroban_sdk_aeneas_shim.Address → common.types.pool.PoolNetSettleEntry → Result common.types.pool.PoolNetSettleResult := fun _ _ _ => fail .panic
opaque ctrl_strat_aeneas.account.require_owner_or_delegate : entrypoints_soroban_sdk_aeneas_shim.Env → Std.U64 → entrypoints_soroban_sdk_aeneas_shim.Address → entrypoints_soroban_sdk_aeneas_shim.Address → Result Unit := fun _ _ _ _ => ok ()
opaque ctrl_strat_aeneas.positions.supply.process_deposit : entrypoints_soroban_sdk_aeneas_shim.Env → entrypoints_soroban_sdk_aeneas_shim.Address → common.types.controller.Account → entrypoints_soroban_sdk_aeneas_shim.Vec (common.types.pool.HubAssetKey × Std.I128) → ctrl_strat_aeneas.context.Context → Result (common.types.controller.Account × ctrl_strat_aeneas.context.Context) := fun _ _ _ _ _ => fail .panic
opaque ctrl_strat_aeneas.positions.enforce_post_pool_solvency : entrypoints_soroban_sdk_aeneas_shim.Env → ctrl_strat_aeneas.context.Context → common.types.controller.Account → Result (Bool × ctrl_strat_aeneas.context.Context × common.types.controller.Account) := fun _ _ _ => fail .panic
def ctrl_strat_aeneas.risk.account_price_assets (_ : entrypoints_soroban_sdk_aeneas_shim.Env) (_ : common.types.controller.Account) (extra : entrypoints_soroban_sdk_aeneas_shim.Vec entrypoints_soroban_sdk_aeneas_shim.Address) : Result (entrypoints_soroban_sdk_aeneas_shim.Vec entrypoints_soroban_sdk_aeneas_shim.Address) := ok extra
opaque ctrl_strat_aeneas.storage.get_swap_aggregator : entrypoints_soroban_sdk_aeneas_shim.Env → Result entrypoints_soroban_sdk_aeneas_shim.Address := fun _ => ok 0
opaque ctrl_strat_aeneas.storage.get_account : entrypoints_soroban_sdk_aeneas_shim.Env → Std.U64 → Result common.types.controller.Account := fun _ _ => fail .panic
opaque ctrl_strat_aeneas.positions.require_can_supply : entrypoints_soroban_sdk_aeneas_shim.Env → ctrl_strat_aeneas.context.Context → Std.U32 → common.types.pool.HubAssetKey → Result ctrl_strat_aeneas.context.Context := fun _ ctx _ _ => ok ctx
opaque ctrl_strat_aeneas.positions.borrow_into_controller : entrypoints_soroban_sdk_aeneas_shim.Env → common.types.controller.Account → common.types.pool.HubAssetKey → Std.I128 → Bool → ctrl_strat_aeneas.events.PositionAction → ctrl_strat_aeneas.context.Context → Result (Std.I128 × common.types.controller.Account × ctrl_strat_aeneas.context.Context) := fun _ _ _ _ _ _ _ => fail .panic
opaque ctrl_strat_aeneas.positions.repay_prefunded_position : entrypoints_soroban_sdk_aeneas_shim.Env → common.types.controller.Account → entrypoints_soroban_sdk_aeneas_shim.Address → ctrl_strat_aeneas.events.PositionAction → ctrl_strat_aeneas.positions.RepaymentRequest → ctrl_strat_aeneas.context.Context → Result (common.types.pool.PoolPositionMutation × common.types.controller.Account × ctrl_strat_aeneas.context.Context) := fun _ _ _ _ _ _ => fail .panic
opaque ctrl_strat_aeneas.positions.execute_withdrawal : entrypoints_soroban_sdk_aeneas_shim.Env → common.types.controller.Account → entrypoints_soroban_sdk_aeneas_shim.Address → ctrl_strat_aeneas.events.PositionAction → ctrl_strat_aeneas.positions.WithdrawalRequest → ctrl_strat_aeneas.context.Context → Result (common.types.pool.PoolPositionMutation × common.types.controller.Account × ctrl_strat_aeneas.context.Context) := fun _ _ _ _ _ _ => fail .panic
opaque ctrl_strat_aeneas.positions.merge_debt_leg : entrypoints_soroban_sdk_aeneas_shim.Env → common.types.controller.Account → ctrl_strat_aeneas.events.PositionAction → common.types.pool.HubAssetKey → ctrl_strat_aeneas.positions.LegDirection → ctrl_strat_aeneas.positions.LegOutcome → ctrl_strat_aeneas.context.Context → Result (common.types.controller.Account × ctrl_strat_aeneas.context.Context) := fun _ _ _ _ _ _ _ => fail .panic
opaque ctrl_strat_aeneas.positions.merge_withdraw_leg : entrypoints_soroban_sdk_aeneas_shim.Env → common.types.controller.Account → ctrl_strat_aeneas.events.PositionAction → common.types.pool.HubAssetKey → ctrl_strat_aeneas.positions.WithdrawKind → ctrl_strat_aeneas.positions.LegOutcome → ctrl_strat_aeneas.context.Context → Result (common.types.controller.Account × ctrl_strat_aeneas.context.Context) := fun _ _ _ _ _ _ _ => fail .panic
opaque ctrl_strat_aeneas.positions.enforce_spoke_asset_flags : entrypoints_soroban_sdk_aeneas_shim.Env → ctrl_strat_aeneas.context.Context → Std.U32 → common.types.pool.HubAssetKey → ctrl_strat_aeneas.positions.FreezePolicy → Result ctrl_strat_aeneas.context.Context := fun _ ctx _ _ _ => ok ctx
opaque ctrl_strat_aeneas.strategies.legs.withdraw_collateral_to_controller : entrypoints_soroban_sdk_aeneas_shim.Env → common.types.controller.Account → ctrl_strat_aeneas.context.Context → ctrl_strat_aeneas.strategies.legs.StrategyWithdraw → Result (Std.I128 × common.types.controller.Account × ctrl_strat_aeneas.context.Context) := fun _ _ _ _ => fail .panic

opaque pool_ops_aeneas.ops.synced_market : entrypoints_soroban_sdk_aeneas_shim.Env → common.types.pool.HubAssetKey → Result pool_ops_aeneas.market_cache.Cache := fun _ _ => fail .panic
opaque pool_ops_aeneas.time.now_ms : entrypoints_soroban_sdk_aeneas_shim.Env → Result Std.U64 := fun _ => fail .panic
opaque pool_ops_aeneas.storage.read_params :
    entrypoints_soroban_sdk_aeneas_shim.Env → common.types.pool.HubAssetKey →
    Result common.types.pool.MarketParamsRaw := fun _ _ => fail .panic
opaque pool_ops_aeneas.storage.market_exists : entrypoints_soroban_sdk_aeneas_shim.Env → common.types.pool.HubAssetKey → Result Bool := fun _ _ => ok false
opaque pool_ops_aeneas.storage.write_rate_model : entrypoints_soroban_sdk_aeneas_shim.Env → common.types.pool.HubAssetKey → common.types.pool.InterestRateModel → Result common.types.pool.MarketParamsRaw := fun _ _ _ => fail .panic
def pool_ops_aeneas.storage.renew_market (_ : entrypoints_soroban_sdk_aeneas_shim.Env) (_ : common.types.pool.HubAssetKey) : Result Unit := ok ()
def pool_ops_aeneas.storage.write_params (_ : entrypoints_soroban_sdk_aeneas_shim.Env) (_ : common.types.pool.HubAssetKey) (_ : common.types.pool.MarketParamsRaw) : Result Unit := ok ()
def pool_ops_aeneas.events.emit_market_state (_ : entrypoints_soroban_sdk_aeneas_shim.Env) (_ : common.types.pool.MarketStateSnapshot) : Result Unit := ok ()
def pool_ops_aeneas.events.emit_market_value_ceiling
    (_ : entrypoints_soroban_sdk_aeneas_shim.Env) (_ : common.types.pool.HubAssetKey) : Result Unit := ok ()
def pool_ops_aeneas.events.emit_market_params (_ : entrypoints_soroban_sdk_aeneas_shim.Env) (_ : Std.U32) (_ : entrypoints_soroban_sdk_aeneas_shim.Address) (_ : common.types.pool.MarketParamsRaw) : Result Unit := ok ()
