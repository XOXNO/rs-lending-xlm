-- Hand-written: external functions left abstract by Aeneas for `EntrypointsAeneas`.
-- Zero custom axioms: every host/storage/token read is a Lean `opaque` with a
-- default inhabitant (`fail .panic` / `ok none`), so theorems hold universally
-- over every possible return value. `I256` arithmetic is exact 256-bit signed
-- arithmetic bridged bit-for-bit to `SorobanLeanAeneas.HostBridge.I256`.
module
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

/-! ## 1. Rust core library -/

def Array.Insts.CoreIterTraitsCollectIntoIteratorTIntoIter.into_iter
    {T : Type _} {N : Std.Usize} (a : Array T N) :
    Result (core.array.iter.IntoIter T N) :=
  ok a.val

def core.array.iter.IntoIter.Insts.CoreIterTraitsIteratorIterator.next
    {T : Type _} {N : Std.Usize} (it : core.array.iter.IntoIter T N) :
    Result ((Option T) × (core.array.iter.IntoIter T N)) :=
  match it with
  | [] => ok (none, [])
  | x :: xs => ok (some x, xs)

def I128.Insts.CoreConvertFromU32.from (x : Std.U32) : Result Std.I128 :=
  IScalar.tryMk .I128 (x.val : Int)

def I128.Insts.CoreConvertFromU64.from (x : Std.U64) : Result Std.I128 :=
  IScalar.tryMk .I128 (x.val : Int)

def core.num.I128.checked_pow (x : Std.I128) (e : Std.U32) : Result (Option Std.I128) :=
  ok (IScalar.tryMkOpt .I128 (x.val ^ e.val))

def core.num.U32.abs_diff (a b : Std.U32) : Result Std.U32 :=
  UScalar.tryMk .U32 (if b.val ≤ a.val then a.val - b.val else b.val - a.val)

def core.num.niche_types.NonZeroU64Inner.Insts.CoreCloneClone.clone
    (x : core.num.niche_types.NonZeroU64Inner) :
    Result core.num.niche_types.NonZeroU64Inner :=
  ok x

def core.num.nonzero.NonZero.new
    (_ : core.num.nonzero.ZeroablePrimitive Std.U64 core.num.niche_types.NonZeroU64Inner)
    (x : Std.U64) :
    Result (Option (core.num.nonzero.NonZero Std.U64 core.num.niche_types.NonZeroU64Inner)) :=
  ok (if x.val = 0 then none else some x)

def core.num.nonzero.NonZero.get
    (_ : core.num.nonzero.ZeroablePrimitive Std.U64 core.num.niche_types.NonZeroU64Inner)
    (x : core.num.nonzero.NonZero Std.U64 core.num.niche_types.NonZeroU64Inner) :
    Result Std.U64 :=
  ok x

def core.option.Option.as_ref {T : Type _} (o : Option T) : Result (Option T) :=
  ok o

def core.option.Option.unwrap_or_else
    {T : Type _} {F : Type _} (inst : core.ops.function.FnOnce F Unit T)
    (o : Option T) (f : F) : Result T :=
  match o with
  | some x => ok x
  | none => inst.call_once f ()

def core.option.Option.and_then
    {T : Type _} {U : Type _} {F : Type _}
    (inst : core.ops.function.FnOnce F T (Option U))
    (o : Option T) (f : F) : Result (Option U) :=
  match o with
  | some x => inst.call_once f x
  | none => ok none

def core.option.Option.filter
    {T : Type _} {P : Type _} (inst : core.ops.function.FnOnce P T Bool)
    (o : Option T) (p : P) : Result (Option T) :=
  match o with
  | none => ok none
  | some x => do
    let keep ← inst.call_once p x
    if keep then ok (some x) else ok none

def core.option.Option.Insts.CoreCmpPartialEqOption.eq
    {T : Type _} (cmpPartialEqInst : core.cmp.PartialEq T T)
    (a b : Option T) : Result Bool :=
  match a, b with
  | none, none => ok true
  | some x, some y => cmpPartialEqInst.eq x y
  | _, _ => ok false

