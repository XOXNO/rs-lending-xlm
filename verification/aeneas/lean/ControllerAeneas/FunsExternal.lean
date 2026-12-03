-- Hand-written: meanings for the functions Aeneas leaves abstract. Trusted base.
--
-- * Controller-specific Rust core models. The common arithmetic and Option
--   models come from `LendingAeneas.CoreModels`.
-- * The Soroban host's I256 functions, copied from
--   `RatesAeneas/FunsExternal.lean`: exact integer arithmetic with the host's
--   traps (add/sub/mul/div trap when the exact result leaves the 256-bit range,
--   div and rem_euclid trap on a zero divisor). Division truncates toward zero
--   (`Int.tdiv`); the Euclidean remainder is `Int.emod`.
-- * The Soroban SDK `Vec<T>` methods the extracted functions call, on the
--   list model of `TypesExternal.lean`, following the soroban-sdk
--   documentation of `Vec`:
--     `Vec::new`        -> the empty vector;
--     `Vec::push_back`  -> appends at the back;
--     `Vec::iter`       -> yields the elements front to back;
--     `Clone::clone`    -> the same elements (a host-handle copy).
--   The host's limit of `u32::MAX` elements is not modelled: `push_back`
--   never fails here. Every theorem that uses `push_back` builds a vector no
--   longer than one it was given, so the limit cannot be reached.
-- * The Soroban SDK `Map<K, V>` methods (association-list model, see the Map
--   section) and the controller `Context` reads and effects (see the Context
--   section): documented one by one below and in `docs/extraction.md`.
module
public import Aeneas
public import ControllerAeneas.Types
public import LendingAeneas.CoreModels
@[expose] public section
open Aeneas Aeneas.Std Result ControlFlow Error
open controller_aeneas
set_option linter.dupNamespace false
set_option linter.hashCommand false
set_option linter.unusedVariables false
set_option linter.style.whitespace false
set_option linter.style.setOption false
set_option linter.style.longLine false
set_option linter.internalConstructors false

/-! ## Rust core library -/

/-! ## Soroban host: I256 -/

namespace aeneas_soroban_shim.I256

/-- Smallest and largest host I256 values. -/
def MIN : Int := -2^255
def MAX : Int := 2^255 - 1

/-- A host arithmetic result: the exact value, or a trap if it leaves the range. -/
def checked (v : Int) : Result aeneas_soroban_shim.I256 :=
  if MIN ≤ v ∧ v ≤ MAX then ok v else fail .integerOverflow

def from_i128 (_ : aeneas_soroban_shim.Env) (i : Std.I128) : Result aeneas_soroban_shim.I256 :=
  ok (i.val : Int)

/-- `Some` exactly when the value fits `i128`. -/
def to_i128 (v : aeneas_soroban_shim.I256) : Result (Option Std.I128) :=
  ok (IScalar.tryMkOpt .I128 v)

def add (a b : aeneas_soroban_shim.I256) : Result aeneas_soroban_shim.I256 :=
  checked ((a : Int) + b)

def sub (a b : aeneas_soroban_shim.I256) : Result aeneas_soroban_shim.I256 :=
  checked ((a : Int) - b)

def mul (a b : aeneas_soroban_shim.I256) : Result aeneas_soroban_shim.I256 :=
  checked ((a : Int) * b)

def div (a b : aeneas_soroban_shim.I256) : Result aeneas_soroban_shim.I256 :=
  if (b : Int) = 0 then fail .divisionByZero else checked (Int.tdiv a b)

def rem_euclid (a b : aeneas_soroban_shim.I256) : Result aeneas_soroban_shim.I256 :=
  if (b : Int) = 0 then fail .divisionByZero
  else if (a : Int) = MIN ∧ (b : Int) = -1 then fail .integerOverflow
  else ok (Int.emod a b)

def Insts.CoreCmpPartialEqI256.eq (a b : aeneas_soroban_shim.I256) : Result Bool :=
  ok (decide ((a : Int) = b))

def Insts.CoreCmpPartialOrdI256.partial_cmp (a b : aeneas_soroban_shim.I256) :
    Result (Option Ordering) :=
  ok (some (compare (a : Int) b))

end aeneas_soroban_shim.I256

/-! ## Soroban SDK: Address, Vec -/

/-- `Address::clone`: copies the handle. -/
def aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone
    (a : aeneas_soroban_shim.Address) : Result aeneas_soroban_shim.Address :=
  ok a

/-- `Vec::clone`: copies the host handle; the elements are the same. -/
def aeneas_soroban_shim.Vec.Insts.CoreCloneClone.clone {T : Type _}
    (_ : core.clone.Clone T) (v : aeneas_soroban_shim.Vec T) :
    Result (aeneas_soroban_shim.Vec T) :=
  ok v

/-- `Vec::new`: the empty vector. -/
def aeneas_soroban_shim.Vec.new (T : Type _) (_ : aeneas_soroban_shim.Env) :
    Result (aeneas_soroban_shim.Vec T) :=
  ok ([] : List T)

/-- `Vec::push_back`: appends `x` at the back. -/
def aeneas_soroban_shim.Vec.push_back {T : Type _} (v : aeneas_soroban_shim.Vec T) (x : T) :
    Result (aeneas_soroban_shim.Vec T) :=
  ok ((v : List T) ++ [x])

/-- `Vec::iter`: an iterator over all elements, front first. -/
def aeneas_soroban_shim.Vec.iter {T : Type _} (v : aeneas_soroban_shim.Vec T) :
    Result (aeneas_soroban_shim.VecIter T) :=
  ok v

