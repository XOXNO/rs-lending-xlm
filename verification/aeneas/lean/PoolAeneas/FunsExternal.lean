-- Hand-written: meanings for the functions Aeneas leaves abstract. Trusted base.
--
-- * Pool-specific Rust core models. The common arithmetic and Option models
--   come from `LendingAeneas.CoreModels`.
-- * The Soroban host's I256 functions, as exact integer arithmetic with the
--   host's traps: add/sub/mul/div trap when the exact result leaves the
--   256-bit range, div and rem_euclid trap on a zero divisor, rem_euclid traps
--   on (MIN, -1) like `checked_rem_euclid`. Division truncates toward zero
--   (`Int.tdiv`); the Euclidean remainder is `Int.emod` (in [0, |d|)).
module
public import Aeneas
public import PoolAeneas.Types
public import LendingAeneas.CoreModels
@[expose] public section
open Aeneas Aeneas.Std Result ControlFlow Error
open pool_aeneas
set_option linter.dupNamespace false
set_option linter.hashCommand false
set_option linter.unusedVariables false
set_option linter.style.whitespace false
set_option linter.style.setOption false
set_option linter.style.longLine false
set_option linter.internalConstructors false

/-! ## Rust core library -/

/-- `Range::contains`: `start <= item && item < end` (short-circuiting). -/
def core.ops.range.Range.contains {Idx : Type _} {U : Type _}
    (_ : core.cmp.PartialOrd Idx Idx) (idxU : core.cmp.PartialOrd Idx U)
    (uIdx : core.cmp.PartialOrd U Idx) (r : core.ops.range.Range Idx) (item : U) :
    Result Bool := do
  let lo ← idxU.le r.start item
  if lo then uIdx.lt item r.«end» else ok false

/-! ## Rust core library: additions for the pool extraction -/

/-- `impl From<u64> for i128` (Rust core, infallible lossless widening): the
same integer. It always fits, since `u64::MAX < 2^127`, so `tryMk` never takes
its failure branch (proved as `i128_from_u64_spec` in `Proofs/Wrappers.lean`). Reached
through `rates::compound::compound_interest` (`i128::from(delta_ms)`) since #224. -/
def I128.Insts.CoreConvertFromU64.from (x : Std.U64) : Result Std.I128 :=
  IScalar.tryMk .I128 (x.val : Int)

/-- `<[T; N] as IntoIterator>::into_iter`: an iterator over the elements in order. -/
def Array.Insts.CoreIterTraitsCollectIntoIteratorTIntoIter.into_iter {T : Type} {N : Std.Usize}
    (a : Array T N) : Result (core.array.iter.IntoIter T N) :=
  ok a.val

/-- `<array::IntoIter<T, N> as Iterator>::next`: the next element, or `None` when exhausted. -/
def core.array.iter.IntoIter.Insts.CoreIterTraitsIteratorIterator.next {T : Type} {N : Std.Usize}
    (it : core.array.iter.IntoIter T N) : Result (Option T × core.array.iter.IntoIter T N) :=
  match it with
  | [] => ok (none, [])
  | x :: xs => ok (some x, xs)

/-! ## Soroban host -/

namespace aeneas_pool_shim.I256

/-- Smallest and largest host I256 values. -/
def MIN : Int := -2^255
def MAX : Int := 2^255 - 1

/-- A host arithmetic result: the exact value, or a trap if it leaves the range. -/
def checked (v : Int) : Result aeneas_pool_shim.I256 :=
  if MIN ≤ v ∧ v ≤ MAX then ok v else fail .integerOverflow

def from_i128 (_ : aeneas_pool_shim.Env) (i : Std.I128) : Result aeneas_pool_shim.I256 :=
  ok (i.val : Int)

/-- `Some` exactly when the value fits `i128`. -/
def to_i128 (v : aeneas_pool_shim.I256) : Result (Option Std.I128) :=
  ok (IScalar.tryMkOpt .I128 v)