def core.option.Option.Insts.CoreOpsTry_traitTry.branch
    {T : Type _} (o : Option T) :
    Result (core.ops.control_flow.ControlFlow (Option Never) T) :=
  match o with
  | some x => ok (.Continue x)
  | none => ok (.Break none)

def core.option.Option.Insts.CoreOpsTry_traitFromResidualOptionNever.from_residual
    (T : Type _) (_ : Option Never) : Result (Option T) :=
  ok none

/-! ## 2. Soroban Host: Env & I256 (bridged to `SorobanLeanAeneas.HostBridge.I256`) -/

def aeneas_entrypoints_shim.Env.Insts.CoreCloneClone.clone
    (e : aeneas_entrypoints_shim.Env) : Result aeneas_entrypoints_shim.Env :=
  ok e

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

/-! ## 3. Soroban SDK: Address, Executable, Bytes, Symbol, Val -/

def aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone
    (a : aeneas_entrypoints_shim.Address) : Result aeneas_entrypoints_shim.Address :=
  ok a

def aeneas_entrypoints_shim.Address.Insts.CoreCmpPartialEqAddress.eq
    (a b : aeneas_entrypoints_shim.Address) : Result Bool :=
  ok (decide (a = b))

opaque hostRequireAuth : aeneas_entrypoints_shim.Address → Result Unit :=
  fun _ => ok ()

def aeneas_entrypoints_shim.Address.require_auth
    (a : aeneas_entrypoints_shim.Address) : Result Unit :=
  hostRequireAuth a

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

def aeneas_entrypoints_shim.Bytes.Insts.CoreCloneClone.clone
    (b : aeneas_entrypoints_shim.Bytes) : Result aeneas_entrypoints_shim.Bytes :=
  ok b

def aeneas_entrypoints_shim.Bytes.len
    (b : aeneas_entrypoints_shim.Bytes) : Result Std.U32 :=
  UScalar.tryMk .U32 (b : List Std.U8).length

def aeneas_entrypoints_shim.Bytes.is_empty
    (b : aeneas_entrypoints_shim.Bytes) : Result Bool :=
  ok (b : List Std.U8).isEmpty

def aeneas_entrypoints_shim.Bytes.copy_into_slice
    (b : aeneas_entrypoints_shim.Bytes) (s : Slice Std.U8) : Result (Slice Std.U8) :=
  if h : (b : List Std.U8).length = s.val.length then
    ok (Slice.from (b : List Std.U8) (by rw [h]; exact s.property))
  else
    fail .panic

def aeneas_entrypoints_shim.Symbol.new
    (_ : aeneas_entrypoints_shim.Env) (s : Str) : Result aeneas_entrypoints_shim.Symbol :=
  ok s

def aeneas_entrypoints_shim.Symbol.short (s : Str) : Result aeneas_entrypoints_shim.Symbol :=
  ok s

def TupleABC.Insts.Aeneas_entrypoints_shimIntoValEnvVecVal.into_val
    {A B C : Type _} (_ : A × B × C) (_ : aeneas_entrypoints_shim.Env) :
    Result (aeneas_entrypoints_shim.Vec aeneas_entrypoints_shim.Val) :=
  ok []

def TupleABCDE2F.Insts.Aeneas_entrypoints_shimIntoValEnvVecVal.into_val
    {A B C D E2 F : Type _} (_ : A × B × C × D × E2 × F) (_ : aeneas_entrypoints_shim.Env) :
    Result (aeneas_entrypoints_shim.Vec aeneas_entrypoints_shim.Val) :=
  ok []

def TupleABCDE2FGH.Insts.Aeneas_entrypoints_shimIntoValEnvVecVal.into_val
    {A B C D E2 F G H : Type _} (_ : A × B × C × D × E2 × F × G × H)
    (_ : aeneas_entrypoints_shim.Env) :
    Result (aeneas_entrypoints_shim.Vec aeneas_entrypoints_shim.Val) :=
  ok []

/-! ## 4. Soroban SDK: Vec and Map -/

def aeneas_entrypoints_shim.Vec.new (T : Type _) (_ : aeneas_entrypoints_shim.Env) :
    Result (aeneas_entrypoints_shim.Vec T) :=
  ok ([] : List T)