/-- `Iterator::next` on the vector iterator: the next element, front first,
or `None` once every element has been yielded. -/
def aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next {T : Type _}
    (it : aeneas_soroban_shim.VecIter T) :
    Result (Option T × aeneas_soroban_shim.VecIter T) :=
  match (it : List T) with
  | [] => ok (none, ([] : List T))
  | x :: xs => ok (some x, xs)

/-! ## Rust core library (added for the liquidation flow) -/

/-- `i128::saturating_mul`: the exact product clamped to `[i128::MIN, i128::MAX]`. -/
def core.num.I128.saturating_mul (a b : Std.I128) : Result Std.I128 :=
  IScalar.tryMk .I128 (max (-2^127) (min (2^127 - 1) (a.val * b.val)))

/-- `Iterator::all`: calls the predicate on each item front to back and stops
at the first `false`; `true` when every item satisfies it (also when empty).
Returns the iterator in the state where it stopped. -/
def core.iter.traits.iterator.Iterator.all.default
    {Self : Type _} {F : Type _} {Item : Type _}
    (it : core.iter.traits.iterator.Iterator Self Item)
    (fm : core.ops.function.FnMut F Item Bool) (s : Self) (f : F) : Result (Bool × Self) :=
  loop (fun (p : Self × F) => do
      let (o, s1) ← it.next p.1
      match o with
      | none => ok (ControlFlow.done (true, s1))
      | some x => do
        let (b, f1) ← fm.call_mut p.2 x
        if b then ok (ControlFlow.cont (s1, f1)) else ok (ControlFlow.done (false, s1)))
    (s, f)

/-- `Iterator::find`: the first item (front to back) satisfying the
predicate, or `None`; returns the iterator in the state where it stopped. -/
def core.iter.traits.iterator.Iterator.find.default
    {Self : Type _} {P : Type _} {Item : Type _}
    (it : core.iter.traits.iterator.Iterator Self Item)
    (fm : core.ops.function.FnMut P Item Bool) (s : Self) (f : P) :
    Result (Option Item × Self) :=
  loop (fun (p : Self × P) => do
      let (o, s1) ← it.next p.1
      match o with
      | none => ok (ControlFlow.done (none, s1))
      | some x => do
        let (b, f1) ← fm.call_mut p.2 x
        if b then ok (ControlFlow.done (some x, s1)) else ok (ControlFlow.cont (s1, f1)))
    (s, f)

/-! ## Soroban SDK: Address equality, more Vec methods -/

/-- `Address == Address`: equality of the handles (the host compares the
underlying addresses). -/
def aeneas_soroban_shim.Address.Insts.CoreCmpPartialEqAddress.eq
    (a b : aeneas_soroban_shim.Address) : Result Bool :=
  ok (decide (a = b))

/-- `Vec::len`: the number of elements (a `u32`; the host never holds more). -/
def aeneas_soroban_shim.Vec.len {T : Type _} (v : aeneas_soroban_shim.Vec T) : Result Std.U32 :=
  UScalar.tryMk .U32 (v : List T).length

/-- Soroban SDK 28 `Bytes::is_empty` checks whether the typed payload length is zero. -/
@[rust_fun "aeneas_soroban_shim::Bytes::is_empty"]
def aeneas_soroban_shim.Bytes.is_empty (bytes : aeneas_soroban_shim.Bytes) : Result Bool :=
  ok (bytes : List UInt8).isEmpty

/-- `Vec::is_empty`. -/
def aeneas_soroban_shim.Vec.is_empty {T : Type _} (v : aeneas_soroban_shim.Vec T) : Result Bool :=
  ok (v : List T).isEmpty

/-- `Vec::get(i)`: the element at index `i` (0 = front), `None` out of range. -/
def aeneas_soroban_shim.Vec.get {T : Type _} (v : aeneas_soroban_shim.Vec T) (i : Std.U32) :
    Result (Option T) :=
  ok ((v : List T)[i.val]?)

def aeneas_soroban_shim.Vec.get_unchecked {T : Type _}
    (v : aeneas_soroban_shim.Vec T) (i : Std.U32) : Result T :=
  match (v : List T)[i.val]? with
  | some value => ok value
  | none => fail .panic

open Classical in
noncomputable def aeneas_soroban_shim.Vec.contains {T : Type _}
    (v : aeneas_soroban_shim.Vec T) (value : T) : Result Bool :=
  ok (decide (value ∈ (v : List T)))

/-- `Vec::set(i, x)`: replaces the element at index `i`; the host traps when
`i` is out of range. -/
def aeneas_soroban_shim.Vec.set {T : Type _} (v : aeneas_soroban_shim.Vec T) (i : Std.U32) (x : T) :
    Result (aeneas_soroban_shim.Vec T) :=
  if i.val < (v : List T).length then ok (List.set (v : List T) i.val x) else fail .panic

/-- `Vec::remove(i)`: removes the element at index `i`, shifting the later
ones down, and returns `Some(())`; returns `None` and leaves the vector
unchanged when `i` is out of range. -/
def aeneas_soroban_shim.Vec.remove {T : Type _} (v : aeneas_soroban_shim.Vec T) (i : Std.U32) :
    Result (Option Unit × aeneas_soroban_shim.Vec T) :=
  if i.val < (v : List T).length then ok (some (), List.eraseIdx (v : List T) i.val)
  else ok (none, v)

/-- `Vec::append(other)`: appends the elements of `other` at the back. -/
def aeneas_soroban_shim.Vec.append {T : Type _} (v w : aeneas_soroban_shim.Vec T) :
    Result (aeneas_soroban_shim.Vec T) :=
  ok ((v : List T) ++ (w : List T))

