import ControllerSupplyHost
import ControllerAeneas.Proofs.EntryGates
import ControllerAeneas.Proofs.SupplyIsolation

namespace LendingVerification.ControllerSupplyMarkets

open Aeneas.Std SorobanLean.Host ControllerSupplyHost
open SorobanLean.Wasm (Trap)
open PoolSupplyHost (PoolRowsPreserved LinkedCallPreservesPoolRows exceptSucceeded except_foldlM_preserves)

private def field (value : RuntimeVal) (label : String) : Option RuntimeVal :=
  match value with
  | .map entries => (entries.find? fun entry => entry.1 == .symbol label.toUTF8).map Prod.snd
  | _ => none

def boolField (value : RuntimeVal) (label : String) : Except Trap Bool :=
  match field value label with
  | some (.bool answer) => .ok answer
  | _ => .error .typeMismatch

def configKey (label : String) (id : U32) : RuntimeVal :=
  .vector [.symbol label.toUTF8, .u32 id.bv]

private def readShared (ctx : GuestLedger.Context) (store : GuestLedger.Store)
    (key : RuntimeVal) :=
  readPersistent ctx store key 518400 3110400

/-- Identify new positions in the admitted batch's first-seen market order.
The aggregation theorem provides uniqueness of the market keys. -/
def newSupplyMarkets (address : Nat → RuntimeVal) (account : ExistingSupplyAccount)
    (rows : List Payment) : Except Trap (List Payment) :=
  rows.filterM fun (key, _) => do
    let present ← (MapModel.has GuestMap.compareKey account.positions
      (positionKey address ⟨key.hub_id, key.asset⟩)).mapError GuestObjects.mapError
    return !present

def supplyPositionLimit (limit : U32) (current added : Nat) : Except Trap Unit :=
  match ControllerAeneas.Proofs.PositionLimits.slotLimitOutcome limit current added with
  | .admitted => .ok ()
  | .overflow => .error (.hostError 0 33)
  | .exceedsLimit => .error (.hostError 0 109)

theorem existing_positions_remain_usable (limit : U32) (current : Nat) :
    supplyPositionLimit limit current 0 = .ok () := rfl

theorem new_positions_respect_limit {limit current added}
    (new : 0 < added) (success : supplyPositionLimit limit current added = .ok ()) :
    current + added ≤ limit.val := by
  by_contra exceeds
  have above := Nat.lt_of_not_ge exceeds
  unfold supplyPositionLimit ControllerAeneas.Proofs.PositionLimits.slotLimitOutcome at success
  rw [ite_eq_right (Nat.ne_of_gt new), ite_eq_left above] at success
  by_cases overflow : 2 ^ 32 ≤ current + added
  · rw [ite_eq_left overflow] at success
    cases success
  · rw [ite_eq_right overflow] at success
    cases success

/-- Markets checked by the whole-unit isolation rule. With exactly one
existing position the Controller appends it after all new markets. -/
def isolationMarkets (existing fresh : List RuntimeVal) : List RuntimeVal :=
  ControllerAeneas.Proofs.SupplyIsolation.isolationPlan existing fresh

/-- The order of the Controller's three listing flags. -/
def supplyListingFlags (paused frozen collateralizable : Bool) : Except Trap Unit :=
  if paused then .error (.hostError 0 315)
  else if frozen then .error (.hostError 0 316)
  else if !collateralizable then .error (.hostError 0 104)
  else .ok ()

theorem supply_listing_flags_exact (paused frozen collateralizable : Bool) :
    supplyListingFlags paused frozen collateralizable = .ok () ↔
      paused = false ∧ frozen = false ∧ collateralizable = true := by
  cases paused <;> cases frozen <;> cases collateralizable <;> decide

private def checkListingHub (ctx : GuestLedger.Context) (store : GuestLedger.Store)
    (hubId : U32) (cached : Bool) : Except Trap GuestLedger.Store :=
  if cached then .ok store else do
    let (hub, next) ← readShared ctx store (configKey "Hub" hubId)
    let some config := hub | throw (.hostError 0 43)
    unless ← boolField config "is_active" do throw (.hostError 0 43)
    return next

private def checkListingSpoke (ctx : GuestLedger.Context) (store : GuestLedger.Store)
    (spoke : U32) (cached : Bool) : Except Trap GuestLedger.Store :=
  if cached then .ok store else do
    let (loaded, next) ← readShared ctx store (configKey "Spoke" spoke)
    let some config := loaded | throw (.hostError 0 300)
    if ← boolField config "is_deprecated" then throw (.hostError 0 301)
    return next

private def supplyListingGuard (listing : RuntimeVal) : Except Trap Unit := do
  supplyListingFlags (← boolField listing "paused") (← boolField listing "frozen")
    (← boolField listing "is_collateralizable")