def aeneas_entrypoints_shim.Vec.len {T : Type _} (v : aeneas_entrypoints_shim.Vec T) :
    Result Std.U32 :=
  UScalar.tryMk .U32 (v : List T).length

def aeneas_entrypoints_shim.Vec.is_empty {T : Type _} (v : aeneas_entrypoints_shim.Vec T) :
    Result Bool :=
  ok (v : List T).isEmpty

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

open Classical in
noncomputable def aeneas_entrypoints_shim.Vec.contains {T : Type _}
    (v : aeneas_entrypoints_shim.Vec T) (x : T) : Result Bool :=
  ok ((v : List T).any (fun y => decide (y = x)))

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

/-! ## 5. Soroban Host: Env, Storage, Token Client -/

opaque hostCurrentContractAddress : Result aeneas_entrypoints_shim.Address := ok 0

def aeneas_entrypoints_shim.Env.current_contract_address
    (_ : aeneas_entrypoints_shim.Env) : Result aeneas_entrypoints_shim.Address :=
  hostCurrentContractAddress

opaque hostInvokeContract (T : Type _) :
    aeneas_entrypoints_shim.Address → aeneas_entrypoints_shim.Symbol →
    aeneas_entrypoints_shim.Vec aeneas_entrypoints_shim.Val → Result T :=
  fun _ _ _ => fail .panic

def aeneas_entrypoints_shim.Env.invoke_contract (T : Type _)
    (_ : aeneas_entrypoints_shim.Env) (c : aeneas_entrypoints_shim.Address)
    (f : aeneas_entrypoints_shim.Symbol)
    (args : aeneas_entrypoints_shim.Vec aeneas_entrypoints_shim.Val) : Result T :=
  hostInvokeContract T c f args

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

opaque hostTokenTransfer :
    aeneas_entrypoints_shim.Address → aeneas_entrypoints_shim.Address →
    aeneas_entrypoints_shim.Address → Std.I128 → Result Unit :=
  fun _ _ _ _ => ok ()

def aeneas_entrypoints_shim.token.Client.transfer
    (tok : aeneas_entrypoints_shim.token.Client)
    (fromAddr toAddr : aeneas_entrypoints_shim.Address) (amt : Std.I128) : Result Unit :=
  hostTokenTransfer tok fromAddr toAddr amt

opaque hostTokenTransferFrom :
    aeneas_entrypoints_shim.Address → aeneas_entrypoints_shim.Address →
    aeneas_entrypoints_shim.Address → aeneas_entrypoints_shim.Address →
    Std.I128 → Result Unit :=
  fun _ _ _ _ _ => ok ()

def aeneas_entrypoints_shim.token.Client.transfer_from
    (tok : aeneas_entrypoints_shim.token.Client)
    (spender fromAddr toAddr : aeneas_entrypoints_shim.Address)
    (amt : Std.I128) : Result Unit :=
  hostTokenTransferFrom tok spender fromAddr toAddr amt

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

/-! ## 6. Cross-Contract Interfaces & Opaque Contract Effects -/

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

opaque hostSwapExecuteStrategy :
    swap_aggregator_interface.SwapAggregatorClient →
    aeneas_entrypoints_shim.Address → Std.I128 →
    aeneas_entrypoints_shim.Bytes → Result Std.I128 :=
  fun _ _ _ _ => fail .panic

def swap_aggregator_interface.SwapAggregatorClient.execute_strategy
    (c : swap_aggregator_interface.SwapAggregatorClient)
    (sender : aeneas_entrypoints_shim.Address) (amt : Std.I128)
    (swap : aeneas_entrypoints_shim.Bytes) : Result Std.I128 :=
  hostSwapExecuteStrategy c sender amt swap

/-! ### Controller strategy opaque hooks

**Stateless `Env = Unit` modeling boundary for the flash-loan reentrancy guard:**
In Aeneas's pure functional translation (`aeneas_entrypoints_shim.Env = Unit`),
`Env` carries no mutable Soroban host storage across sequential statements.
Consequently, `ctrl_strat_aeneas.storage.set_flash_loan_ongoing` cannot mutate
`Env` across `set_flash_loan_ongoing(true) → callback → set_flash_loan_ongoing(false)`,
and `ctrl_strat_aeneas.storage.is_flash_loan_ongoing` reads the opaque stateless
hook `ctrlFlashLoanOngoing`.