def add (a b : aeneas_pool_shim.I256) : Result aeneas_pool_shim.I256 :=
  checked ((a : Int) + b)

def sub (a b : aeneas_pool_shim.I256) : Result aeneas_pool_shim.I256 :=
  checked ((a : Int) - b)

def mul (a b : aeneas_pool_shim.I256) : Result aeneas_pool_shim.I256 :=
  checked ((a : Int) * b)

def div (a b : aeneas_pool_shim.I256) : Result aeneas_pool_shim.I256 :=
  if (b : Int) = 0 then fail .divisionByZero else checked (Int.tdiv a b)

def rem_euclid (a b : aeneas_pool_shim.I256) : Result aeneas_pool_shim.I256 :=
  if (b : Int) = 0 then fail .divisionByZero
  else if (a : Int) = MIN ∧ (b : Int) = -1 then fail .integerOverflow
  else ok (Int.emod a b)

def Insts.CoreCmpPartialEqI256.eq (a b : aeneas_pool_shim.I256) : Result Bool :=
  ok (decide ((a : Int) = b))

def Insts.CoreCmpPartialOrdI256.partial_cmp (a b : aeneas_pool_shim.I256) :
    Result (Option Ordering) :=
  ok (some (compare (a : Int) b))

end aeneas_pool_shim.I256

/-! ## Rust core library: `NonZeroU64` (for `interest::global_sync`) -/

/-- `<NonZeroU64Inner as Clone>::clone`: the same value. -/
def core.num.niche_types.NonZeroU64Inner.Insts.CoreCloneClone.clone
    (x : core.num.niche_types.NonZeroU64Inner) : Result core.num.niche_types.NonZeroU64Inner :=
  ok x

/-- `NonZero::<u64>::new` (Rust core): `Some(n)` iff `n != 0`, else `None`;
never panics. Modelled only at `T = u64`, the one instance the extracted code
reaches (`NonZeroU64::new(remaining)` in `interest::global_sync`); the
generated call elaborates against this monomorphic signature. -/
def core.num.nonzero.NonZero.new
    (_ : core.num.nonzero.ZeroablePrimitive Std.U64 core.num.niche_types.NonZeroU64Inner)
    (x : Std.U64) :
    Result (Option (core.num.nonzero.NonZero Std.U64 core.num.niche_types.NonZeroU64Inner)) :=
  ok (if x.val = 0 then none else some x)

/-- `NonZero::<u64>::get` (Rust core): the wrapped value; never panics. -/
def core.num.nonzero.NonZero.get
    (_ : core.num.nonzero.ZeroablePrimitive Std.U64 core.num.niche_types.NonZeroU64Inner)
    (x : core.num.nonzero.NonZero Std.U64 core.num.niche_types.NonZeroU64Inner) :
    Result Std.U64 :=
  ok x

/-! ## Host handles, storage, and ledger time

Reads use the invocation's supplied ledger view. Writes, events, and TTL
extensions are exposed separately at the Host boundary. -/

/-- `<Env as Clone>::clone`: preserves the invocation ledger view. -/
def aeneas_pool_shim.Env.Insts.CoreCloneClone.clone (e : aeneas_pool_shim.Env) :
    Result aeneas_pool_shim.Env :=
  ok e

/-- `<Address as Clone>::clone`: copies the handle. -/
def aeneas_pool_shim.Address.Insts.CoreCloneClone.clone (a : aeneas_pool_shim.Address) :
    Result aeneas_pool_shim.Address :=
  ok a

/-- The typed Owner slot observation is carried through the SDK handles. -/
def aeneas_pool_shim.Env.storage (env : aeneas_pool_shim.Env) : Result aeneas_pool_shim.Storage :=
  ok env.owner

def aeneas_pool_shim.Storage.instance (storage : aeneas_pool_shim.Storage) :
    Result aeneas_pool_shim.Instance :=
  ok storage