/-- `IntoIterator for Vec`: iterates the elements front to back. -/
def aeneas_soroban_shim.Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter
    {T : Type _} (v : aeneas_soroban_shim.Vec T) : Result (aeneas_soroban_shim.VecIter T) :=
  ok v

/-- `IntoIterator for &Vec`: iterates the elements front to back. -/
def Shared0Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter
    {T : Type _} (v : aeneas_soroban_shim.Vec T) : Result (aeneas_soroban_shim.VecIter T) :=
  ok v

/-! ## Soroban SDK: Map

`Map<K, V>` is a list of (key, value) pairs in iteration order
(`TypesExternal.lean`). Keys are compared by equality of their values (the
host compares keys by value; `HubAssetKey` and `Address` keys are plain data),
decided classically. What the proofs use:

* `get k` returns the value of the first entry whose key is `k`, `None` if
  there is none;
* `iter` / `keys` / `len` / `is_empty` read the entry list as it is;
* `set k v` replaces the value of the entry with key `k`, or adds `(k, v)`
  when there is none (keys stay unique).

Not modelled: the host's ascending key order. No theorem depends on the
iteration order, so they hold for the host's order in particular. -/

/-- Cloning an SDK map copies its immutable handle. -/
def aeneas_soroban_shim.Map.Insts.CoreCloneClone.clone {K V : Type _}
    (_ : core.clone.Clone K) (_ : core.clone.Clone V) (map : aeneas_soroban_shim.Map K V) :
    Result (aeneas_soroban_shim.Map K V) := ok map

/-- `Map::new`: the empty map. -/
def aeneas_soroban_shim.Map.new (K : Type _) (V : Type _) (_ : aeneas_soroban_shim.Env) :
    Result (aeneas_soroban_shim.Map K V) :=
  ok ([] : List (K × V))

open Classical in
/-- `Map::get(k)`: the value stored under `k`, or `None`. -/
noncomputable def aeneas_soroban_shim.Map.get {K : Type _} {V : Type _}
    (m : aeneas_soroban_shim.Map K V) (k : K) : Result (Option V) :=
  ok (((m : List (K × V)).find? (fun e => decide (e.1 = k))).map Prod.snd)

open Classical in
/-- `Map::set(k, v)`: stores `v` under `k`, replacing an existing value. -/
noncomputable def aeneas_soroban_shim.Map.set {K : Type _} {V : Type _}
    (m : aeneas_soroban_shim.Map K V) (k : K) (v : V) : Result (aeneas_soroban_shim.Map K V) :=
  if (m : List (K × V)).any (fun e => decide (e.1 = k)) then
    ok ((m : List (K × V)).map (fun e => if e.1 = k then (k, v) else e))
  else ok ((m : List (K × V)) ++ [(k, v)])

open Classical in
/-- `Map::remove(k)`: drops the row for `k` and reports whether it existed. -/
noncomputable def aeneas_soroban_shim.Map.remove {K V : Type _}
    (m : aeneas_soroban_shim.Map K V) (k : K) :
    Result (Option Unit × aeneas_soroban_shim.Map K V) :=
  let entries : List (K × V) := m
  ok (if entries.any (fun e => decide (e.1 = k)) then some () else none,
    entries.filter (fun e => decide (e.1 ≠ k)))

/-- `Map::len`: the number of entries. -/
def aeneas_soroban_shim.Map.len {K : Type _} {V : Type _} (m : aeneas_soroban_shim.Map K V) :
    Result Std.U32 :=
  UScalar.tryMk .U32 (m : List (K × V)).length

/-- `Map::is_empty`. -/
def aeneas_soroban_shim.Map.is_empty {K : Type _} {V : Type _} (m : aeneas_soroban_shim.Map K V) :
    Result Bool :=
  ok (m : List (K × V)).isEmpty

/-- `Map::keys`: the keys, in iteration order. -/
def aeneas_soroban_shim.Map.keys {K : Type _} {V : Type _} (m : aeneas_soroban_shim.Map K V) :
    Result (aeneas_soroban_shim.Vec K) :=
  ok ((m : List (K × V)).map Prod.fst)

/-- `Map::iter`: the (key, value) entries, in iteration order. -/
def aeneas_soroban_shim.Map.iter {K : Type _} {V : Type _} (m : aeneas_soroban_shim.Map K V) :
    Result (aeneas_soroban_shim.VecIter (K × V)) :=
  ok m

/-! ## Controller `Context` and host effects