Verification is therefore intentionally split across two complementary layers:
1. **Stateless extracted guard check (`EntrypointsAeneas.Proofs.ControllerStrategies`)**:
   proves that the Aeneas-extracted `require_not_flash_loaning` and
   `require_authorized_caller` check `is_flash_loan_ongoing` and fail closed
   whenever `ctrlFlashLoanOngoing = ok true` (`require_not_flash_loaning_iff`,
   `require_not_flash_loaning_blocks_reentry`,
   `require_authorized_caller_enforces_gates`).
2. **Stateful Soroban temporary-storage enforcement (`EntrypointsAeneas.Proofs.HostBridge`)**:
   models `SessionKey::FlashLoanOngoing` in `.temporary` Soroban storage via
   `flashLoanOngoingCodec` and proves cross-callback flag setting, reentrant
   rejection even for valid authenticated callers, atomic rollback under
   `HostBridge.runAtomic`, and flag clearing on normal exit
   (`withFlashGuardHost_*`). -/

/-- Stateless Aeneas hook for `contracts/controller/src/storage/account.rs::set_flash_loan_ongoing`.
See the section note above and `EntrypointsAeneas.Proofs.HostBridge.setFlashLoanOngoingHost`
for the stateful Soroban temporary-storage model. -/
def ctrl_strat_aeneas.storage.set_flash_loan_ongoing
    (_ : aeneas_entrypoints_shim.Env) (_ : Bool) : Result Unit :=
  ok ()

opaque ctrlFlashLoanOngoing : Result Bool := ok false

/-- Stateless Aeneas hook for `contracts/controller/src/storage/account.rs::is_flash_loan_ongoing`.
See the section note above and `EntrypointsAeneas.Proofs.HostBridge.isFlashLoanOngoingHost`
for the stateful Soroban temporary-storage model. -/
def ctrl_strat_aeneas.storage.is_flash_loan_ongoing
    (_ : aeneas_entrypoints_shim.Env) : Result Bool :=
  ctrlFlashLoanOngoing

opaque ctrlPoolAddress : Result aeneas_entrypoints_shim.Address := ok 0

def ctrl_strat_aeneas.context.Context.cached_pool_address
    (ctx : ctrl_strat_aeneas.context.Context) :
    Result (aeneas_entrypoints_shim.Address × ctrl_strat_aeneas.context.Context) := do
  let addr ← ctrlPoolAddress
  ok (addr, ctx)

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

opaque ctrlListedActiveConfig :
    Std.U32 → common.types.pool.HubAssetKey → Result common.types.controller.SpokeAssetConfig :=
  fun _ _ => fail .panic

def ctrl_strat_aeneas.context.Context.require_listed_active_config
    (ctx : ctrl_strat_aeneas.context.Context) (spokeId : Std.U32)
    (k : common.types.pool.HubAssetKey) :
    Result (common.types.controller.SpokeAssetConfig × ctrl_strat_aeneas.context.Context) := do
  let cfg ← ctrlListedActiveConfig spokeId k
  ok (cfg, ctx)

opaque ctrlRequireHubActive : Std.U32 → Result Unit := fun _ => ok ()

def ctrl_strat_aeneas.config.require_hub_active
    (_ : aeneas_entrypoints_shim.Env) (hubId : Std.U32) : Result Unit :=
  ctrlRequireHubActive hubId

opaque ctrlPoolFlashLoanCall :
    aeneas_entrypoints_shim.Address → common.types.pool.HubAssetKey →
    aeneas_entrypoints_shim.Address → aeneas_entrypoints_shim.Address →
    Std.I128 → aeneas_entrypoints_shim.Bytes → Result Std.I128 :=
  fun _ _ _ _ _ _ => fail .panic

def ctrl_strat_aeneas.external.pool.pool_flash_loan_call
    (_ : aeneas_entrypoints_shim.Env) (poolAddr : aeneas_entrypoints_shim.Address)
    (k : common.types.pool.HubAssetKey)
    (initiator receiver : aeneas_entrypoints_shim.Address)
    (amount : Std.I128) (data : aeneas_entrypoints_shim.Bytes) : Result Std.I128 :=
  ctrlPoolFlashLoanCall poolAddr k initiator receiver amount data