/-- Only the generated `ownable.get_owner` reaches this adapter, passing
the Owner key and expecting an Address. The observation includes the typed
SDK read's failure, if any. -/
def aeneas_pool_shim.Instance.get {K : Type} (_ : Type) (storage : aeneas_pool_shim.Instance)
    (_ : K) : Result (Option aeneas_pool_shim.Address) :=
  storage

/-- Authentication uses the authorization decision for the observed owner.
Grant matching is a separate Soroban Host obligation. -/
opaque aeneas_pool_shim.Address.require_auth :
    aeneas_pool_shim.Address → Result Unit

/-- The current contract address is the typed SDK observation. -/
def aeneas_pool_shim.Env.current_contract_address (env : aeneas_pool_shim.Env) :
    Result aeneas_pool_shim.Address :=
  env.currentContract

def aeneas_pool_shim.token.Client.new (env : aeneas_pool_shim.Env)
    (asset : aeneas_pool_shim.Address) : Result aeneas_pool_shim.token.Client :=
  ok ⟨env, asset⟩

/-- The source adapter supplies the observed SEP-41 result for this token
and argument tuple. Host error codes and transactional effects are external
to this value-level result. -/
def aeneas_pool_shim.token.Client.transfer (client : aeneas_pool_shim.token.Client)
    (sender recipient : aeneas_pool_shim.Address) (amount : Std.I128) : Result Unit :=
  client.env.transferToken client.asset sender recipient amount

/-- `Instance::extend_ttl` (via `common::ttl::renew_instance`): extends the
instance TTL, which the model does not represent; returns `()`. -/
def aeneas_pool_shim.Instance.extend_ttl (_ : aeneas_pool_shim.Instance) (_ _ : Std.U32) :
    Result Unit :=
  ok ()

/-- Rust `time::now_ms` uses checked conversion from seconds to milliseconds. -/
def time.now_ms (env : aeneas_pool_shim.Env) : Result Std.U64 :=
  env.timestampSeconds * 1000#u64

def aeneas_pool_shim.MarketParams.toRaw (row : aeneas_pool_shim.MarketParams) :
    types.pool.MarketParamsRaw :=
  ⟨row.max_borrow_rate, row.base_borrow_rate, row.slope1, row.slope2, row.slope3,
    row.mid_utilization, row.optimal_utilization, row.max_utilization, row.reserve_factor,
    row.is_flashloanable, row.flashloan_fee, row.asset_id, row.asset_decimals⟩

def aeneas_pool_shim.MarketState.toRaw (row : aeneas_pool_shim.MarketState) :
    types.pool.PoolStateRaw :=
  ⟨row.supplied, row.borrowed, row.revenue, row.borrow_index, row.supply_index,
    row.last_timestamp, row.cash⟩

/-- The caller supplies the presence check on the Params key. -/
def storage.market_exists (env : aeneas_pool_shim.Env) (k : types.pool.HubAssetKey) :
    Result Bool := env.marketExists k.hub_id k.asset

/-- Persisted by the Soroban ledger model after successful admission. -/
def storage.write_params (_ : aeneas_pool_shim.Env) (_ : types.pool.HubAssetKey)
    (_ : types.pool.MarketParamsRaw) : Result Unit :=
  ok ()

def events.emit_market_params (_ : aeneas_pool_shim.Env) (_ : Std.U32)
    (_ : aeneas_pool_shim.Address) (_ : types.pool.MarketParamsRaw) : Result Unit :=
  ok ()

def storage.read_params (env : aeneas_pool_shim.Env) (k : types.pool.HubAssetKey) :
    Result types.pool.MarketParamsRaw := do
  let row ← env.params k.hub_id k.asset
  ok row.toRaw

def storage.read_state (env : aeneas_pool_shim.Env) (k : types.pool.HubAssetKey) :
    Result types.pool.PoolStateRaw := do
  let row ← env.state k.hub_id k.asset
  ok row.toRaw