private def checkListings (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (spoke : U32) (store : GuestLedger.Store) (rows : List Payment)
    (hubs : List U32 := []) (spokeLoaded : Bool := false) : Except Trap GuestLedger.Store := do
  match rows with
  | [] => return store
  | (key, _) :: rest =>
    let withHub ← checkListingHub ctx store key.hub_id (hubs.contains key.hub_id)
    let withSpoke ← checkListingSpoke ctx withHub spoke spokeLoaded
    let (listed, withListing) ← readShared ctx withSpoke
      (spokeAssetKey address spoke ⟨key.hub_id, key.asset⟩)
    let some listing := listed | throw (.hostError 0 307)
    supplyListingGuard listing
    checkListings ctx address spoke withListing rest (key.hub_id :: hubs) true

/-- After the linked SDK reads the active hub and spoke and obtains the
listing from storage, a failed flag check stops the scan at that market.
The source result uses the same decoded fields. -/
theorem linked_supply_listing_step
    {ctx address spoke store key amount rest hubs spokeLoaded withHub withSpoke withListing
      env cache config asset listing paused frozen}
    (hubRead : checkListingHub ctx store key.hub_id (hubs.contains key.hub_id) = .ok withHub)
    (spokeRead : checkListingSpoke ctx withHub spoke spokeLoaded = .ok withSpoke)
    (read : readShared ctx withSpoke (spokeAssetKey address spoke ⟨key.hub_id, key.asset⟩) =
      .ok (some listing, withListing))
    (hub : activeHub key.hub_id = true)
    (sourceSpoke : spokeConfigOf spoke = some config)
    (current : config.is_deprecated = false)
    (sourceAsset : spokeAssetConfig spoke key = some asset)
    (pausedRead : boolField listing "paused" = .ok paused)
    (frozenRead : boolField listing "frozen" = .ok frozen)
    (collateralRead : boolField listing "is_collateralizable" = .ok asset.is_collateralizable)
    (flags : spokeFlagsAllow spoke key .BlockOnEntry = !(paused || frozen)) :
    checkListings ctx address spoke store ((key, amount) :: rest) hubs spokeLoaded =
      (supplyListingFlags paused frozen asset.is_collateralizable >>= fun _ =>
        checkListings ctx address spoke withListing rest (key.hub_id :: hubs) true) ∧
    controller_aeneas.positions.require_can_supply env cache spoke key =
      match supplyListingFlags paused frozen asset.is_collateralizable with
      | .ok _ => Result.ok cache
      | .error (.hostError 0 104) => Result.fail .assertionFailure
      | .error _ => Result.fail .assertionFailure := by
  have decoded : supplyListingGuard listing = supplyListingFlags paused frozen asset.is_collateralizable := by
    simp [supplyListingGuard, pausedRead, frozenRead, collateralRead, Bind.bind, Except.bind]
  refine ⟨?_, ?_⟩
  · rw [checkListings]
    simp only [hubRead, spokeRead, read, decoded, Bind.bind, Except.bind]
  · rw [ControllerAeneas.Proofs.EntryGates.supply_listing_from_observations hub sourceSpoke current sourceAsset]
    cases paused <;> cases frozen <;> cases asset.is_collateralizable <;>
      simp [flags, supplyListingFlags]

def supplyPriceAssets (account : ExistingSupplyAccount) (fresh : List Payment) : List Nat :=
  if account.debts.isEmpty then [] else (fresh.map fun row => row.1.asset).eraseDups

theorem debt_free_supply_skips_prices {account fresh} (free : account.debts = []) :
    supplyPriceAssets account fresh = [] := by
  simp [supplyPriceAssets, free]

private def priceKey (asset : RuntimeVal) : RuntimeVal :=
  .vector [.symbol "Token".toUTF8, asset]

private abbrev LinkedCall :=
  GuestCall.Request → GuestLedger.State → Except Trap (RuntimeVal × GuestLedger.State)

/-- Decode the exact quote returned for an asset in the aggregator reply. -/
def decodeSupplyPrice (address : Nat → RuntimeVal) (quotes : List (RuntimeVal × RuntimeVal))
    (asset : Nat) : Except Trap (Nat × controller_aeneas.types.PriceFeedRaw) := do
  let rows : GuestMap.Entries := quotes.map fun (key, value) =>
    (⟨key, none⟩, ⟨value, none⟩)
  let row ← (MapModel.get GuestMap.compareKey rows ⟨priceKey (address asset), none⟩).mapError fun
    | .missingValue => .hostError 0 216
    | error => GuestObjects.mapError error
  let .map [(.symbol decimalsField, .u32 decimals), (.symbol priceField, .int128 .signed price),
      (.symbol timeField, .u64 time)] := row.value | throw .typeMismatch
  unless decimalsField == "asset_decimals".toUTF8 && priceField == "price_wad".toUTF8 &&
    timeField == "timestamp".toUTF8 do throw .typeMismatch
  return (asset, ⟨⟨price⟩, ⟨decimals⟩, ⟨time⟩⟩)

private theorem decoded_supply_price_key {address quotes asset row}
    (read : decodeSupplyPrice address quotes asset = .ok row) : asset = row.1 := by
  unfold decodeSupplyPrice at read
  obtain ⟨_, _, read⟩ := exceptSucceeded read
  split at read
  · split at read
    · exact congrArg Prod.fst (Except.ok.inj read)
    · contradiction
  · contradiction

/-- Read the prices for the requested token keys from the configured aggregator.
The same decoded prices are carried into the later risk check. -/
def fetchSupplyPrices (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (call : LinkedCall) (state : GuestLedger.State) (assets : List Nat) :
    Except Trap (List (Nat × controller_aeneas.types.PriceFeedRaw) × GuestLedger.State) := do
  if assets.isEmpty then return ([], state)
  let .contractAddress aggregator ← instanceValue ctx (GuestLedger.commitStorageFrame state.store)
    "PriceAggregator" 27 | throw .typeMismatch
  let keys := assets.map (priceKey ∘ address)
  let (result, next) ← call ⟨aggregator, "prices", [.vector keys]⟩ state
  let .map quotes := result | throw .typeMismatch
  let prices ← assets.mapM (decodeSupplyPrice address quotes)
  return (prices, next)

private theorem mapped_keys {read : α → Except ε β} {inputs : List α} {outputs : List β}
    (inputKey : α → κ) (outputKey : β → κ)
    (key : ∀ input output, read input = .ok output → outputKey output = inputKey input)
    (ran : inputs.mapM read = .ok outputs) :
    outputs.map outputKey = inputs.map inputKey := by
  induction inputs generalizing outputs with
  | nil =>
    change Except.ok [] = .ok outputs at ran
    cases ran
    rfl
  | cons input rest ih =>
    rw [List.mapM_cons] at ran
    obtain ⟨output, first, ran⟩ := exceptSucceeded ran
    obtain ⟨more, tail, ran⟩ := exceptSucceeded ran
    change Except.ok (output :: more) = .ok outputs at ran
    obtain rfl := Except.ok.inj ran
    rw [List.map_cons, List.map_cons, key input output first, ih tail]

/-- Every requested key occurs in the decoded price cache in request order. -/
theorem fetched_supply_price_keys {ctx address call state assets prices after}
    (fetched : fetchSupplyPrices ctx address call state assets = .ok (prices, after)) :
    prices.map Prod.fst = assets := by
  unfold fetchSupplyPrices at fetched
  split at fetched
  · rename_i empty
    cases fetched
    simpa using (List.isEmpty_iff.mp empty).symm
  · obtain ⟨_, _, fetched⟩ := exceptSucceeded fetched
    split at fetched
    · obtain ⟨⟨_, _⟩, _, fetched⟩ := exceptSucceeded fetched
      dsimp only at fetched
      split at fetched
      · obtain ⟨_, decoded, done⟩ := exceptSucceeded fetched
        simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
        rw [← done.1]
        refine (mapped_keys id Prod.fst ?_ decoded).trans (List.map_id _)
        intro _ _ read
        exact (decoded_supply_price_key read).symm
      · contradiction
    · contradiction

private theorem supply_prices_preserve
    {ctx address call before assets prices after} {rel : GuestLedger.State → GuestLedger.State → Prop}
    (refl : ∀ state, rel state state)
    (linked : ∀ request input reply output, request.functionName = "prices" →
      call request input = .ok (reply, output) → rel input output)
    (fetched : fetchSupplyPrices ctx address call before assets = .ok (prices, after)) :
    rel before after := by
  unfold fetchSupplyPrices at fetched
  split at fetched
  · cases fetched
    exact refl _
  · obtain ⟨_, _, fetched⟩ := exceptSucceeded fetched
    split at fetched
    · obtain ⟨⟨_, next⟩, called, fetched⟩ := exceptSucceeded fetched
      dsimp only at fetched
      split at fetched
      · obtain ⟨_, _, done⟩ := exceptSucceeded fetched
        simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
        rw [← done.2]
        exact linked _ _ _ _ rfl called
      · contradiction
    · contradiction

private theorem supply_prices_preserve_pool_rows {ctx pool address call before assets prices after}
    (linked : LinkedCallPreservesPoolRows pool address call)
    (fetched : fetchSupplyPrices ctx address call before assets = .ok (prices, after)) :
    PoolRowsPreserved pool address before after :=
  supply_prices_preserve (fun _ _ => ⟨rfl, rfl⟩)
    (fun request input reply output prices => linked request input reply output (Or.inl prices)) fetched

theorem empty_price_request_keeps_state {ctx address call state} :
    fetchSupplyPrices ctx address call state [] = .ok ([], state) := rfl

theorem supply_price_failure_from_configured_aggregator
    {ctx address call state assets aggregator error}
    (requested : assets ≠ [])
    (configured : instanceValue ctx (GuestLedger.commitStorageFrame state.store)
      "PriceAggregator" 27 = .ok (.contractAddress aggregator))
    (rejected : call ⟨aggregator, "prices", [.vector (assets.map (priceKey ∘ address))]⟩ state = .error error) :
    fetchSupplyPrices ctx address call state assets = .error error := by
  simp [fetchSupplyPrices, requested, configured, rejected, Bind.bind, Except.bind]

/-- Decode the Pool response at the position of the requested market. -/
def decodeSupplyRiskIndex (values : List RuntimeVal) (requested : (U32 × Nat) × Nat) :
    Except Trap (controller_aeneas.types.HubAssetKey × controller_aeneas.types.MarketIndexRaw) := do
  let ((hub, asset), offset) := requested
  let some value := values[offset]? | throw (.hostError 4 1)
  let some index := PoolSupplyHost.decodeMarketIndex value | throw .typeMismatch
  return (⟨hub, asset⟩, ⟨index.borrow_index, index.supply_index⟩)

private theorem decoded_supply_risk_index_key {values hub asset offset row}
    (read : decodeSupplyRiskIndex values ((hub, asset), offset) = .ok row) :
    (⟨hub, asset⟩ : controller_aeneas.types.HubAssetKey) = row.1 := by
  dsimp only [decodeSupplyRiskIndex] at read
  split at read
  · split at read
    · exact congrArg Prod.fst (Except.ok.inj read)
    · contradiction
  · contradiction

/-- Read only the uncached Pool indices in portfolio order. -/
def loadSupplyRiskIndexes (controller pool : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat) : RiskMarketLoader := fun markets cache state => do
  let keys := ((markets.map fun key => (key.hub_id, key.asset)).filter fun (hub, asset) =>
    !(cache.market_indexes.any fun row => row.1.hub_id == hub && row.1.asset == asset)).eraseDups
  if keys.isEmpty then return (cache, state)
  checkConfiguredPool controller pool (GuestLedger.commitStorageFrame state.store)
  let args := .vector (keys.map fun (hub, asset) => (positionKey address ⟨hub, asset⟩).value)
  let (result, next) ← PoolSupplyHost.invokeBulkIndexes pool info address addressId state args
  let .vector values := result | throw .typeMismatch
  let rows ← keys.zipIdx.mapM (decodeSupplyRiskIndex values)
  return ({ cache with market_indexes := cache.market_indexes ++ rows }, next)

/-- Controller loads uncached token prices first and then uncached Pool
indices. The current and prior mutation indices are already cached. -/
def loadSupplyRiskMarkets (controller pool : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat) (call : LinkedCall) : RiskMarketLoader := fun markets cache state => do
  let assets := ((markets.map (·.asset)).filter fun asset =>
    !(cache.token_prices.any fun row => row.1 == asset)).eraseDups
  let (prices, priced) ← fetchSupplyPrices controller address call state assets
  loadSupplyRiskIndexes controller pool info address addressId markets
    { cache with token_prices := cache.token_prices ++ prices } priced

/-- The actual batch of oracle asset keys missing from the incoming cache. -/
def coldSupplyPriceAssets (markets : List controller_aeneas.types.HubAssetKey)
    (cache : controller_aeneas.context.Context) : List Nat :=
  ((markets.map (·.asset)).filter fun asset =>
    !(cache.token_prices.any fun row => row.1 == asset)).eraseDups

/-- The actual batch of Pool market keys missing from the incoming cache. -/
def coldSupplyIndexKeys (markets : List controller_aeneas.types.HubAssetKey)
    (cache : controller_aeneas.context.Context) : List (U32 × Nat) :=
  ((markets.map fun key => (key.hub_id, key.asset)).filter fun (hub, asset) =>
    !(cache.market_indexes.any fun row => row.1.hub_id == hub && row.1.asset == asset)).eraseDups

private theorem fetch_supply_price_rows {ctx address call before assets rows after}
    (ran : fetchSupplyPrices ctx address call before assets = .ok (rows, after)) :
    rows = [] ∨ ∃ aggregator quotes,
      instanceValue ctx (GuestLedger.commitStorageFrame before.store) "PriceAggregator" 27 =
        .ok (.contractAddress aggregator) ∧
      call ⟨aggregator, "prices", [.vector (assets.map (priceKey ∘ address))]⟩ before =
        .ok (.map quotes, after) ∧
      assets.mapM (decodeSupplyPrice address quotes) = .ok rows := by
  unfold fetchSupplyPrices at ran
  split at ran
  · cases ran
    exact Or.inl rfl
  · obtain ⟨_, configured, rest⟩ := exceptSucceeded ran
    split at rest
    · obtain ⟨⟨_, _⟩, called, rest⟩ := exceptSucceeded rest
      dsimp only at rest
      split at rest
      · obtain ⟨_, decoded, done⟩ := exceptSucceeded rest
        simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
        obtain ⟨rfl, rfl⟩ := done
        exact Or.inr ⟨_, _, configured, called, decoded⟩
      · contradiction
    · contradiction

private theorem load_supply_risk_index_rows
    {controller pool info address addressId markets cache before loaded after}
    (ran : loadSupplyRiskIndexes controller pool info address addressId markets cache before =
      .ok (loaded, after)) :
    loaded.token_prices = cache.token_prices ∧
    ∃ rows, loaded.market_indexes = cache.market_indexes ++ rows ∧
      (rows = [] ∨ ∃ values,
        PoolSupplyHost.invokeBulkIndexes pool info address addressId before
          (.vector ((coldSupplyIndexKeys markets cache).map fun (hub, asset) =>
            (positionKey address ⟨hub, asset⟩).value)) = .ok (.vector values, after) ∧
        (coldSupplyIndexKeys markets cache).zipIdx.mapM (decodeSupplyRiskIndex values) = .ok rows) := by
  unfold loadSupplyRiskIndexes at ran
  dsimp only at ran
  split at ran
  · cases ran
    exact ⟨rfl, [], by simp, Or.inl rfl⟩
  · obtain ⟨_, _, ran⟩ := exceptSucceeded ran
    obtain ⟨⟨_, _⟩, called, ran⟩ := exceptSucceeded ran
    dsimp only at ran
    split at ran
    · obtain ⟨_, decoded, done⟩ := exceptSucceeded ran
      simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
      obtain ⟨rfl, rfl⟩ := done
      exact ⟨rfl, _, rfl, Or.inr ⟨_, called, decoded⟩⟩
    · contradiction

private theorem read_of_mapped_row {read : α → Except ε β} {inputs : List α} {outputs : List β}
    (ran : inputs.mapM read = .ok outputs) {row : β} (member : row ∈ outputs) :
    ∃ input ∈ inputs, read input = .ok row := by
  induction inputs generalizing outputs with
  | nil =>
    change Except.ok [] = .ok outputs at ran
    cases ran
    simp at member
  | cons input rest ih =>
    rw [List.mapM_cons] at ran
    obtain ⟨_, first, ran⟩ := exceptSucceeded ran
    obtain ⟨_, tail, ran⟩ := exceptSucceeded ran
    have output := Except.ok.inj ran
    rw [← output, List.mem_cons] at member
    rcases member with rowFirst | later
    · exact ⟨input, List.mem_cons_self .., rowFirst ▸ first⟩
    · obtain ⟨x, selected, matched⟩ := ih tail later
      exact ⟨x, List.mem_cons_of_mem _ selected, matched⟩

local notation "lookup" => ControllerAeneas.Proofs.mapLookup

private theorem lookup_appended {K V : Type} (before extra : List (K × V)) (key : K) :
    lookup (before ++ extra) key = (lookup before key).or (lookup extra key) := by
  classical
  simp only [ControllerAeneas.Proofs.mapLookup, List.find?_append]
  cases before.find? (fun row => decide (row.1 = key)) <;> rfl

private theorem lookup_value_member {K V : Type} {rows : List (K × V)} {key : K} {value : V}
    (looked : lookup rows key = some value) : (key, value) ∈ rows := by
  classical
  unfold ControllerAeneas.Proofs.mapLookup at looked
  cases found : rows.find? (fun row => decide (row.1 = key)) with
  | none => simp [found] at looked
  | some row =>
    have same := List.find?_some found
    have keyEq : row.1 = key := of_decide_eq_true same
    have valueEq : row.2 = value := by simpa [found] using looked
    have member := List.mem_of_find?_eq_some found
    rcases row with ⟨rowKey, rowValue⟩
    change rowKey = key at keyEq
    change rowValue = value at valueEq
    subst rowKey
    subst rowValue
    exact member

/-- Value observers for a successful linked risk load. Cold observations
refer to the actual child reply, and warm observations preserve the old value. -/
structure SupplyRiskMarketLookups (controller pool : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat) (call : LinkedCall)
    (markets : List controller_aeneas.types.HubAssetKey)
    (cache loaded : controller_aeneas.context.Context)
    (before after : GuestLedger.State) : Prop where
  warmPrice : ∀ asset feed, lookup cache.token_prices asset = some feed →
    lookup loaded.token_prices asset = some feed
  warmIndex : ∀ market index, lookup cache.market_indexes market = some index →
    lookup loaded.market_indexes market = some index
  coldPrice : ∀ asset feed, lookup cache.token_prices asset = none →
    lookup loaded.token_prices asset = some feed →
    ∃ aggregator quotes priced,
      instanceValue controller (GuestLedger.commitStorageFrame before.store) "PriceAggregator" 27 =
        .ok (.contractAddress aggregator) ∧
      call ⟨aggregator, "prices", [.vector ((coldSupplyPriceAssets markets cache).map (priceKey ∘ address))]⟩
        before = .ok (.map quotes, priced) ∧
      asset ∈ coldSupplyPriceAssets markets cache ∧ decodeSupplyPrice address quotes asset = .ok (asset, feed)
  coldIndex : ∀ market index, lookup cache.market_indexes market = none →
    lookup loaded.market_indexes market = some index →
    ∃ values priced offset,
      PoolSupplyHost.invokeBulkIndexes pool info address addressId priced
        (.vector ((coldSupplyIndexKeys markets cache).map fun (hub, asset) =>
          (positionKey address ⟨hub, asset⟩).value)) = .ok (.vector values, after) ∧
      ((market.hub_id, market.asset), offset) ∈ (coldSupplyIndexKeys markets cache).zipIdx ∧
      decodeSupplyRiskIndex values ((market.hub_id, market.asset), offset) = .ok (market, index)

theorem loaded_supply_risk_market_lookups
    {controller pool info address addressId call markets cache before loaded after}
    (ran : loadSupplyRiskMarkets controller pool info address addressId call markets cache before =
      .ok (loaded, after)) :
    SupplyRiskMarketLookups controller pool info address addressId call markets cache loaded before after := by
  unfold loadSupplyRiskMarkets at ran
  obtain ⟨⟨prices, priced⟩, fetched, indexed⟩ := exceptSucceeded ran
  obtain ⟨priceRows, rows, indexRows, indexReply⟩ := load_supply_risk_index_rows indexed
  change loaded.token_prices = cache.token_prices ++ prices at priceRows
  change loaded.market_indexes = cache.market_indexes ++ rows at indexRows
  change fetchSupplyPrices controller address call before (coldSupplyPriceAssets markets cache) =
    .ok (prices, priced) at fetched
  constructor
  · intro asset feed warm
    rw [priceRows, lookup_appended, warm]
    rfl
  · intro market index warm
    rw [indexRows, lookup_appended, warm]
    rfl
  · intro asset feed missing found
    rw [priceRows, lookup_appended, missing] at found
    have member := lookup_value_member (show lookup prices asset = some feed from found)
    rcases fetch_supply_price_rows fetched with empty | ⟨aggregator, quotes, configured, called, decoded⟩
    · simp [empty] at member
    obtain ⟨inputAsset, requested, read⟩ := read_of_mapped_row decoded member
    have same : inputAsset = asset := decoded_supply_price_key read
    subst inputAsset
    exact ⟨aggregator, quotes, priced, configured, called, requested, read⟩
  · intro market index missing found
    rw [indexRows, lookup_appended, missing] at found
    have member := lookup_value_member (show lookup rows market = some index from found)
    rcases indexReply with empty | ⟨values, called, decoded⟩
    · simp [empty] at member
    obtain ⟨⟨⟨hub, asset⟩, offset⟩, requested, read⟩ := read_of_mapped_row decoded member
    have same : (⟨hub, asset⟩ : controller_aeneas.types.HubAssetKey) = market :=
      decoded_supply_risk_index_key read
    cases market
    cases same
    exact ⟨values, priced, offset, called, requested, read⟩

/-- A successful load retains the warm keys and appends exactly the missing
price addresses and Pool keys in their first-seen order. -/
theorem loaded_supply_risk_market_keys
    {controller pool info address addressId call markets cache before loaded after}
    (ran : loadSupplyRiskMarkets controller pool info address addressId call markets
      cache before = .ok (loaded, after)) :
    loaded.token_prices.map Prod.fst = cache.token_prices.map Prod.fst ++
      ((markets.map (·.asset)).filter fun asset =>
        !(cache.token_prices.any fun row => row.1 == asset)).eraseDups ∧
    loaded.market_indexes.map (fun entry => (entry.1.hub_id, entry.1.asset)) =
      cache.market_indexes.map (fun entry => (entry.1.hub_id, entry.1.asset)) ++
        ((markets.map fun key => (key.hub_id, key.asset)).filter fun (hub, asset) =>
          !(cache.market_indexes.any fun row => row.1.hub_id == hub && row.1.asset == asset)).eraseDups := by
  unfold loadSupplyRiskMarkets loadSupplyRiskIndexes at ran
  obtain ⟨⟨prices, _⟩, fetched, ran⟩ := exceptSucceeded ran
  have priceKeys := fetched_supply_price_keys fetched
  dsimp only at ran
  split at ran
  · rename_i empty
    simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
    rw [← ran.1]
    exact ⟨by simp [priceKeys], by simp [List.isEmpty_iff.mp empty]⟩
  · obtain ⟨_, _, ran⟩ := exceptSucceeded ran
    obtain ⟨⟨_, _⟩, _, ran⟩ := exceptSucceeded ran
    dsimp only at ran
    split at ran
    · obtain ⟨_, rows, done⟩ := exceptSucceeded ran
      simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
      rw [← done.1]
      constructor
      · simp [priceKeys]
      · simp only [List.map_append]
        congr 1
        refine (mapped_keys Prod.fst (fun entry => (entry.1.hub_id, entry.1.asset)) ?_ rows).trans
          (List.zipIdx_map_fst _ _)
        rintro ⟨⟨hub, asset⟩, offset⟩ output decoded
        exact congrArg (fun key : controller_aeneas.types.HubAssetKey => (key.hub_id, key.asset))
          (decoded_supply_risk_index_key decoded).symm
    · contradiction

/-- An initially empty risk cache obtains exactly the requested token
and hub-asset keys from the shared oracle and Pool reads. -/
theorem load_empty_risk_cache_keys
    {controller pool info address addressId call markets env before loaded after}
    (ran : loadSupplyRiskMarkets controller pool info address addressId call markets
      ⟨env, [], []⟩ before = .ok (loaded, after)) :
    loaded.token_prices.map Prod.fst = (markets.map (·.asset)).eraseDups ∧
      loaded.market_indexes.map (fun entry => (entry.1.hub_id, entry.1.asset)) =
        (markets.map fun key => (key.hub_id, key.asset)).eraseDups := by
  simpa using loaded_supply_risk_market_keys ran

private theorem cache_lookup_of_key {K V : Type} {rows : List (K × V)} {key : K}
    (present : key ∈ rows.map Prod.fst) :
    ∃ value, ControllerAeneas.Proofs.mapLookup rows key = some value := by
  classical
  unfold ControllerAeneas.Proofs.mapLookup
  cases found : rows.find? (fun row => decide (row.1 = key)) with
  | none =>
    obtain ⟨row, member, same⟩ := List.mem_map.mp present
    exact False.elim (List.find?_eq_none.mp found row member (by simp [same]))
  | some row => exact ⟨row.2, rfl⟩

/-- Every requested market has the price and index needed by extracted risk
valuation after a successful Soroban load, including partly warm caches. -/
theorem loaded_supply_risk_markets_serve
    {controller pool info address addressId call markets cache before loaded after}
    (ran : loadSupplyRiskMarkets controller pool info address addressId call markets
      cache before = .ok (loaded, after)) :
    ∀ market ∈ markets, ControllerAeneas.Proofs.Serves loaded market := by
  obtain ⟨prices, indexes⟩ := loaded_supply_risk_market_keys ran
  intro market member
  constructor
  · apply cache_lookup_of_key
    rw [prices, List.mem_append]
    by_cases cached : (cache.token_prices.any fun row => row.1 == market.asset) = true
    · obtain ⟨row, found, equal⟩ := List.any_eq_true.mp cached
      exact Or.inl (List.mem_map.mpr ⟨row, found, by simpa using equal⟩)
    · apply Or.inr
      rw [List.mem_eraseDups]
      exact List.mem_filter.mpr ⟨List.mem_map_of_mem member, by simp [cached]⟩
  · apply cache_lookup_of_key
    have present : (market.hub_id, market.asset) ∈
        loaded.market_indexes.map (fun entry => (entry.1.hub_id, entry.1.asset)) := by
      rw [indexes, List.mem_append]
      by_cases cached : (cache.market_indexes.any fun row =>
          row.1.hub_id == market.hub_id && row.1.asset == market.asset) = true
      · obtain ⟨row, found, equal⟩ := List.any_eq_true.mp cached
        exact Or.inl (List.mem_map.mpr ⟨row, found, by simpa using equal⟩)
      · apply Or.inr
        rw [List.mem_eraseDups]
        exact List.mem_filter.mpr ⟨List.mem_map_of_mem member, by simp [cached]⟩
    obtain ⟨⟨key, value⟩, found, equal⟩ := List.mem_map.mp present
    refine List.mem_map.mpr ⟨(key, value), found, ?_⟩
    cases key
    cases market
    simp_all

theorem supply_risk_market_loader_retains
    (controller pool : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat) (call : LinkedCall) :
    RiskMarketLoaderRetains (loadSupplyRiskMarkets controller pool info address addressId call) := by
  intro _ _ _ _ _ ran
  have lookups := loaded_supply_risk_market_lookups ran
  exact ⟨lookups.warmPrice, lookups.warmIndex⟩

theorem supply_risk_market_loader_serves
    (controller pool : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat) (call : LinkedCall) :
    RiskMarketLoaderServes (loadSupplyRiskMarkets controller pool info address addressId call) :=
  fun ran => loaded_supply_risk_markets_serve ran

/-- Replay the concrete linked loader's returned market values in the
generated source load, retaining the original cached rows. -/
theorem source_risk_market_load_replays_linked
    {controller pool info address addressId call markets sourceMarkets cache before loaded after}
    (order : List.Perm markets sourceMarkets)
    (ran : loadSupplyRiskMarkets controller pool info address addressId call markets
      cache before = .ok (loaded, after)) :
    ∃ source,
      context.Context.load_markets (sourceMarketReplay cache loaded) sourceMarkets =
        Aeneas.Std.Result.ok source ∧
      ∀ key ∈ markets, ControllerAeneas.Proofs.SupplyRiskOrder.MarketValuesAgree loaded source key :=
  source_risk_market_load_agrees (loadMarkets := loadSupplyRiskMarkets controller pool info address addressId call)
    (supply_risk_market_loader_serves controller pool info address addressId call)
    (supply_risk_market_loader_retains controller pool info address addressId call) order ran

/-- The modeled Charon/Aeneas load is a no-op on the cache returned by the
Soroban oracle and Pool reads. Subsequent valuation uses those fetched values. -/
theorem loaded_supply_risk_markets_skip_source_load
    {controller pool info address addressId call markets cache before loaded after}
    (ran : loadSupplyRiskMarkets controller pool info address addressId call markets
      cache before = .ok (loaded, after)) :
    context.Context.load_markets loaded markets = Aeneas.Std.Result.ok loaded :=
  ControllerAeneas.Proofs.load_markets_cached loaded markets
    (loaded_supply_risk_markets_serve ran)

/-- A relation on ledger states survives market loading if it is closed
under the oracle call and under reads that only renew TTL. -/
theorem supply_risk_loader_preserves
    {controller pool info address addressId call markets cache before loaded after}
    {rel : GuestLedger.State → GuestLedger.State → Prop}
    (refl : ∀ state, rel state state)
    (trans : ∀ {first middle last}, rel first middle → rel middle last → rel first last)
    (linked : ∀ request input reply output, request.functionName = "prices" →
      call request input = .ok (reply, output) → rel input output)
    (poolRead : ∀ input args value output, PoolSupplyHost.invokeBulkIndexes pool info address addressId input args =
      .ok (value, output) → rel input output)
    (ran : loadSupplyRiskMarkets controller pool info address addressId call markets cache before =
      .ok (loaded, after)) : rel before after := by
  unfold loadSupplyRiskMarkets loadSupplyRiskIndexes at ran
  dsimp only at ran
  obtain ⟨⟨prices, priced⟩, fetched, ran⟩ := exceptSucceeded ran
  dsimp only at ran
  have pricesFrame := supply_prices_preserve refl linked fetched
  split at ran
  · simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
    rw [← ran.2]
    exact pricesFrame
  · obtain ⟨_, _, ran⟩ := exceptSucceeded ran
    obtain ⟨⟨result, next⟩, indexes, ran⟩ := exceptSucceeded ran
    dsimp only at ran
    split at ran
    · obtain ⟨_, _, done⟩ := exceptSucceeded ran
      simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
      rw [← done.2]
      exact trans pricesFrame (poolRead _ _ _ _ indexes)
    · contradiction

theorem supply_risk_loader_preserves_pool_rows
    {controller pool info address addressId call markets cache before loaded after view}
    (linked : LinkedCallPreservesPoolRows view address call)
    (ran : loadSupplyRiskMarkets controller pool info address addressId call markets cache before =
      .ok (loaded, after)) :
    PoolRowsPreserved view address before after := by
  exact supply_risk_loader_preserves (rel := PoolRowsPreserved view address)
    (fun _ _ => ⟨rfl, rfl⟩) PoolRowsPreserved.trans
    (fun request input reply output prices => linked request input reply output (Or.inl prices))
    (fun _ _ _ _ indexes => PoolRowsPreserved.ofOrdinaryValues (fun slot _ _ =>
      PoolSupplyHost.bulk_indexes_preserve_values indexes slot)) ran

theorem supply_risk_loader_preserves_slot
    {controller pool info address addressId call}
    (slot : Storage.Slot Auth.ContractId RuntimeVal)
    (oracle : ∀ request before reply after, request.functionName = "prices" →
      call request before = .ok (reply, after) →
      Storage.valueAt (GuestLedger.commitStorageFrame after.store) slot =
        Storage.valueAt (GuestLedger.commitStorageFrame before.store) slot) :
    RiskLoaderPreservesSlot slot (loadSupplyRiskMarkets controller pool info address addressId call) := by
  intro markets cache before loaded after ran
  exact supply_risk_loader_preserves
    (rel := fun before after => Storage.valueAt (GuestLedger.commitStorageFrame after.store) slot =
      Storage.valueAt (GuestLedger.commitStorageFrame before.store) slot)
    (fun _ => rfl) (fun first second => second.trans first) oracle
    (fun _ _ _ _ indexes => PoolSupplyHost.bulk_indexes_preserve_values indexes slot) ran


def PricesPreserveNonce (slot : Storage.Slot Unit AuthNonce.Key) (call : LinkedCall) : Prop :=
  ∀ request input reply output, request.functionName = "prices" →
    call request input = .ok (reply, output) →
    PoolSupplyHost.signedNonceAt output slot = PoolSupplyHost.signedNonceAt input slot

theorem supply_risk_loader_preserves_nonce
    (slot : Storage.Slot Unit AuthNonce.Key)
    (linked : PricesPreserveNonce slot call)
    (ran : loadSupplyRiskMarkets controller pool info address addressId call markets cache before =
      .ok (loaded, after)) :
    PoolSupplyHost.signedNonceAt after slot = PoolSupplyHost.signedNonceAt before slot :=
  supply_risk_loader_preserves (rel := fun a b => PoolSupplyHost.signedNonceAt b slot = PoolSupplyHost.signedNonceAt a slot)
    (fun _ => rfl) (fun first second => second.trans first) linked
    (fun _ _ _ _ indexes => PoolSupplyHost.bulk_indexes_preserve_nonce indexes slot) ran

theorem supply_risk_loader_skips_all_cached {controller pool info address addressId call markets cache state}
    (pricesCached : ∀ market ∈ markets, (cache.token_prices.any fun row => row.1 == market.asset) = true)
    (indexesCached : ∀ market ∈ markets,
      (cache.market_indexes.any fun row => row.1.hub_id == market.hub_id && row.1.asset == market.asset) = true) :
    loadSupplyRiskMarkets controller pool info address addressId call markets cache state = .ok (cache, state) := by
  have prices : ((markets.map (·.asset)).filter fun asset =>
      !(cache.token_prices.any fun row => row.1 == asset)) = [] := by
    apply List.filter_eq_nil_iff.mpr
    intro asset member
    obtain ⟨market, present, rfl⟩ := List.mem_map.mp member
    simp [pricesCached market present]
  have indexes : ((markets.map fun key => (key.hub_id, key.asset)).filter fun (hub, asset) =>
      !(cache.market_indexes.any fun row => row.1.hub_id == hub && row.1.asset == asset)) = [] := by
    apply List.filter_eq_nil_iff.mpr
    intro key member
    obtain ⟨market, present, rfl⟩ := List.mem_map.mp member
    simp [indexesCached market present]
  simp [loadSupplyRiskMarkets, loadSupplyRiskIndexes, prices, indexes, fetchSupplyPrices, Bind.bind, Except.bind,
    Pure.pure, Except.pure]

/-- If all valuation keys are already present, the actual linked loader and
the extracted loader reuse the same cache. The Soroban state stays unchanged. -/
theorem warm_supply_risk_market_reads_agree
    {controller pool info address addressId call markets cache state}
    (served : ∀ market ∈ markets, ControllerAeneas.Proofs.Serves cache market) :
    loadSupplyRiskMarkets controller pool info address addressId call markets cache state =
        .ok (cache, state) ∧
      context.Context.load_markets cache markets = Aeneas.Std.Result.ok cache := by
  refine ⟨supply_risk_loader_skips_all_cached ?_ ?_,
    ControllerAeneas.Proofs.load_markets_cached cache markets served⟩
  · intro key member
    obtain ⟨price, found⟩ := (served key member).1
    have present := ControllerAeneas.Proofs.mapLookup_some_any _ _ _ found
    obtain ⟨row, inRows, same⟩ := List.any_eq_true.mp present
    exact List.any_eq_true.mpr ⟨row, inRows, by simpa using same⟩
  · intro key member
    obtain ⟨index, found⟩ := (served key member).2
    have present := ControllerAeneas.Proofs.mapLookup_some_any _ _ _ found
    obtain ⟨row, inRows, same⟩ := List.any_eq_true.mp present
    simp only [decide_eq_true_eq] at same
    exact List.any_eq_true.mpr ⟨row, inRows, by simp [same]⟩


/-- Reordering the requested markets leaves both warm-cache loads identical
and preserves the Soroban ledger, even when the SDK put and the extracted
Map.set inserted the market in different slots. -/
theorem warm_supply_risk_load_matches_permuted
    {controller pool info address addressId call markets sourceMarkets cache before loaded after}
    (order : List.Perm markets sourceMarkets)
    (served : ∀ market ∈ markets, ControllerAeneas.Proofs.Serves cache market)
    (ran : loadSupplyRiskMarkets controller pool info address addressId call markets cache before =
      .ok (loaded, after)) :
    context.Context.load_markets cache sourceMarkets = Aeneas.Std.Result.ok loaded ∧ after = before := by
  have ranWarm : loadSupplyRiskMarkets controller pool info address addressId call markets cache before =
      .ok (cache, before) := (warm_supply_risk_market_reads_agree served).1
  have same := Prod.mk.inj (Except.ok.inj (ran.symm.trans ranWarm))
  rw [same.1]
  exact ⟨ControllerAeneas.Proofs.load_markets_cached cache sourceMarkets
    (fun key member => served key (order.mem_iff.mpr member)), same.2⟩

def decodeIsolationKey (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (market : RuntimeVal) : Except Trap PoolSupplyHost.Key := do
  let .map [(.symbol assetField, asset), (.symbol hubField, .u32 hub)] := market
    | throw .typeMismatch
  unless assetField == "asset".toUTF8 && hubField == "hub_id".toUTF8 do throw .typeMismatch
  let some assetId := addressId asset | throw .typeMismatch
  unless address assetId = asset do throw .typeMismatch
  return ⟨⟨hub⟩, assetId⟩

theorem decode_source_isolation_market {address : Nat → RuntimeVal} {addressId : RuntimeVal → Option Nat}
    (market : controller_aeneas.types.HubAssetKey)
    (roundTrip : addressId (address market.asset) = some market.asset) :
    decodeIsolationKey address addressId (positionKey address ⟨market.hub_id, market.asset⟩).value =
      .ok ⟨market.hub_id, market.asset⟩ := by
  simp [decodeIsolationKey, positionKey, roundTrip, Pure.pure, Except.pure]

/-- The modeled Pool `get_sync_data` reads Params then State and renews
both market entries. It derives the decimals used by whole-unit isolation
from the same Pool ledger as accounting. -/
def poolIsolationDecimals (controller pool : GuestLedger.Context)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (market : RuntimeVal) (state : GuestLedger.State) :
    Except Trap (UInt32 × GuestLedger.State) := do
  let before := GuestLedger.commitStorageFrame state.store
  checkConfiguredPool controller pool before
  let key ← decodeIsolationKey address addressId market
  let (sync, after) ← PoolSupplyHost.loadSyncData pool address addressId before key
  return (UInt32.ofNat sync.params.asset_decimals.val,
    { state with store := GuestLedger.startStorageFrame after })


theorem pool_isolation_read_preserves_pool_rows {controller pool address addressId market before decimals after view}
    (ran : poolIsolationDecimals controller pool address addressId market before = .ok (decimals, after)) :
    PoolRowsPreserved view address before after := by
  unfold poolIsolationDecimals at ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, _⟩, synced, done⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
  rw [← done.2]
  apply PoolRowsPreserved.ofOrdinaryValues
  intro slot _ _
  rw [GuestLedger.commit_untouched_storage]
  exact PoolSupplyHost.load_sync_data_preserves_values synced slot

private theorem listings_preserve_values {ctx address spoke before rows hubs spokeLoaded after}
    (ran : checkListings ctx address spoke before rows hubs spokeLoaded = .ok after) :
    ∀ slot, Storage.valueAt after slot = Storage.valueAt before slot := by
  induction rows generalizing before hubs spokeLoaded with
  | nil =>
    simp [checkListings, Pure.pure, Except.pure] at ran
    subst before
    exact fun _ => rfl
  | cons row rest ih =>
    obtain ⟨payment, amount⟩ := row
    rw [checkListings] at ran
    obtain ⟨withHub, hub, ran⟩ := exceptSucceeded ran
    obtain ⟨withSpoke, spokeRead, ran⟩ := exceptSucceeded ran
    obtain ⟨⟨value, listed⟩, listing, ran⟩ := exceptSucceeded ran
    cases value with
    | none => contradiction
    | some value =>
      obtain ⟨_, _, ran⟩ := exceptSucceeded ran
      have hubFrame : ∀ slot, Storage.valueAt withHub slot = Storage.valueAt before slot := by
        unfold checkListingHub at hub
        split at hub
        · cases hub
          exact fun _ => rfl
        · obtain ⟨⟨value, next⟩, read, hub⟩ := exceptSucceeded hub
          cases value with
          | none => contradiction
          | some config =>
            obtain ⟨active, _, hub⟩ := exceptSucceeded hub
            cases active
            · contradiction
            · cases hub
              exact read_persistent_preserves_values read
      have spokeFrame : ∀ slot, Storage.valueAt withSpoke slot = Storage.valueAt withHub slot := by
        unfold checkListingSpoke at spokeRead
        split at spokeRead
        · cases spokeRead
          exact fun _ => rfl
        · obtain ⟨⟨value, next⟩, read, spokeRead⟩ := exceptSucceeded spokeRead
          cases value with
          | none => contradiction
          | some config =>
            obtain ⟨deprecated, _, spokeRead⟩ := exceptSucceeded spokeRead
            cases deprecated
            · cases spokeRead
              exact read_persistent_preserves_values read
            · contradiction
      intro slot
      exact (ih ran slot).trans ((read_persistent_preserves_values listing slot).trans
        ((spokeFrame slot).trans (hubFrame slot)))

def readPositionLimits (ctx : GuestLedger.Context) (state : GuestLedger.State) :
    Except Trap controller_aeneas.types.PositionLimits := do
  let limits ← instanceValue ctx (GuestLedger.commitStorageFrame state.store) "PositionLimits" 29
  let some (.u32 maxBorrow) := field limits "max_borrow_positions" | throw .typeMismatch
  let some (.u32 maxSupply) := field limits "max_supply_positions" | throw .typeMismatch
  return ⟨⟨maxBorrow⟩, ⟨maxSupply⟩⟩

def readMaxSupplyPositions (ctx : GuestLedger.Context) (state : GuestLedger.State) : Except Trap U32 :=
  (readPositionLimits ctx state).map (·.max_supply_positions)

def prepareSupplyMarkets (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (account : ExistingSupplyAccount) (rows : List Payment) (state : GuestLedger.State) :
    Except Trap (List Payment × List RuntimeVal) := do
  let maxSupply ← readMaxSupplyPositions ctx state
  let fresh ← newSupplyMarkets address account rows
  supplyPositionLimit maxSupply account.positions.length fresh.length
  let markets := isolationMarkets (account.positions.map fun entry => entry.1.value)
    (fresh.map fun row => (positionKey address ⟨row.1.hub_id, row.1.asset⟩).value)
  return (fresh, markets)

open Classical in
private theorem new_supply_markets_agree {address account rows fresh}
    (held : List controller_aeneas.types.HubAssetKey)
    (schema : ∀ market ∈ rows.map Prod.fst, ∀ {present : Bool},
      MapModel.has GuestMap.compareKey account.positions
        (positionKey address ⟨market.hub_id, market.asset⟩) = .ok present →
      present = decide (market ∈ held))
    (selected : newSupplyMarkets address account rows = .ok fresh) :
    fresh = rows.filter (fun row => decide (row.1 ∉ held)) := by
  let test : Payment → Except Trap Bool := fun (key, _) => do
    let present ← (MapModel.has GuestMap.compareKey account.positions
      (positionKey address ⟨key.hub_id, key.asset⟩)).mapError GuestObjects.mapError
    return !present
  have aux {remaining start result : List Payment}
      (within : ∀ market ∈ remaining.map Prod.fst, market ∈ rows.map Prod.fst)
      (ran : List.filterAuxM test remaining start = .ok result) :
      result.reverse = start.reverse ++ remaining.filter (fun row => decide (row.1 ∉ held)) := by
    induction remaining generalizing start with
    | nil =>
      cases ran
      simp
    | cons row rest ih =>
      rw [List.filterAuxM] at ran
      rcases row with ⟨key, amount⟩
      cases found : MapModel.has GuestMap.compareKey account.positions
          (positionKey address ⟨key.hub_id, key.asset⟩) with
      | error error => simp [test, found, Except.mapError, Bind.bind, Except.bind] at ran
      | ok present =>
        have reflects := schema key (within key (by simp)) found
        have tail : ∀ market ∈ rest.map Prod.fst, market ∈ rows.map Prod.fst :=
          fun market member => within market (by simp [member])
        by_cases presentKey : key ∈ held
        · have already : present = true := by simpa [presentKey] using reflects
          simp [test, found, already, Except.mapError, Bind.bind, Except.bind, Pure.pure, Except.pure] at ran
          simpa [presentKey] using ih tail ran
        · have absent : present = false := by simpa [presentKey] using reflects
          simp [test, found, absent, Except.mapError, Bind.bind, Except.bind, Pure.pure, Except.pure] at ran
          simpa [presentKey] using ih tail ran
  change List.filterM test rows = .ok fresh at selected
  unfold List.filterM at selected
  obtain ⟨reversed, trace, returned⟩ := exceptSucceeded selected
  cases returned
  simpa using aux (fun _ member => member) trace

open Classical ControllerAeneas.Proofs.PositionLimits in
/-- For the same decoded account and limit, the generated source decision
and Soroban's market preparation agree on success and the two arithmetic
rejections. The limit read and each successful map lookup supply the inputs. -/
theorem source_supply_limit_matches_preparation
    {ctx address addressId account typed rows before fresh env limits}
    (canonical : ∀ value id, addressId value = some id → value = address id)
    (roundTrip : ∀ market ∈ rows.map Prod.fst, addressId (address market.asset) = some market.asset)
    (ordered : GuestMap.Ordered account.positions)
    (decoded : decodeLoadedControllerAccount addressId account = .ok typed)
    (normalized : (rows.map Prod.fst).Nodup)
    (slotsFit : account.positions.length < 2 ^ 32)
    (batchFits : rows.length < 2 ^ 32)
    (sourceRead : storage.get_position_limits env = Result.ok limits)
    (read : readPositionLimits ctx before = .ok limits)
    (selected : newSupplyMarkets address account rows = .ok fresh) :
    let decision := supplyPositionLimit limits.max_supply_positions account.positions.length fresh.length
    prepareSupplyMarkets ctx address account rows before =
      decision.map (fun _ => (fresh, isolationMarkets (account.positions.map fun entry => entry.1.value)
        (fresh.map fun row => (positionKey address ⟨row.1.hub_id, row.1.asset⟩).value))) ∧
    controller_aeneas.risk.validation.validate_bulk_position_limits env typed .Deposit rows =
      match decision with
      | .ok _ => Result.ok ()
      | .error (.hostError 0 33) => Result.fail .panic
      | .error _ => Result.fail .assertionFailure := by
  dsimp only
  refine ⟨?_, ?_⟩
  · simp [prepareSupplyMarkets, readMaxSupplyPositions, read, selected,
      Except.map, Bind.bind, Except.bind, Pure.pure, Except.pure]
  · obtain ⟨keys, _, membership⟩ := decoded_supply_slots_match_map canonical ordered decoded
    have filtered := new_supply_markets_agree (heldKeys typed .Deposit)
      (fun market member => membership market (roundTrip market member)) selected
    have heldSize : (heldKeys typed .Deposit).length = account.positions.length := by
      simpa only [heldKeys, List.length_map] using (congrArg List.length keys).symm
    have source := position_limits_exact (account := typed) (side := .Deposit) (rows := rows)
      sourceRead (by rw [heldSize]; exact slotsFit) batchFits
    rw [source, fresh_count_is_filtered_length _ [] rows normalized (by simp), ← filtered, heldSize]
    simp only [limitDecision, supplyPositionLimit, limitFor]
    cases slotLimitOutcome limits.max_supply_positions account.positions.length fresh.length <;> rfl

open Classical ControllerAeneas.Proofs.PositionLimits ControllerAeneas.Proofs.SupplyIsolation in
/-- The admitted ledger preparation passes exactly the ordered generated
isolation plan to the Pool reads and establishes its length bound. -/
theorem source_isolation_plan_matches_preparation
    {ctx address addressId account typed rows before fresh markets}
    (canonical : ∀ value id, addressId value = some id → value = address id)
    (roundTrip : ∀ market ∈ rows.map Prod.fst, addressId (address market.asset) = some market.asset)
    (ordered : GuestMap.Ordered account.positions)
    (decoded : decodeLoadedControllerAccount addressId account = .ok typed)
    (prepared : prepareSupplyMarkets ctx address account rows before = .ok (fresh, markets)) :
    let held := heldKeys typed .Deposit
    let selected := freshMarkets held rows
    let encode := fun (market : controller_aeneas.types.HubAssetKey) =>
      (positionKey address ⟨market.hub_id, market.asset⟩).value
    markets = (isolationPlan held selected).map encode ∧
      (selected ≠ [] → held.length + selected.length < 2 ^ 32) ∧
      (∀ market ∈ isolationPlan held selected, addressId (address market.asset) = some market.asset) := by
  dsimp only
  unfold prepareSupplyMarkets at prepared
  obtain ⟨limit, _, prepared⟩ := exceptSucceeded prepared
  obtain ⟨selected, reads, prepared⟩ := exceptSucceeded prepared
  obtain ⟨⟨⟩, limited, returned⟩ := exceptSucceeded prepared
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at returned
  obtain ⟨keys, heldCodec, membership⟩ := decoded_supply_slots_match_map canonical ordered decoded
  let held := heldKeys typed .Deposit
  let sourceFresh := freshMarkets held rows
  have filtered := new_supply_markets_agree held
    (fun market member => membership market (roundTrip market member)) reads
  have freshKeys : selected.map Prod.fst = sourceFresh := by rw [filtered]; rfl
  have heldSize : account.positions.length = held.length := by
    simpa only [held, heldKeys, List.length_map] using congrArg List.length keys
  have freshSize : selected.length = sourceFresh.length := by
    simpa only [List.length_map] using congrArg List.length freshKeys
  refine ⟨?_, ?_, ?_⟩
  · let encode := fun (market : controller_aeneas.types.HubAssetKey) =>
      (positionKey address ⟨market.hub_id, market.asset⟩).value
    rw [← returned.2, keys]
    have oldValues : typed.supply_positions.map (fun row => encode row.1) = held.map encode := by
      simp [held, heldKeys, List.map_map, Function.comp_def]
    have freshValues : selected.map (fun row => encode row.1) = sourceFresh.map encode := by
      simpa only [List.map_map, Function.comp_def] using congrArg (List.map encode) freshKeys
    change isolationPlan (typed.supply_positions.map fun row => encode row.1)
      (selected.map fun row => encode row.1) = (isolationPlan held sourceFresh).map encode
    rw [oldValues, freshValues, isolation_plan_map]
  · intro nonempty
    have new : 0 < selected.length := by rw [freshSize]; exact List.length_pos_iff.mpr nonempty
    have within := new_positions_respect_limit new limited
    rw [heldSize, freshSize] at within
    exact within.trans_lt (by scalar_tac)
  · intro market member
    exact (isolation_plan_membership held rows member).elim (heldCodec market) (roundTrip market)

open Classical ControllerAeneas.Proofs.PositionLimits ControllerAeneas.Proofs.SupplyIsolation in
/-- The modeled Supply scan can start with the Controller sync cache
empty. Its normalized plan never repeats a market key. -/
theorem prepared_supply_isolation_markets_distinct
    {ctx address addressId account typed rows before fresh markets}
    (canonical : ∀ value id, addressId value = some id → value = address id)
    (roundTrip : ∀ market ∈ rows.map Prod.fst, addressId (address market.asset) = some market.asset)
    (ordered : GuestMap.Ordered account.positions)
    (decoded : decodeLoadedControllerAccount addressId account = .ok typed)
    (unique : (rows.map Prod.fst).Nodup)
    (prepared : prepareSupplyMarkets ctx address account rows before = .ok (fresh, markets)) :
    markets.Nodup := by
  obtain ⟨planned, _, codec⟩ :=
    source_isolation_plan_matches_preparation canonical roundTrip ordered decoded prepared
  rw [planned, List.nodup_iff_pairwise_ne, List.pairwise_map]
  apply (isolation_plan_nodup (heldKeys typed .Deposit) rows unique).imp_of_mem
  intro first second firstMem secondMem different equal
  apply different
  have same := congrArg (decodeIsolationKey address addressId) equal
  rw [decode_source_isolation_market first (codec first firstMem),
    decode_source_isolation_market second (codec second secondMem)] at same
  cases first
  cases second
  cases same
  rfl

private def priceListedSupply (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (call : GuestCall.Request → GuestLedger.State → Except Trap (RuntimeVal × GuestLedger.State))
    (account : ExistingSupplyAccount) (rows fresh : List Payment) (checked : GuestLedger.State) :
    Except Trap (List (Nat × controller_aeneas.types.PriceFeedRaw) × GuestLedger.State) := do
  let store ← checkListings ctx address account.spoke
    (GuestLedger.commitStorageFrame checked.store) rows
  fetchSupplyPrices ctx address call { checked with store := GuestLedger.startStorageFrame store }
    (supplyPriceAssets account fresh)

private def resolvedSupplyPlan (ctx pool : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (call : GuestCall.Request → GuestLedger.State → Except Trap (RuntimeVal × GuestLedger.State))
    (accountId : U64) (account : ExistingSupplyAccount)
    (prices : List (Nat × controller_aeneas.types.PriceFeedRaw)) : ResolvedSupply :=
  let writeback : SupplyWriteback := ⟨accountId, account.owner, account.spoke, account.mode, account.positions, account.debts, prices⟩
  ⟨writeback, loadSupplyRiskMarkets ctx pool info address addressId call⟩

def finishSupplyMarkets (ctx pool : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (call : GuestCall.Request → GuestLedger.State → Except Trap (RuntimeVal × GuestLedger.State))
    (accountId : U64) (account : ExistingSupplyAccount) (rows fresh : List Payment)
    (checked : GuestLedger.State) : Except Trap (ResolvedSupply × GuestLedger.State) := do
  let (prices, ready) ← priceListedSupply ctx address call account rows fresh checked
  return (resolvedSupplyPlan ctx pool info address addressId call accountId account prices, ready)

private def checkIsolationMarket
    (syncDecimals : RuntimeVal → GuestLedger.State → Except Trap (UInt32 × GuestLedger.State))
    (state : GuestLedger.State) (market : RuntimeVal) : Except Trap GuestLedger.State := do
  let (decimals, next) ← syncDecimals market state
  if decimals.toNat < controller_aeneas.constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS.val then
    .error (.hostError 0 109)
  else .ok next

def checkSupplyIsolation
    (syncDecimals : RuntimeVal → GuestLedger.State → Except Trap (UInt32 × GuestLedger.State))
    (state : GuestLedger.State) (markets : List RuntimeVal) : Except Trap GuestLedger.State :=
  markets.foldlM (checkIsolationMarket syncDecimals) state

/-- Position-count and isolation checks run before listings. The aggregator
runs after all listings have passed, before funding may start. -/
def validateSupplyMarkets (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (syncDecimals : RuntimeVal → GuestLedger.State → Except Trap (UInt32 × GuestLedger.State))
    (call : GuestCall.Request → GuestLedger.State → Except Trap (RuntimeVal × GuestLedger.State))
    (account : ExistingSupplyAccount) (rows : List Payment) (state : GuestLedger.State) :
    Except Trap (List (Nat × controller_aeneas.types.PriceFeedRaw) × GuestLedger.State) := do
  let (fresh, markets) ← prepareSupplyMarkets ctx address account rows state
  let checked ← checkSupplyIsolation syncDecimals state markets
  priceListedSupply ctx address call account rows fresh checked

theorem supply_preparation_error_precedes_isolation
    (denied : prepareSupplyMarkets ctx address account rows state = .error error) :
    validateSupplyMarkets ctx address syncDecimals call account rows state = .error error := by
  simp [validateSupplyMarkets, denied, Bind.bind, Except.bind]

open Classical ControllerAeneas.Proofs.PositionLimits ControllerAeneas.Proofs.SupplyIsolation in
/-- The ledger plan and extracted plan stop at the same reached low-decimal
leg. The SDK error is returned before listing admission or pricing. -/
theorem linked_supply_isolation_rejects_low_decimal
    {ctx pool address addressId account typed rows before fresh markets call
      env cache earlier market later sourceReached sync sourceNext reached observed next}
    (canonical : ∀ value id, addressId value = some id → value = address id)
    (roundTrip : ∀ market ∈ rows.map Prod.fst, addressId (address market.asset) = some market.asset)
    (ordered : GuestMap.Ordered account.positions)
    (decoded : decodeLoadedControllerAccount addressId account = .ok typed)
    (unique : (rows.map Prod.fst).Nodup)
    (prepared : prepareSupplyMarkets ctx address account rows before = .ok (fresh, markets))
    (plan : isolationPlan (heldKeys typed .Deposit) (freshMarkets (heldKeys typed .Deposit) rows) =
      earlier ++ market :: later)
    (sourcePassed : earlier.foldlM checkMarket cache = Result.ok sourceReached)
    (hostPassed : checkSupplyIsolation (poolIsolationDecimals ctx pool address addressId) before
      (earlier.map fun key => (positionKey address ⟨key.hub_id, key.asset⟩).value) = .ok reached)
    (sourceRead : context.Context.cached_pool_sync_data sourceReached market =
      Result.ok (sync, sourceNext))
    (read : poolIsolationDecimals ctx pool address addressId
      (positionKey address ⟨market.hub_id, market.asset⟩).value reached = .ok (observed, next))
    (same : observed.toNat = sync.params.asset_decimals.val)
    (low : sync.params.asset_decimals < controller_aeneas.constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS) :
    controller_aeneas.risk.validation.require_whole_unit_isolation env cache typed rows =
      Result.fail .assertionFailure ∧
    validateSupplyMarkets ctx address (poolIsolationDecimals ctx pool address addressId) call account rows before =
      .error (.hostError 0 109) := by
  obtain ⟨actualMarkets, fits, _⟩ := source_isolation_plan_matches_preparation
    canonical roundTrip ordered decoded prepared
  refine ⟨isolation_rejects_low_decimal unique fits plan sourcePassed sourceRead low, ?_⟩
  have lowSdk : observed.toNat < controller_aeneas.constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS.val := by
    simpa only [same, UScalar.lt_equiv] using low
  have step : checkIsolationMarket (poolIsolationDecimals ctx pool address addressId) reached
      (positionKey address ⟨market.hub_id, market.asset⟩).value = .error (.hostError 0 109) := by
    simp [checkIsolationMarket, read, lowSdk, Bind.bind, Except.bind]
  have denied : checkSupplyIsolation (poolIsolationDecimals ctx pool address addressId) before markets =
      .error (.hostError 0 109) := by
    rw [actualMarkets, plan, List.map_append]
    unfold checkSupplyIsolation at hostPassed ⊢
    simp [List.foldlM_append, hostPassed, step, Bind.bind, Except.bind]
  simp [validateSupplyMarkets, prepared, denied, Bind.bind, Except.bind]

open Classical ControllerAeneas.Proofs.SupplyIsolation in
/-- Replay a successful ledger scan in the extracted guard. The read
adapter need only match the Pool observations on the reached path. -/
theorem linked_supply_isolation_success
    {ctx pool address addressId account typed rows before call prices ready env cache}
    (related : controller_aeneas.context.Context → GuestLedger.State → Prop)
    (canonical : ∀ value id, addressId value = some id → value = address id)
    (roundTrip : ∀ market ∈ rows.map Prod.fst, addressId (address market.asset) = some market.asset)
    (ordered : GuestMap.Ordered account.positions)
    (decoded : decodeLoadedControllerAccount addressId account = .ok typed)
    (unique : (rows.map Prod.fst).Nodup)
    (paired : ∀ source host (key : controller_aeneas.types.HubAssetKey) decimals next,
      related source host →
      poolIsolationDecimals ctx pool address addressId
        (positionKey address ⟨key.hub_id, key.asset⟩).value host = .ok (decimals, next) →
      ∃ (sync : controller_aeneas.types.PoolSyncData) (committed : controller_aeneas.context.Context),
        context.Context.cached_pool_sync_data source key = Result.ok (sync, committed) ∧
        sync.params.asset_decimals.val = decimals.toNat ∧ related committed next)
    (initial : related cache before)
    (admitted : validateSupplyMarkets ctx address (poolIsolationDecimals ctx pool address addressId)
      call account rows before = .ok (prices, ready)) :
    ∃ fresh markets after settled,
      prepareSupplyMarkets ctx address account rows before = .ok (fresh, markets) ∧
      checkSupplyIsolation (poolIsolationDecimals ctx pool address addressId) before markets = .ok after ∧
      controller_aeneas.risk.validation.require_whole_unit_isolation env cache typed rows = Result.ok settled ∧
      related settled after := by
  unfold validateSupplyMarkets at admitted
  obtain ⟨⟨fresh, markets⟩, prepared, admitted⟩ := exceptSucceeded admitted
  obtain ⟨after, scanned, _⟩ := exceptSucceeded admitted
  let encode := fun (market : controller_aeneas.types.HubAssetKey) =>
    (positionKey address ⟨market.hub_id, market.asset⟩).value
  have replay (keys : List controller_aeneas.types.HubAssetKey)
      (source : controller_aeneas.context.Context) (host : GuestLedger.State)
      (frame : related source host)
      (ran : checkSupplyIsolation (poolIsolationDecimals ctx pool address addressId) host (keys.map encode) =
        .ok after) :
      ∃ settled, keys.foldlM checkMarket source = Result.ok settled ∧ related settled after := by
    induction keys generalizing source host with
    | nil =>
      have same : host = after := Except.ok.inj ran
      exact ⟨source, rfl, same ▸ frame⟩
    | cons key more ih =>
      rw [checkSupplyIsolation, List.map_cons, List.foldlM_cons] at ran
      obtain ⟨advanced, head, tail⟩ := exceptSucceeded ran
      unfold checkIsolationMarket at head
      obtain ⟨⟨decimals, next⟩, observed, accepted⟩ := exceptSucceeded head
      obtain ⟨sync, committed, returned, same, advances⟩ := paired source host key decimals next frame observed
      by_cases low : decimals.toNat < controller_aeneas.constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS.val
      · simp [low] at accepted
      · simp only [low, ↓reduceIte, Except.ok.injEq] at accepted
        subst advanced
        have enough : controller_aeneas.constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS.val ≤
            sync.params.asset_decimals.val := by rw [same]; exact Nat.not_lt.mp low
        have step : checkMarket source key = Result.ok committed := by
          simp [checkMarket, returned, Aeneas.Std.massert, enough]
        obtain ⟨settled, completed, frame⟩ := ih _ _ advances tail
        exact ⟨settled, by simp [List.foldlM_cons, step, completed], frame⟩
  obtain ⟨planned, fits, _⟩ := source_isolation_plan_matches_preparation
    canonical roundTrip ordered decoded prepared
  have ran := scanned
  rw [planned] at ran
  obtain ⟨settled, completed, keeps⟩ := replay _ _ _ initial ran
  exact ⟨fresh, markets, after, settled, prepared, scanned,
    (isolation_exact env cache typed rows unique fits).trans completed, keeps⟩

/-- A reached listing error is returned unchanged. The price callback is
unconstrained because the listing scan rejects before it can run. -/
theorem supply_listing_failure_precedes_prices
    {ctx address syncDecimals call account rows state fresh markets checked error}
    (prepared : prepareSupplyMarkets ctx address account rows state = .ok (fresh, markets))
    (isolated : checkSupplyIsolation syncDecimals state markets = .ok checked)
    (denied : checkListings ctx address account.spoke
      (GuestLedger.commitStorageFrame checked.store) rows = .error error) :
    validateSupplyMarkets ctx address syncDecimals call account rows state = .error error := by
  simp [validateSupplyMarkets, prepared, isolated, priceListedSupply, denied, Bind.bind, Except.bind]

/-- Build writeback from the resolved account and the prices fetched
during market admission. -/
def resolveListedSupply (ctx pool : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (syncDecimals : RuntimeVal → GuestLedger.State → Except Trap (UInt32 × GuestLedger.State))
    (call : GuestCall.Request → GuestLedger.State → Except Trap (RuntimeVal × GuestLedger.State))
    (accountId : U64) (account : ExistingSupplyAccount) (rows : List Payment) (state : GuestLedger.State) :
    Except Trap (ResolvedSupply × GuestLedger.State) := do
  let (prices, checked) ← validateSupplyMarkets ctx address syncDecimals call account rows state
  return (resolvedSupplyPlan ctx pool info address addressId call accountId account prices, checked)

theorem finished_supply_keeps_account_identity
    {controller pool info address addressId call accountId account rows fresh before plan after}
    (ran : finishSupplyMarkets controller pool info address addressId call accountId account rows fresh before =
      .ok (plan, after)) :
    plan.writeback.accountId = accountId ∧ plan.writeback.positions = account.positions := by
  unfold finishSupplyMarkets at ran
  obtain ⟨⟨_, _⟩, _, done⟩ := exceptSucceeded ran
  cases done
  exact ⟨rfl, rfl⟩

theorem listed_supply_keeps_account_identity
    {controller pool info address addressId syncDecimals call accountId account rows before plan after}
    (ran : resolveListedSupply controller pool info address addressId syncDecimals call accountId account rows before =
      .ok (plan, after)) :
    plan.writeback.accountId = accountId ∧ plan.writeback.positions = account.positions := by
  unfold resolveListedSupply at ran
  obtain ⟨⟨_, _⟩, _, done⟩ := exceptSucceeded ran
  cases done
  exact ⟨rfl, rfl⟩

theorem listed_supply_keeps_account_positions
    {controller pool info address addressId syncDecimals call accountId account rows before plan after}
    (ran : resolveListedSupply controller pool info address addressId syncDecimals call
      accountId account rows before = .ok (plan, after)) :
    plan.writeback.positions = account.positions :=
  (listed_supply_keeps_account_identity ran).2

theorem listed_supply_writeback_account_exact
    {controller pool info address addressId syncDecimals call accountId account rows before plan after}
    (ran : resolveListedSupply controller pool info address addressId syncDecimals call
      accountId account rows before = .ok (plan, after)) :
    supplyWritebackAccount plan.writeback = account := by
  unfold resolveListedSupply at ran
  obtain ⟨⟨_, _⟩, _, done⟩ := exceptSucceeded ran
  cases done
  cases account
  rfl

theorem listed_supply_selects_risk_loader
    {controller pool info address addressId syncDecimals call accountId account rows before plan after}
    (ran : resolveListedSupply controller pool info address addressId syncDecimals call
      accountId account rows before = .ok (plan, after)) :
    plan.loadRiskMarkets = loadSupplyRiskMarkets controller pool info address addressId call := by
  unfold resolveListedSupply at ran
  obtain ⟨⟨_, _⟩, _, done⟩ := exceptSucceeded ran
  cases done
  rfl

theorem listed_supply_keeps_account_owner
    (ran : resolveListedSupply controller pool info address addressId syncDecimals call
      accountId account rows before = .ok (plan, after)) :
    plan.writeback.owner = account.owner := by
  unfold resolveListedSupply at ran
  obtain ⟨⟨_, _⟩, _, done⟩ := exceptSucceeded ran
  cases done
  rfl

private theorem price_listed_supply_preserves_pool_rows
    (linked : LinkedCallPreservesPoolRows pool address call)
    (ran : priceListedSupply controller address call account rows fresh before = .ok (prices, after)) :
    PoolRowsPreserved pool address before after := by
  unfold priceListedSupply at ran
  obtain ⟨store, listings, priced⟩ := exceptSucceeded ran
  have listingFrame : PoolRowsPreserved pool address before
      { before with store := GuestLedger.startStorageFrame store } := by
    apply PoolRowsPreserved.ofOrdinaryValues
    intro slot _ _
    rw [GuestLedger.commit_untouched_storage]
    exact listings_preserve_values listings slot
  exact listingFrame.trans (supply_prices_preserve_pool_rows linked priced)

theorem finished_supply_markets_preserve_pool_rows
    {id : U64}
    (linked : LinkedCallPreservesPoolRows pool.storage address call)
    (ran : finishSupplyMarkets controller pool info address addressId call id account rows fresh before =
      .ok (plan, after)) :
    PoolRowsPreserved pool.storage address before after ∧
      RiskLoaderPreservesPoolRows pool.storage address plan.loadRiskMarkets ∧
      plan.writeback.positions = account.positions := by
  unfold finishSupplyMarkets at ran
  obtain ⟨⟨prices, ready⟩, priced, done⟩ := exceptSucceeded ran
  cases done
  exact ⟨price_listed_supply_preserves_pool_rows linked priced,
    fun _ _ _ _ _ => supply_risk_loader_preserves_pool_rows linked, rfl⟩

theorem finished_supply_markets_preserve_nonce
    {id : U64}
    (slot : Storage.Slot Unit AuthNonce.Key)
    (linked : PricesPreserveNonce slot call)
    (ran : finishSupplyMarkets controller pool info address addressId call id account rows fresh before =
      .ok (plan, after)) :
    PoolSupplyHost.signedNonceAt after slot = PoolSupplyHost.signedNonceAt before slot ∧
      RiskLoaderPreservesNonce slot plan.loadRiskMarkets := by
  unfold finishSupplyMarkets at ran
  obtain ⟨⟨_, _⟩, priced, done⟩ := exceptSucceeded ran
  cases done
  refine ⟨?_, fun _ _ _ _ _ => supply_risk_loader_preserves_nonce slot linked⟩
  unfold priceListedSupply at priced
  obtain ⟨store, _, fetched⟩ := exceptSucceeded priced
  have preserved := supply_prices_preserve (rel := fun a b => PoolSupplyHost.signedNonceAt b slot = PoolSupplyHost.signedNonceAt a slot)
    (fun _ => rfl) linked fetched
  exact preserved

theorem listed_supply_preserves_pool_rows_and_loader
    {controller pool info address addressId call accountId account rows before plan after view}
    (linked : LinkedCallPreservesPoolRows view address call)
    (ran : resolveListedSupply controller pool info address addressId
      (poolIsolationDecimals controller pool address addressId) call accountId account rows before =
        .ok (plan, after)) :
    PoolRowsPreserved view address before after ∧
      RiskLoaderPreservesPoolRows view address plan.loadRiskMarkets := by
  unfold resolveListedSupply at ran
  obtain ⟨⟨_, checked⟩, validated, done⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
  rw [← done.1, ← done.2]
  refine ⟨?_, fun _ _ _ _ _ ran => supply_risk_loader_preserves_pool_rows linked ran⟩
  unfold validateSupplyMarkets at validated
  obtain ⟨⟨_, _⟩, _, validated⟩ := exceptSucceeded validated
  obtain ⟨isolated, isolatedOk, validated⟩ := exceptSucceeded validated
  unfold checkSupplyIsolation at isolatedOk
  have isolationFrame := except_foldlM_preserves
    (relation := PoolRowsPreserved view address)
    (fun _ _ => ⟨rfl, rfl⟩) PoolRowsPreserved.trans
    (by
      intro state market next ran
      unfold checkIsolationMarket at ran
      obtain ⟨⟨decimals, live⟩, read, ran⟩ := exceptSucceeded ran
      dsimp only at ran
      split at ran
      · contradiction
      · cases ran
        exact pool_isolation_read_preserves_pool_rows read)
    isolatedOk
  exact isolationFrame.trans (price_listed_supply_preserves_pool_rows linked validated)

theorem rejected_market_admission_precedes_funding {ctx pool info address addressId syncDecimals call accountId account rows state error}
    (denied : validateSupplyMarkets ctx address syncDecimals call account rows state = .error error) :
    resolveListedSupply ctx pool info address addressId syncDecimals call accountId account rows state = .error error := by
  simp [resolveListedSupply, denied, Bind.bind, Except.bind]

def resolveSupplyWithMarketChecks (controller pool : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (nftAt : BitVec 256 → Option GuestLedger.Context)
    (create : SupplyRequest → List Payment → GuestLedger.State →
      Except Trap (ResolvedSupply × GuestLedger.State))
    (call : GuestCall.Request → GuestLedger.State → Except Trap (RuntimeVal × GuestLedger.State)) :=
  resolveSupplyAccount controller nftAt address create
    (resolveListedSupply controller pool info address addressId (poolIsolationDecimals controller pool address addressId)
      call)

theorem existing_supply_market_rejection_rolls_back
    {controller pool info address addressId env tokenAt check nftAt create call
      before request rows admitted account loaded error}
    (accepted : admitSupply controller address env before request = .ok (rows, admitted))
    (existing : request.accountId ≠ 0#u64)
    (resolved : admitExistingSupplyAccount controller nftAt address admitted request rows =
      .ok (account, loaded))
    (denied : validateSupplyMarkets controller address
      (poolIsolationDecimals controller pool address addressId) call account rows loaded =
      .error error) :
    Transaction.step (invokePublicSupply controller pool info address addressId env tokenAt check
      (resolveSupplyWithMarketChecks controller pool info address addressId nftAt create call))
      before request = (.error (.boundary error), before) := by
  apply public_supply_resolution_failure_rolls_back accepted
  simp [resolveSupplyWithMarketChecks, resolveSupplyAccount, existing, resolved,
    rejected_market_admission_precedes_funding denied, Bind.bind, Except.bind]

end LendingVerification.ControllerSupplyMarkets