opaque ctrlPoolWithdrawCall :
    aeneas_entrypoints_shim.Address → aeneas_entrypoints_shim.Address → Bool →
    aeneas_entrypoints_shim.Vec common.types.pool.PoolWithdrawEntry →
    Result (aeneas_entrypoints_shim.Vec common.types.pool.PoolPositionMutation) :=
  fun _ _ _ _ => fail .panic

def ctrl_strat_aeneas.external.pool.pool_withdraw_call
    (_ : aeneas_entrypoints_shim.Env) (poolAddr receiver : aeneas_entrypoints_shim.Address)
    (isLiq : Bool) (entries : aeneas_entrypoints_shim.Vec common.types.pool.PoolWithdrawEntry) :
    Result (aeneas_entrypoints_shim.Vec common.types.pool.PoolPositionMutation) :=
  ctrlPoolWithdrawCall poolAddr receiver isLiq entries

opaque ctrlPoolNetSettleCall :
    aeneas_entrypoints_shim.Address → common.types.pool.PoolNetSettleEntry →
    Result common.types.pool.PoolNetSettleResult :=
  fun _ _ => fail .panic

def ctrl_strat_aeneas.external.pool.pool_net_settle_call
    (_ : aeneas_entrypoints_shim.Env) (poolAddr : aeneas_entrypoints_shim.Address)
    (entry : common.types.pool.PoolNetSettleEntry) :
    Result common.types.pool.PoolNetSettleResult :=
  ctrlPoolNetSettleCall poolAddr entry

opaque ctrlRequireOwnerOrDelegate :
    Std.U64 → aeneas_entrypoints_shim.Address → aeneas_entrypoints_shim.Address → Result Unit :=
  fun _ _ _ => ok ()

def ctrl_strat_aeneas.account.require_owner_or_delegate
    (_ : aeneas_entrypoints_shim.Env) (accountId : Std.U64)
    (caller owner : aeneas_entrypoints_shim.Address) : Result Unit :=
  ctrlRequireOwnerOrDelegate accountId caller owner

opaque ctrlProcessDeposit :
    aeneas_entrypoints_shim.Address → common.types.controller.Account →
    aeneas_entrypoints_shim.Vec (common.types.pool.HubAssetKey × Std.I128) →
    Result common.types.controller.Account :=
  fun _ _ _ => fail .panic