The extracted `Context` (`controller/src/context.rs`) holds the two caches
the liquidation and risk code reads: `token_prices` (asset → price feed) and
`market_indexes` (hub asset → borrow/supply index). `cached_price` and
`cached_market_index` are extracted from their (production) Rust bodies. The
rest of the host state (oracle prices not yet cached, pool indexes, spoke
configuration and usage, token balances, the pool's books) is represented by
the uninterpreted constants below: a theorem proved with them holds for every
value they could stand for. Functions that only write state the model does
not represent (event buffers, spoke usage, storage) leave the modelled
`Context` unchanged. -/

/-- Decode the supplied Pool index reply for a hub asset. -/
def poolIndex (env : aeneas_soroban_shim.Env) (key : types.HubAssetKey) : types.MarketIndexRaw :=
  let (borrow, supply) := env.readIndex key.hub_id key.asset
  ⟨borrow, supply⟩

/-- The price the aggregator returns for an asset, `None` when it cannot
price it (the fetch then aborts). -/
def oraclePrice (env : aeneas_soroban_shim.Env) (asset : aeneas_soroban_shim.Address) :
    Option types.PriceFeedRaw :=
  (env.readPrice asset).map fun (price, decimals, timestamp) => ⟨price, decimals, timestamp⟩

/-- `external::fetch_market_index` (one-key `fetch_pool_bulk_indexes`): the
pool's current index for the key. -/
def external.fetch_market_index (env : aeneas_soroban_shim.Env) (k : types.HubAssetKey) :
    Result types.MarketIndexRaw :=
  ok (poolIndex env k)

open Classical in
/-- One step of `load_markets` for key `k`: cache the price of `k.asset` from
the oracle if missing (abort if the oracle has none), and the pool index of
`k` if missing. Cached entries are kept. -/
noncomputable def loadOne (ctx : context.Context) (k : types.HubAssetKey) : Result context.Context :=
  let withPrice : Result context.Context :=
    if (ctx.token_prices : List _).any (fun e => decide (e.1 = k.asset)) then ok ctx
    else match oraclePrice ctx.env k.asset with
      | some p => ok { ctx with token_prices := (ctx.token_prices : List _) ++ [(k.asset, p)] }
      | none => fail .panic
  do
    let c ← withPrice
    if (c.market_indexes : List _).any (fun e => decide (e.1 = k)) then ok c
    else ok { c with market_indexes := (c.market_indexes : List _) ++ [(k, poolIndex c.env k)] }

/-- `Context::load_markets`: loads every missing price (by token address) and
every missing index (by hub-asset key) of the keys; aborts if the oracle has
no price for a missing asset. Already cached values are retained. (Production
batches the fetches; the resulting cache is the same.) -/
noncomputable def context.Context.load_markets (ctx : context.Context)
    (keys : aeneas_soroban_shim.Vec types.HubAssetKey) : Result context.Context :=
  (keys : List types.HubAssetKey).foldlM loadOne ctx

/-- The controller's configured pool address. Uninterpreted. -/
opaque poolAddress : aeneas_soroban_shim.Address := 0

/-- `Context::cached_pool_address`: the pool address; the modelled caches are unchanged. -/
def context.Context.cached_pool_address (ctx : context.Context) :
    Result (aeneas_soroban_shim.Address × context.Context) :=
  ok (poolAddress, ctx)

/-- The stored configuration of a spoke as `Context::spoke_config` reads it,
`None` when the call aborts (no such spoke, or the context is bound to
another spoke). Uninterpreted. -/
opaque spokeConfigOf : Std.U32 → Option types.SpokeConfig := fun _ => none

/-- `Context::spoke_config`: the spoke's configuration; aborts if the spoke
does not exist or the context is bound to another spoke. The modelled caches
are unchanged (production touches only the spoke-usage and spoke-config
caches). -/
def context.Context.spoke_config (ctx : context.Context) (spoke : Std.U32) :
    Result (types.SpokeConfig × context.Context) :=
  match spokeConfigOf spoke with
  | some c => ok (c, ctx)
  | none => fail .panic

/-- The full listing returned by a successful cached-listing read. -/
opaque fullSpokeAssetConfig : Std.U32 → types.HubAssetKey → Option types.SpokeAssetConfig

def bpsOfU32 (value : Std.U32) : math.fp.Bps :=
  Std.I128.ofIntCore ((value.val : Int)) (by
    have bound := Std.U32.lt_succ_max value
    change -(2 ^ 127 : Int) ≤ (value.val : Int) ∧ (value.val : Int) < 2 ^ 127
    omega)

/-- The risk fields projected from the same raw listing used for flag checks. -/
def spokeAssetConfig (spoke : Std.U32) (key : types.HubAssetKey) : Option types.AssetConfig :=
  (fullSpokeAssetConfig spoke key).map fun listing =>
    { loan_to_value := bpsOfU32 listing.loan_to_value
      liquidation_threshold := bpsOfU32 listing.liquidation_threshold
      liquidation_bonus := bpsOfU32 listing.liquidation_bonus
      liquidation_fees := bpsOfU32 listing.liquidation_fees
      is_collateralizable := listing.is_collateralizable
      is_borrowable := listing.is_borrowable }

/-- `Context::require_spoke_asset`: the listed config; aborts if unlisted. -/
def context.Context.require_spoke_asset (ctx : context.Context) (spoke : Std.U32)
    (k : types.HubAssetKey) : Result (types.AssetConfig × context.Context) :=
  match spokeAssetConfig spoke k with
  | some c => ok (c, ctx)
  | none => fail .panic

/-- Registry observation behind the Controller's active-hub lookup. -/
opaque activeHub : Std.U32 → Bool

def context.Context.require_hub_active (ctx : context.Context) (hub : Std.U32) :
    Result context.Context :=
  if activeHub hub then ok ctx else fail .assertionFailure

/-- Whether the spoke-usage bookkeeping accepts an exit (it aborts on a
spoke mismatch). Uninterpreted. -/
opaque spokeExitOk : Std.U32 → spoke_usage.UsageSide → types.HubAssetKey → math.fp.Ray → Bool :=
  fun _ _ _ _ => true

/-- `Context::apply_spoke_exit`: updates spoke usage (not modelled) or aborts. -/
def context.Context.apply_spoke_exit (ctx : context.Context) (spoke : Std.U32)
    (side : spoke_usage.UsageSide) (k : types.HubAssetKey) (d : math.fp.Ray) :
    Result context.Context :=
  if spokeExitOk spoke side k d then ok ctx else fail .panic

/-- Entry-side spoke accounting stays external to the extracted debt merge. -/
opaque context.Context.apply_spoke_entry :
    context.Context → Std.U32 → spoke_usage.UsageSide → types.HubAssetKey →
    math.fp.Ray → types.MarketIndexRaw → Std.U32 → Result context.Context

/-- Debt events are projected out of the arithmetic context. -/
def context.Context.record_debt_position_update (ctx : context.Context)
    (_ : events.PositionAction) (_ : types.HubAssetKey) (_ _ : Std.I128)
    (_ : types.DebtPosition) : Result context.Context :=
  ok ctx

/-- `Context::record_supply_position_update`: buffers an event (not modelled). -/
def context.Context.record_supply_position_update (ctx : context.Context)
    (_ : events.PositionAction) (_ : types.HubAssetKey) (_ _ : Std.I128)
    (_ : types.AccountPosition) : Result context.Context :=
  ok ctx

/-- The typed listing read, projecting out the cache and native host costs. -/
def context.Context.cached_spoke_asset (ctx : context.Context) (spoke : Std.U32)
    (key : types.HubAssetKey) : Result (Option types.SpokeAssetConfig × context.Context) :=
  ok (fullSpokeAssetConfig spoke key, ctx)

/-- Whether a cached listing permits a leg under the specified policy. -/
def spokeFlagsAllow (spoke : Std.U32) (key : types.HubAssetKey)
    (policy : positions.FreezePolicy) : Bool :=
  match fullSpokeAssetConfig spoke key with
  | none => true
  | some listing =>
    match policy with
    | .BlockOnEntry => !listing.paused && !listing.frozen
    | .AllowOnExit => !listing.paused
    | .SeizureLeg => !listing.no_seize

/-- The balance increase measured at `to` when `amount` of `asset` is
transferred from `from`. Uninterpreted (any token behaviour). -/
opaque transferReceived : aeneas_soroban_shim.Address → aeneas_soroban_shim.Address →
    aeneas_soroban_shim.Address → Std.I128 → Std.I128 := fun _ _ _ a => a

/-- `common::token::transfer_amount_measured`: aborts unless `amount > 0`;
returns the measured receipt. -/
def payment_legs.transfer_amount_measured (_ : aeneas_soroban_shim.Env)
    (asset src dst : aeneas_soroban_shim.Address) (amount : Std.I128) (_ : errors.GenericError) :
    Result Std.I128 :=
  if 0 < amount.val then ok (transferReceived asset src dst amount) else fail .panic

/-- The Pool child call returns ordered mutations or aborts the caller. -/
opaque external.pool.pool_repay_call : aeneas_soroban_shim.Env →
    aeneas_soroban_shim.Address → aeneas_soroban_shim.Address →
    aeneas_soroban_shim.Vec types.PoolAction →
    Result (aeneas_soroban_shim.Vec types.PoolPositionMutation)

/-- `apply_withdraw_batch`: the pool withdraw call and its application to the
account and the cached indexes. Uninterpreted. -/
opaque positions.apply_withdraw_batch : aeneas_soroban_shim.Env → types.Account →
    aeneas_soroban_shim.Address → positions.WithdrawKind → events.PositionAction →
    aeneas_soroban_shim.Vec types.PoolWithdrawEntry → context.Context →
    Result (aeneas_soroban_shim.Vec types.PoolPositionMutation × types.Account × context.Context)

/-- `pool_seize_positions_call`: the pool call reclassifying fee shares as
revenue. Uninterpreted. -/
opaque external.pool.pool_seize_positions_call : aeneas_soroban_shim.Env →
    aeneas_soroban_shim.Address → aeneas_soroban_shim.Vec types.PoolSeizeEntry → Result Unit

/-- `account::cleanup_account_if_empty` (defined in `account_store`): removes an empty account from
storage. Uninterpreted. -/
opaque account_store.cleanup_account_if_empty : aeneas_soroban_shim.Env → types.Account → Std.U64 →
    Result Unit

/-- Final cleanup effects on Controller ledger rows, the Position NFT,
and the event log at the typed SDK boundary. -/
opaque storage.remove_account_entry :
    aeneas_soroban_shim.Env → Std.U64 → Result Unit
opaque external.position_nft.nft_burn_call :
    aeneas_soroban_shim.Env → aeneas_soroban_shim.Address → Std.U64 → Result Unit
opaque events.CleanBadDebtEvent.publish :
    events.CleanBadDebtEvent → aeneas_soroban_shim.Env → Result Unit

-- Spoke administration effects at the SDK boundary.
opaque storage.increment_spoke_id : aeneas_soroban_shim.Env → Result Std.U32
opaque storage.get_spoke : aeneas_soroban_shim.Env → Std.U32 → Result types.SpokeConfig
opaque storage.set_spoke : aeneas_soroban_shim.Env → Std.U32 → types.SpokeConfig → Result Unit
opaque events.UpdateSpokeEvent.publish : events.UpdateSpokeEvent → aeneas_soroban_shim.Env →
    Result Unit

/-! ## Controller Supply effects

These operations specify the typed boundaries of extraction. Proofs take
their return values as premises. The state transition at each boundary is
supplied by the Soroban integration model.
-/

def aeneas_soroban_shim.Env.Insts.CoreCloneClone.clone (env : aeneas_soroban_shim.Env) :
    Result aeneas_soroban_shim.Env := ok env

/-- Allocation in the extraction's iterator stand-ins takes an empty env. -/
@[rust_fun "aeneas_soroban_shim::empty_env"]
def aeneas_soroban_shim.empty_env : Result aeneas_soroban_shim.Env := ok default

noncomputable def aeneas_soroban_shim.Map.contains_key {K V : Type _}
    (m : aeneas_soroban_shim.Map K V) (key : K) : Result Bool := do
  let value ← aeneas_soroban_shim.Map.get m key
  ok value.isSome

opaque aeneas_soroban_shim.Address.require_auth :
    aeneas_soroban_shim.Address → Result Unit
opaque pausable.when_not_paused : aeneas_soroban_shim.Env → Result Unit
opaque storage.is_flash_loan_ongoing : aeneas_soroban_shim.Env → Result Bool
opaque storage.renew_controller_instance : aeneas_soroban_shim.Env → Result Unit

/-- The SDK observations used in the extracted account loader. Metadata
and owner absence are distinct observations, each reached in source order. -/
opaque storage.try_get_account_meta :
    aeneas_soroban_shim.Env → Std.U64 → Result (Option types.AccountMeta)
opaque storage.protocol.try_get_position_nft :
    aeneas_soroban_shim.Env → Result (Option aeneas_soroban_shim.Address)
opaque external.position_nft.PositionNftClient.try_owner_of :
    external.position_nft.PositionNftClient → Std.U32 → Result
      (core.result.Result (core.result.Result aeneas_soroban_shim.Address
        external.position_nft.ConversionError)
        (core.result.Result aeneas_soroban_shim.Error external.position_nft.InvokeError))
opaque storage.get_supply_positions :
    aeneas_soroban_shim.Env → Std.U64 →
    Result (aeneas_soroban_shim.Map types.HubAssetKey types.AccountPositionRaw)
opaque storage.get_debt_positions :
    aeneas_soroban_shim.Env → Std.U64 →
    Result (aeneas_soroban_shim.Map types.HubAssetKey types.DebtPositionRaw)
/-- SDK effects for the checked Position NFT mint and its Controller metadata write. -/
opaque external.position_nft.PositionNftClient.mint :
    external.position_nft.PositionNftClient → aeneas_soroban_shim.Address → Result Std.U32
opaque storage.set_account_meta :
    aeneas_soroban_shim.Env → Std.U64 → types.AccountMeta → Result Unit
opaque storage.get_position_manager :
    aeneas_soroban_shim.Env → aeneas_soroban_shim.Address →
    Result (Option types.PositionManagerConfig)
opaque storage.get_delegates :
    aeneas_soroban_shim.Env → Std.U64 → aeneas_soroban_shim.Address →
    Result (aeneas_soroban_shim.Vec aeneas_soroban_shim.Address)
opaque account_store.require_mode_match :
    aeneas_soroban_shim.Env → types.Account → types.PositionMode → Result Unit
/-- Existing liquidation receiver lookup, including checked persisted mode. -/
opaque positions.liquidation.load_credit_receiver :
    aeneas_soroban_shim.Env → Std.U64 → types.Account → Std.U64 → Result types.Account
opaque storage.get_position_limits :
    aeneas_soroban_shim.Env → Result types.PositionLimits
/-- The instance read supplies the configured or default floor. -/
opaque storage.get_min_borrow_collateral_usd_wad : aeneas_soroban_shim.Env → Result Std.I128
opaque context.Context.cached_pool_sync_data :
    context.Context → types.HubAssetKey → Result (types.PoolSyncData × context.Context)
opaque context.Context.fetch_prices :
    context.Context → aeneas_soroban_shim.Vec aeneas_soroban_shim.Address → Result context.Context
opaque external.pool.pool_supply_call :
    aeneas_soroban_shim.Env → aeneas_soroban_shim.Address →
    aeneas_soroban_shim.Vec types.PoolSupplyEntry →
    Result (aeneas_soroban_shim.Vec types.PoolPositionMutation)
opaque context.Context.persist_spoke_usage : context.Context → Result context.Context
opaque storage.set_supply_positions :
    aeneas_soroban_shim.Env → Std.U64 → aeneas_soroban_shim.Map
      types.HubAssetKey types.AccountPositionRaw → Result Unit
opaque storage.set_debt_positions :
    aeneas_soroban_shim.Env → Std.U64 → aeneas_soroban_shim.Map
      types.HubAssetKey types.DebtPositionRaw → Result Unit
/-- The SDK supplies the decoded account metadata, NFT owner, and debt map. -/


opaque storage.renew_user_account : aeneas_soroban_shim.Env → Std.U64 → Result Unit
opaque context.Context.emit_position_batch :
    context.Context → Std.U64 → types.Account → Result context.Context

opaque aeneas_soroban_shim.Env.current_contract_address :
    aeneas_soroban_shim.Env → Result aeneas_soroban_shim.Address

def aeneas_soroban_shim.token.Client.new (env : aeneas_soroban_shim.Env)
    (asset : aeneas_soroban_shim.Address) : Result aeneas_soroban_shim.token.Client :=
  ok (env, asset)

/-- Balance observation before the Pool claim. -/
opaque aeneas_soroban_shim.token.Client.balance :
    aeneas_soroban_shim.token.Client → aeneas_soroban_shim.Address → Result Std.I128

/-- Transfer through the token client identified by its environment and asset. -/
opaque aeneas_soroban_shim.token.Client.transfer :
    aeneas_soroban_shim.token.Client → aeneas_soroban_shim.Address →
    aeneas_soroban_shim.Address → Std.I128 → Result Unit

/-- The later balance observation is a separate boundary, after the Pool call. -/
opaque revenue_balance_after_claim :
    aeneas_soroban_shim.Env → aeneas_soroban_shim.Address →
    aeneas_soroban_shim.Address → Result Std.I128

/-- The signed checked difference in Controller `balance_delta_since`.
The two reads refer to different points in the transaction. -/
noncomputable def payment_legs.balance_delta_since (env : aeneas_soroban_shim.Env)
    (asset holder : aeneas_soroban_shim.Address) (before : Std.I128) : Result Std.I128 := do
  let after ← revenue_balance_after_claim env asset holder
  match Std.I128.checked_sub after before with
  | some amount => ok amount
  | none => fail .panic

opaque storage.try_get_accumulator : aeneas_soroban_shim.Env →
    Result (Option aeneas_soroban_shim.Address)
/-- A shared Rust Option borrow exposes its constructor and value unchanged. -/
def core.option.Option.as_ref {T : Type _} (value : Option T) : Result (Option T) := ok value

/-- The SDK router call used when the underlying tokens differ. -/
opaque routed_strategy.swap_tokens :
    aeneas_soroban_shim.Env → aeneas_soroban_shim.Address → aeneas_soroban_shim.Address →
    Std.I128 → aeneas_soroban_shim.Address → aeneas_soroban_shim.Bytes → Result Std.I128

/-- The approved-Blend-pool lookup reads the shared persistent allowlist. -/
opaque migration_inputs.storage.is_blend_pool_approved :
    aeneas_soroban_shim.Env → aeneas_soroban_shim.Address → Result Bool

/-- Typed settlement calls used by the collateral Repay route and close checks. -/
opaque repay_collateral_routes.net_settle_collateral_against_debt
  :
  aeneas_soroban_shim.Env → types.Account → context.Context →
    types.HubAssetKey → Std.I128 → events.PositionAction → Result
    (Std.I128 × types.Account × context.Context)

opaque repay_collateral_routes.execute_withdraw_all
  :
  aeneas_soroban_shim.Env → types.Account → aeneas_soroban_shim.Address →
    context.Context → types.HubAssetKey → Result (types.Account ×
    context.Context)

opaque external.pool.pool_claim_revenue_call :
    aeneas_soroban_shim.Env → aeneas_soroban_shim.Address → types.HubAssetKey →
    Result types.PoolAmountMutation
opaque events.ClaimRevenueEvent.publish : events.ClaimRevenueEvent →
    aeneas_soroban_shim.Env → Result Unit

opaque external.pool.pool_update_indexes_call :
    aeneas_soroban_shim.Env → aeneas_soroban_shim.Address →
    aeneas_soroban_shim.Vec types.HubAssetKey → Result Unit
opaque external.pool.pool_recapitalize_call :
    aeneas_soroban_shim.Env → aeneas_soroban_shim.Address → types.HubAssetKey →
    aeneas_soroban_shim.Address → Std.I128 → Result types.PoolAmountMutation

opaque storage.get_hub :
    aeneas_soroban_shim.Env → Std.U32 → Result (Option types.HubConfig)


/-- Rust's fallible narrowing from u64 to u32. -/
@[rust_fun "core::convert::num::{core::convert::TryFrom<u32, u64, core::num::error::TryFromIntError>}::try_from"]
def U32.Insts.CoreConvertTryFromU64TryFromIntError.try_from (id : Std.U64) :
    Result (core.result.Result Std.U32 core.num.error.TryFromIntError) :=
  core.num.tryFromUScalar .U32 id

@[rust_fun "core::result::{core::result::Result<@T, @E>}::ok"]
def core.result.Result.ok {T E : Type _} : core.result.Result T E → Result (Option T)
  | .Ok value => Aeneas.Std.Result.ok (some value)
  | .Err _ => Aeneas.Std.Result.ok none

-- Dispatch boundaries after the generated public pause checks.
opaque external.pool.pool_borrow_call :
    aeneas_soroban_shim.Env → aeneas_soroban_shim.Address → aeneas_soroban_shim.Address →
    aeneas_soroban_shim.Vec types.PoolBorrowEntry →
    Result (aeneas_soroban_shim.Vec types.PoolPositionMutation)

/-- Typed child effects reached by the source swap operations. -/
opaque routed_swap_effects.withdraw_collateral_to_controller
  :
  aeneas_soroban_shim.Env → types.Account → context.Context →
    routed_swap_effects.StrategyWithdraw → Result (Std.I128 × types.Account
    × context.Context)

/-- The production LTV restamp before the extracted post-Pool solvency checks. -/
opaque risk.restamp_listed_supply_ltv :
    context.Context → types.Account → Result (Bool × context.Context × types.Account)

/-! ## Market administration typed effects -/

def aeneas_soroban_shim.Env.storage (env : aeneas_soroban_shim.Env) :
    Result aeneas_soroban_shim.Storage := ok env

def aeneas_soroban_shim.Storage.instance (storage : aeneas_soroban_shim.Storage) :
    Result aeneas_soroban_shim.Instance := ok storage

/-- Typed result of the SDK instance read and conversion. -/
opaque aeneas_soroban_shim.Instance.get {K : Type _} (V : Type _) :
    aeneas_soroban_shim.Instance → K → Result (Option V)

def aeneas_soroban_shim.Vec.from_array {T : Type _} {N : Std.Usize}
    (_ : aeneas_soroban_shim.Env) (items : Array T N) :
    Result (aeneas_soroban_shim.Vec T) := ok items.val

opaque storage.try_get_pool :
    aeneas_soroban_shim.Env → Result (Option aeneas_soroban_shim.Address)

opaque external.pool.pool_create_market_call :
    aeneas_soroban_shim.Env → aeneas_soroban_shim.Address → Std.U32 →
    types.MarketParamsRaw → Result Unit

opaque external.pool.pool_update_params_call :
    aeneas_soroban_shim.Env → aeneas_soroban_shim.Address →
    types.HubAssetKey → types.InterestRateModel → Result Unit

opaque events.CreateMarketEvent.publish :
    events.CreateMarketEvent → aeneas_soroban_shim.Env → Result Unit

opaque events.UpdateMarketParamsEvent.publish :
    events.UpdateMarketParamsEvent → aeneas_soroban_shim.Env → Result Unit


/-! ## Controller flash loan typed effects -/

opaque aeneas_soroban_shim.Address.executable :
    aeneas_soroban_shim.Address → Result (Option aeneas_soroban_shim.Executable)

opaque storage.set_flash_loan_ongoing : aeneas_soroban_shim.Env → Bool → Result Unit

opaque external.pool.pool_flash_loan_call :
    aeneas_soroban_shim.Env → aeneas_soroban_shim.Address → types.HubAssetKey →
    aeneas_soroban_shim.Address → aeneas_soroban_shim.Address → Std.I128 →
    aeneas_soroban_shim.Bytes → Result Std.I128

opaque events.FlashLoanEvent.publish :
    events.FlashLoanEvent → aeneas_soroban_shim.Env → Result Unit

opaque events.LiquidationEvent.publish :
    events.LiquidationEvent → aeneas_soroban_shim.Env → Result Unit

/-- Resets the production spoke cache fields omitted by this projection. -/
def context.Context.reset_spoke_context (ctx : context.Context) : Result context.Context :=
  ok ctx

/-! ## Full Flash Position typed effects -/

opaque events.FlashPositionEvent.publish :
    events.FlashPositionEvent → aeneas_soroban_shim.Env → Result Unit

opaque flash_position.invoke_receiver (_ : aeneas_soroban_shim.Env)
    (_receiver _caller : aeneas_soroban_shim.Address) (_ : Std.U64)
    (_asset : aeneas_soroban_shim.Address) (_amount _received : Std.I128)
    (_controller : aeneas_soroban_shim.Address) (_ : aeneas_soroban_shim.Bytes) : Result Unit

opaque strategies.borrow_into_controller :
    aeneas_soroban_shim.Env → types.Account → types.HubAssetKey → Std.I128 →
    Bool → events.PositionAction → context.Context → Result (Std.I128 × types.Account × context.Context)

/-- The SDK iterator remains lazy: constructing map performs no reads. -/
def core.iter.traits.iterator.Iterator.map.default {I : Type _} {F : Type _} {T : Type _} {U : Type _}
    (_ : core.iter.traits.iterator.Iterator I T) (_ : core.ops.function.FnMut F T U)
    (iter : I) (mapper : F) : Result (core.iter.adapters.map.Map I F) :=
  ok ⟨iter, mapper⟩

/-- Each next reads one underlying item and runs the mapper only on Some. -/
def core.iter.adapters.map.Map.Insts.CoreIterTraitsIteratorIterator.next {I : Type _} {F : Type _} {T : Type _} {U : Type _}
    (iter : core.iter.traits.iterator.Iterator I T)
    (mapper : core.ops.function.FnMut F T U) (state : core.iter.adapters.map.Map I F) :
    Result (Option U × core.iter.adapters.map.Map I F) := do
  let (item, tail) ← iter.next state.iter
  match item with
  | none => ok (none, ⟨tail, state.f⟩)
  | some item =>
    let (value, nextMapper) ← mapper.call_mut state.f item
    ok (some value, ⟨tail, nextMapper⟩)

opaque events.InitialMultiplyPaymentEvent.publish :
    events.InitialMultiplyPaymentEvent → aeneas_soroban_shim.Env → Result Unit

/-! ## Controller Blend migration typed effects -/

/-- Token reads refer to distinct source points around Blend calls. -/
opaque migration_observations.observe_balance :
    aeneas_soroban_shim.Env → aeneas_soroban_shim.Address →
    aeneas_soroban_shim.Address → migration_observations.BalanceStage → Result Std.I128

opaque storage.is_blend_pool_approved :
    aeneas_soroban_shim.Env → aeneas_soroban_shim.Address → Result Bool

opaque external.blend.blend_repay_all :
    aeneas_soroban_shim.Env → aeneas_soroban_shim.Address →
    aeneas_soroban_shim.Address → aeneas_soroban_shim.Vec (aeneas_soroban_shim.Address × Std.I128) →
    Result Unit

opaque external.blend.blend_sweep_all :
    aeneas_soroban_shim.Env → aeneas_soroban_shim.Address →
    aeneas_soroban_shim.Address → aeneas_soroban_shim.Vec aeneas_soroban_shim.Address →
    aeneas_soroban_shim.Vec aeneas_soroban_shim.Address → Result Unit

opaque events.BlendMigrationEvent.publish :
    events.BlendMigrationEvent → aeneas_soroban_shim.Env → Result Unit

/-- Iterator construction invokes IntoIterator but reads neither input yet. -/
def core.iter.traits.iterator.Iterator.chain.default {A U T B : Type _}
    (_ : core.iter.traits.iterator.Iterator A T) (rhs : core.iter.traits.collect.IntoIterator U T B)
    (first : A) (second : U) : Result (core.iter.adapters.chain.Chain A B) := do
  let second ← rhs.into_iter second
  ok (some first, second)

/-- Iterates the first sequence to exhaustion before polling the second. -/
def core.iter.adapters.chain.Chain.Insts.CoreIterTraitsIteratorIterator.next {A B T : Type _}
    (first : core.iter.traits.iterator.Iterator A T)
    (second : core.iter.traits.iterator.Iterator B T)
    (state : core.iter.adapters.chain.Chain A B) :
    Result (Option T × core.iter.adapters.chain.Chain A B) := do
  let (front, back) := state
  let item ← match front with
    | none => ok none
    | some iter => do
      let (item, tail) ← first.next iter
      ok (item.map (fun value => (value, tail)))
  match item with
  | some (value, tail) => ok (some value, some tail, back)
  | none => do
    let (value, tail) ← second.next back
    ok (value, none, tail)