/-- `storage::renew_market`: extends the market's TTLs (not modelled); `()`. -/
def storage.renew_market (_ : aeneas_pool_shim.Env) (_ : types.pool.HubAssetKey) :
    Result Unit :=
  ok ()

/-- `storage::write_state` (in `Cache::commit`): persists the state; returns
`()`. The written state is what the theorems describe (the committed cache's
fields); nothing in a leg reads storage after its commit. -/
def storage.write_state (_ : aeneas_pool_shim.Env) (_ : types.pool.HubAssetKey)
    (_ : types.pool.PoolStateRaw) : Result Unit :=
  ok ()

/-- `events::emit_market_value_ceiling` (in `interest::global_sync`): publishes
`MarketValueCeilingEvent`; returns `()`. An event writes only the host event
buffer, which nothing in the extracted code reads. -/
def events.emit_market_value_ceiling (_ : aeneas_pool_shim.Env) (_ : types.pool.HubAssetKey) :
    Result Unit :=
  ok ()

/-- `events::emit_market_state` (in `ops::flash::finalize`): publishes the
market state snapshot; returns `()`. An event writes only the host event
buffer, which nothing in the extracted code reads. -/
def events.emit_market_state (_ : aeneas_pool_shim.Env) (_ : types.pool.MarketStateSnapshot) :
    Result Unit :=
  ok ()

/-! ## Typed SDK collections for Pool batches -/

def aeneas_pool_shim.Address.Insts.CoreCmpPartialEqAddress.eq
    (a b : aeneas_pool_shim.Address) : Result Bool := ok (a == b)

def aeneas_pool_shim.Vec.new (T : Type) (_ : aeneas_pool_shim.Env) :
    Result (aeneas_pool_shim.Vec T) := ok []

def aeneas_pool_shim.Vec.iter {T : Type} (_ : core.clone.Clone T)
    (xs : aeneas_pool_shim.Vec T) : Result (aeneas_pool_shim.VecIter T) := ok xs

def aeneas_pool_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next
    {T : Type} (xs : aeneas_pool_shim.VecIter T) :
    Result (Option T × aeneas_pool_shim.VecIter T) :=
  match xs with
  | [] => ok (none, [])
  | x :: rest => ok (some x, rest)

def aeneas_pool_shim.Vec.containsBy {T : Type} (eq : T → T → Result Bool) (x : T) :
    List T → Result Bool
  | [] => ok false
  | y :: ys => do
    let found ← eq x y
    if found then ok true else aeneas_pool_shim.Vec.containsBy eq x ys

def aeneas_pool_shim.Vec.contains {T : Type} (_ : core.clone.Clone T)
    (eq : core.cmp.PartialEq T T) (xs : aeneas_pool_shim.Vec T) (x : T) :
    Result Bool := aeneas_pool_shim.Vec.containsBy eq.eq x xs

def aeneas_pool_shim.Vec.push_back {T : Type} (_ : core.clone.Clone T)
    (xs : aeneas_pool_shim.Vec T) (x : T) : Result (aeneas_pool_shim.Vec T) :=
  ok (xs ++ [x])

/-- The generated batch carries these conversion dictionaries without invoking
them. The typed vector model starts after SDK argument decoding. -/
def aeneas_pool_shim.IntoValTEnvVal.Blanket.into_val {T : Type}
    (_ : T) (_ : aeneas_pool_shim.Env) : Result aeneas_pool_shim.Val := fail .panic

def aeneas_pool_shim.TryFromValTEnvVal.Blanket.try_from_val (T : Type)
    (_ : aeneas_pool_shim.Env) (_ : aeneas_pool_shim.Val) :
    Result (core.result.Result T aeneas_pool_shim.Error) := fail .panic

/-- The emitted argument is exposed by the generated batch loop. Host
publication is outside this value-only translation. -/
def events.emit_market_state_batch (_ : aeneas_pool_shim.Env)
    (_ : aeneas_pool_shim.Vec types.pool.MarketStateSnapshot) : Result Unit := ok ()