def ctrl_strat_aeneas.positions.supply.process_deposit
    (_ : aeneas_entrypoints_shim.Env) (caller : aeneas_entrypoints_shim.Address)
    (acc : common.types.controller.Account)
    (agg : aeneas_entrypoints_shim.Vec (common.types.pool.HubAssetKey × Std.I128))
    (ctx : ctrl_strat_aeneas.context.Context) :
    Result (common.types.controller.Account × ctrl_strat_aeneas.context.Context) := do
  let acc' ← ctrlProcessDeposit caller acc agg
  ok (acc', ctx)

def ctrl_strat_aeneas.positions.finalize_position_flow
    (_ : aeneas_entrypoints_shim.Env) (_ : Std.U64) (_ : common.types.controller.Account)
    (ctx : ctrl_strat_aeneas.context.Context) (_ : ctrl_strat_aeneas.positions.PositionSides)
    (_ : Bool) : Result ctrl_strat_aeneas.context.Context :=
  ok ctx

opaque ctrlEnforcePostPoolSolvency :
    common.types.controller.Account → Result (Bool × common.types.controller.Account) :=
  fun _ => fail .panic

def ctrl_strat_aeneas.positions.enforce_post_pool_solvency
    (_ : aeneas_entrypoints_shim.Env) (ctx : ctrl_strat_aeneas.context.Context)
    (acc : common.types.controller.Account) :
    Result (Bool × ctrl_strat_aeneas.context.Context × common.types.controller.Account) := do
  let (b, acc') ← ctrlEnforcePostPoolSolvency acc
  ok (b, ctx, acc')

def ctrl_strat_aeneas.risk.account_price_assets
    (_ : aeneas_entrypoints_shim.Env) (_ : common.types.controller.Account)
    (extra : aeneas_entrypoints_shim.Vec aeneas_entrypoints_shim.Address) :
    Result (aeneas_entrypoints_shim.Vec aeneas_entrypoints_shim.Address) :=
  ok extra

opaque ctrlPositionLimits : Result common.types.controller.PositionLimits := fail .panic

def ctrl_strat_aeneas.storage.get_position_limits
    (_ : aeneas_entrypoints_shim.Env) : Result common.types.controller.PositionLimits :=
  ctrlPositionLimits

opaque ctrlSwapAggregator : Result aeneas_entrypoints_shim.Address := ok 0

def ctrl_strat_aeneas.storage.get_swap_aggregator
    (_ : aeneas_entrypoints_shim.Env) : Result aeneas_entrypoints_shim.Address :=
  ctrlSwapAggregator

opaque ctrlStoredAccount : Std.U64 → Result common.types.controller.Account :=
  fun _ => fail .panic

def ctrl_strat_aeneas.storage.get_account
    (_ : aeneas_entrypoints_shim.Env) (id : Std.U64) : Result common.types.controller.Account :=
  ctrlStoredAccount id

opaque ctrlValidatePositionEntryGates :
    common.types.controller.Account →
    aeneas_entrypoints_shim.Vec (common.types.pool.HubAssetKey × Std.I128) →
    common.types.shared.AccountPositionType → Result Unit :=
  fun _ _ _ => ok ()

def ctrl_strat_aeneas.positions.validate_position_entry_gates
    (_ : aeneas_entrypoints_shim.Env) (acc : common.types.controller.Account)
    (agg : aeneas_entrypoints_shim.Vec (common.types.pool.HubAssetKey × Std.I128))
    (ctx : ctrl_strat_aeneas.context.Context) (pt : common.types.shared.AccountPositionType) :
    Result ctrl_strat_aeneas.context.Context := do
  ctrlValidatePositionEntryGates acc agg pt
  ok ctx

opaque ctrlRequireCanSupply : Std.U32 → common.types.pool.HubAssetKey → Result Unit :=
  fun _ _ => ok ()

def ctrl_strat_aeneas.positions.require_can_supply
    (_ : aeneas_entrypoints_shim.Env) (ctx : ctrl_strat_aeneas.context.Context)
    (spokeId : Std.U32) (k : common.types.pool.HubAssetKey) :
    Result ctrl_strat_aeneas.context.Context := do
  ctrlRequireCanSupply spokeId k
  ok ctx

opaque ctrlBorrowIntoController :
    common.types.controller.Account → common.types.pool.HubAssetKey → Std.I128 → Bool →
    ctrl_strat_aeneas.events.PositionAction →
    Result (Std.I128 × common.types.controller.Account) :=
  fun _ _ _ _ _ => fail .panic

def ctrl_strat_aeneas.positions.borrow_into_controller
    (_ : aeneas_entrypoints_shim.Env) (acc : common.types.controller.Account)
    (k : common.types.pool.HubAssetKey) (amt : Std.I128) (chargeFee : Bool)
    (act : ctrl_strat_aeneas.events.PositionAction)
    (ctx : ctrl_strat_aeneas.context.Context) :
    Result (Std.I128 × common.types.controller.Account × ctrl_strat_aeneas.context.Context) := do
  let (r, acc') ← ctrlBorrowIntoController acc k amt chargeFee act
  ok (r, acc', ctx)

opaque ctrlRepayPrefundedPosition :
    common.types.controller.Account → aeneas_entrypoints_shim.Address →
    ctrl_strat_aeneas.events.PositionAction → ctrl_strat_aeneas.positions.RepaymentRequest →
    Result (common.types.pool.PoolPositionMutation × common.types.controller.Account) :=
  fun _ _ _ _ => fail .panic

def ctrl_strat_aeneas.positions.repay_prefunded_position
    (_ : aeneas_entrypoints_shim.Env) (acc : common.types.controller.Account)
    (refundTo : aeneas_entrypoints_shim.Address) (act : ctrl_strat_aeneas.events.PositionAction)
    (req : ctrl_strat_aeneas.positions.RepaymentRequest)
    (ctx : ctrl_strat_aeneas.context.Context) :
    Result (common.types.pool.PoolPositionMutation × common.types.controller.Account ×
      ctrl_strat_aeneas.context.Context) := do
  let (m, acc') ← ctrlRepayPrefundedPosition acc refundTo act req
  ok (m, acc', ctx)

opaque ctrlExecuteWithdrawal :
    common.types.controller.Account → aeneas_entrypoints_shim.Address →
    ctrl_strat_aeneas.events.PositionAction → ctrl_strat_aeneas.positions.WithdrawalRequest →
    Result (common.types.pool.PoolPositionMutation × common.types.controller.Account) :=
  fun _ _ _ _ => fail .panic

def ctrl_strat_aeneas.positions.execute_withdrawal
    (_ : aeneas_entrypoints_shim.Env) (acc : common.types.controller.Account)
    (recipient : aeneas_entrypoints_shim.Address) (act : ctrl_strat_aeneas.events.PositionAction)
    (req : ctrl_strat_aeneas.positions.WithdrawalRequest)
    (ctx : ctrl_strat_aeneas.context.Context) :
    Result (common.types.pool.PoolPositionMutation × common.types.controller.Account ×
      ctrl_strat_aeneas.context.Context) := do
  let (m, acc') ← ctrlExecuteWithdrawal acc recipient act req
  ok (m, acc', ctx)

opaque ctrlMergeDebtLeg :
    common.types.controller.Account → ctrl_strat_aeneas.events.PositionAction →
    common.types.pool.HubAssetKey → ctrl_strat_aeneas.positions.LegDirection →
    ctrl_strat_aeneas.positions.LegOutcome → Result common.types.controller.Account :=
  fun _ _ _ _ _ => fail .panic

def ctrl_strat_aeneas.positions.merge_debt_leg
    (_ : aeneas_entrypoints_shim.Env) (acc : common.types.controller.Account)
    (act : ctrl_strat_aeneas.events.PositionAction) (k : common.types.pool.HubAssetKey)
    (dir : ctrl_strat_aeneas.positions.LegDirection)
    (out : ctrl_strat_aeneas.positions.LegOutcome)
    (ctx : ctrl_strat_aeneas.context.Context) :
    Result (common.types.controller.Account × ctrl_strat_aeneas.context.Context) := do
  let acc' ← ctrlMergeDebtLeg acc act k dir out
  ok (acc', ctx)

opaque ctrlMergeWithdrawLeg :
    common.types.controller.Account → ctrl_strat_aeneas.events.PositionAction →
    common.types.pool.HubAssetKey → ctrl_strat_aeneas.positions.WithdrawKind →
    ctrl_strat_aeneas.positions.LegOutcome → Result common.types.controller.Account :=
  fun _ _ _ _ _ => fail .panic

def ctrl_strat_aeneas.positions.merge_withdraw_leg
    (_ : aeneas_entrypoints_shim.Env) (acc : common.types.controller.Account)
    (act : ctrl_strat_aeneas.events.PositionAction) (k : common.types.pool.HubAssetKey)
    (kind : ctrl_strat_aeneas.positions.WithdrawKind)
    (out : ctrl_strat_aeneas.positions.LegOutcome)
    (ctx : ctrl_strat_aeneas.context.Context) :
    Result (common.types.controller.Account × ctrl_strat_aeneas.context.Context) := do
  let acc' ← ctrlMergeWithdrawLeg acc act k kind out
  ok (acc', ctx)

opaque ctrlEnforceSpokeAssetFlags :
    Std.U32 → common.types.pool.HubAssetKey →
    ctrl_strat_aeneas.positions.FreezePolicy → Result Unit :=
  fun _ _ _ => ok ()

def ctrl_strat_aeneas.positions.enforce_spoke_asset_flags
    (_ : aeneas_entrypoints_shim.Env) (ctx : ctrl_strat_aeneas.context.Context)
    (spokeId : Std.U32) (k : common.types.pool.HubAssetKey)
    (pol : ctrl_strat_aeneas.positions.FreezePolicy) :
    Result ctrl_strat_aeneas.context.Context := do
  ctrlEnforceSpokeAssetFlags spokeId k pol
  ok ctx

opaque ctrlWithdrawCollateralToController :
    common.types.controller.Account → ctrl_strat_aeneas.strategies.legs.StrategyWithdraw →
    Result (Std.I128 × common.types.controller.Account) :=
  fun _ _ => fail .panic

def ctrl_strat_aeneas.strategies.legs.withdraw_collateral_to_controller
    (_ : aeneas_entrypoints_shim.Env) (acc : common.types.controller.Account)
    (ctx : ctrl_strat_aeneas.context.Context)
    (req : ctrl_strat_aeneas.strategies.legs.StrategyWithdraw) :
    Result (Std.I128 × common.types.controller.Account × ctrl_strat_aeneas.context.Context) := do
  let (amt, acc') ← ctrlWithdrawCollateralToController acc req
  ok (amt, acc', ctx)

/-! ### Pool storage, time, and events -/

opaque poolLedgerNowMs : Result Std.U64 := fail .panic

def pool_ops_aeneas.time.now_ms (_ : aeneas_entrypoints_shim.Env) : Result Std.U64 :=
  poolLedgerNowMs

opaque poolStoredParams : common.types.pool.HubAssetKey → Result common.types.pool.MarketParamsRaw :=
  fun _ => fail .panic

opaque poolStoredState : common.types.pool.HubAssetKey → Result common.types.pool.PoolStateRaw :=
  fun _ => fail .panic

opaque poolMarketExists : common.types.pool.HubAssetKey → Result Bool :=
  fun _ => ok false

opaque poolWriteRateModel :
    common.types.pool.HubAssetKey → common.types.pool.InterestRateModel →
    Result common.types.pool.MarketParamsRaw :=
  fun _ _ => fail .panic

def pool_ops_aeneas.storage.renew_market
    (_ : aeneas_entrypoints_shim.Env) (_ : common.types.pool.HubAssetKey) : Result Unit :=
  ok ()

def pool_ops_aeneas.storage.read_state
    (_ : aeneas_entrypoints_shim.Env) (k : common.types.pool.HubAssetKey) :
    Result common.types.pool.PoolStateRaw :=
  poolStoredState k

def pool_ops_aeneas.storage.read_params
    (_ : aeneas_entrypoints_shim.Env) (k : common.types.pool.HubAssetKey) :
    Result common.types.pool.MarketParamsRaw :=
  poolStoredParams k

def pool_ops_aeneas.storage.write_state
    (_ : aeneas_entrypoints_shim.Env) (_ : common.types.pool.HubAssetKey)
    (_ : common.types.pool.PoolStateRaw) : Result Unit :=
  ok ()

def pool_ops_aeneas.storage.write_params
    (_ : aeneas_entrypoints_shim.Env) (_ : common.types.pool.HubAssetKey)
    (_ : common.types.pool.MarketParamsRaw) : Result Unit :=
  ok ()

def pool_ops_aeneas.storage.market_exists
    (_ : aeneas_entrypoints_shim.Env) (k : common.types.pool.HubAssetKey) : Result Bool :=
  poolMarketExists k

def pool_ops_aeneas.storage.write_rate_model
    (_ : aeneas_entrypoints_shim.Env) (k : common.types.pool.HubAssetKey)
    (m : common.types.pool.InterestRateModel) : Result common.types.pool.MarketParamsRaw :=
  poolWriteRateModel k m

def pool_ops_aeneas.events.emit_market_value_ceiling
    (_ : aeneas_entrypoints_shim.Env) (_ : common.types.pool.HubAssetKey) : Result Unit :=
  ok ()

def pool_ops_aeneas.events.emit_market_state
    (_ : aeneas_entrypoints_shim.Env) (_ : common.types.pool.MarketStateSnapshot) : Result Unit :=
  ok ()

def pool_ops_aeneas.events.emit_market_params
    (_ : aeneas_entrypoints_shim.Env) (_ : Std.U32) (_ : aeneas_entrypoints_shim.Address)
    (_ : common.types.pool.MarketParamsRaw) : Result Unit :=
  ok ()
