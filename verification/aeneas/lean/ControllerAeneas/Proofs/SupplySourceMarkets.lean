import ControllerAeneas.Proofs.Model
import ControllerAeneas.Proofs.SupplyRefresh

open Aeneas Aeneas.Std Result controller_aeneas

namespace ControllerAeneas.Proofs.SupplySourceMarkets

open Classical

private noncomputable def insertMissing {K V : Type} (rows : List (K × V))
    (key : K) (value : V) : List (K × V) :=
  if (mapLookup rows key).isSome then rows else rows ++ [(key, value)]

private theorem lookup_insert_missing {K V : Type} (rows : List (K × V))
    (key query : K) (value : V) :
    mapLookup (insertMissing rows key value) query =
      (mapLookup rows query).or (if key = query then some value else none) := by
  by_cases present : (mapLookup rows key).isSome
  · by_cases same : key = query
    · subst query
      cases found : mapLookup rows key <;> simp [insertMissing, found] at present ⊢
    · simp [insertMissing, present, same]
  · unfold insertMissing
    rw [ite_eq_right present]
    unfold mapLookup
    rw [List.find?_append]
    cases rows.find? (fun row => decide (row.1 = query)) <;>
      by_cases same : key = query <;> simp [same]

private theorem any_eq_lookup_isSome {K V : Type} (rows : List (K × V)) (key : K) :
    rows.any (fun row => decide (row.1 = key)) = (mapLookup rows key).isSome := by
  induction rows with
  | nil => rfl
  | cons row rest ih =>
    by_cases matchKey : row.1 = key
    · simp [mapLookup, matchKey]
    · simpa [mapLookup, matchKey] using ih

private theorem lookup_isSome_iff {K V : Type} (rows : List (K × V)) (key : K) :
    (mapLookup rows key).isSome ↔ ∃ value, (key, value) ∈ rows := by
  rw [← any_eq_lookup_isSome, List.any_eq_true]
  constructor
  · rintro ⟨⟨found, value⟩, member, same⟩
    have keyExact : found = key := of_decide_eq_true same
    exact ⟨value, keyExact ▸ member⟩
  · rintro ⟨value, member⟩
    exact ⟨(key, value), member, by simp⟩

private theorem load_one_shape (start : context.Context) (key : types.HubAssetKey) :
    loadOne start key =
      match (mapLookup start.token_prices key.asset).or (oraclePrice start.env key.asset) with
      | none => fail .panic
      | some price => ok { start with
          token_prices := insertMissing start.token_prices key.asset price
          market_indexes := insertMissing start.market_indexes key (poolIndex start.env key) } := by
  unfold loadOne
  simp only [any_eq_lookup_isSome]
  cases cached : mapLookup start.token_prices key.asset with
  | none =>
    have absent : ¬ (∃ value, (key.asset, value) ∈ start.token_prices) := by
      rw [← lookup_isSome_iff, cached]
      simp
    cases oraclePrice start.env key.asset with
    | none => simp [absent]
    | some price =>
      cases index : mapLookup start.market_indexes key <;>
        simp [absent, cached, insertMissing, index]
  | some price =>
    have present : ∃ value, (key.asset, value) ∈ start.token_prices :=
      (lookup_isSome_iff _ _).mp (by simp [cached])
    cases index : mapLookup start.market_indexes key <;>
      simp [present, cached, insertMissing, index]

private theorem load_one_returns_iff (start : context.Context) (key : types.HubAssetKey) :
    (∃ next, loadOne start key = ok next) ↔
      ((mapLookup start.token_prices key.asset).or (oraclePrice start.env key.asset)).isSome := by
  rw [load_one_shape]
  cases (mapLookup start.token_prices key.asset).or (oraclePrice start.env key.asset) <;> simp

private theorem load_one_keeps_env {start next : context.Context} {key : types.HubAssetKey}
    (returned : loadOne start key = ok next) :
    next.env = start.env := by
  rw [load_one_shape] at returned
  split at returned
  · simp at returned
  · have same := congrArg context.Context.env (Result.ok_injective returned)
    exact same.symm

private theorem load_one_lookups {start next : context.Context} {key : types.HubAssetKey}
    (returned : loadOne start key = ok next) :
    (∀ asset,
      mapLookup next.token_prices asset = (mapLookup start.token_prices asset).or
        (if key.asset = asset then oraclePrice start.env asset else none)) ∧
    (∀ query,
      mapLookup next.market_indexes query = (mapLookup start.market_indexes query).or
        (if key = query then some (poolIndex start.env query) else none)) := by
  rw [load_one_shape] at returned
  cases supplied : (mapLookup start.token_prices key.asset).or (oraclePrice start.env key.asset) with
  | none => simp [supplied] at returned
  | some price =>
    simp only [supplied, ok.injEq] at returned
    subst next
    constructor
    · intro asset
      rw [lookup_insert_missing]
      by_cases same : key.asset = asset
      · subst asset
        cases cached : mapLookup start.token_prices key.asset <;> simp_all
      · simp [same]
    · intro query
      rw [lookup_insert_missing]
      by_cases same : key = query
      · simp [same]
      · simp [same]

/-- Market loading updates cache rows while retaining the invocation environment. -/
theorem load_markets_keeps_env {start next : context.Context} {keys : List types.HubAssetKey}
    (returned : context.Context.load_markets start keys = ok next) :
    next.env = start.env := by
  unfold context.Context.load_markets at returned
  induction keys generalizing start next with
  | nil =>
    have same : start = next := Result.ok_injective returned
    rw [same]
  | cons key keys ih =>
    simp only [List.foldlM_cons, bind_tc_eq] at returned
    obtain ⟨_, first, later⟩ := SupplyRefresh.returned_from_bind returned
    exact (ih later).trans (load_one_keeps_env first)

/-- Every successful source load preserves earlier lookups and supplies
only requested misses. Prices are keyed by asset and indexes by market.
The equations also expose unchanged lookups for unrequested keys. -/
theorem load_markets_lookups {start next : context.Context} {keys : List types.HubAssetKey}
    (returned : context.Context.load_markets start keys = ok next) :
    (∀ asset,
      mapLookup next.token_prices asset = (mapLookup start.token_prices asset).or
        (if ∃ k ∈ keys, k.asset = asset then oraclePrice start.env asset else none)) ∧
    (∀ key,
      mapLookup next.market_indexes key = (mapLookup start.market_indexes key).or
        (if key ∈ keys then some (poolIndex start.env key) else none)) := by
  unfold context.Context.load_markets at returned
  induction keys generalizing start next with
  | nil =>
    have same : start = next := Result.ok_injective returned
    subst next
    simp
  | cons key keys ih =>
    simp only [List.foldlM_cons, bind_tc_eq] at returned
    obtain ⟨middle, first, later⟩ := SupplyRefresh.returned_from_bind returned
    obtain ⟨firstPrice, firstIndex⟩ := load_one_lookups first
    obtain ⟨laterPrice, laterIndex⟩ := ih later
    constructor
    · intro asset
      rw [laterPrice, firstPrice, load_one_keeps_env first]
      by_cases here : key.asset = asset <;> by_cases later : ∃ k ∈ keys, k.asset = asset <;>
        cases mapLookup start.token_prices asset <;> cases oraclePrice start.env asset <;>
        simp [here, later]
    · intro query
      rw [laterIndex, firstIndex, load_one_keeps_env first]
      by_cases here : query = key <;> by_cases later : query ∈ keys <;>
        cases mapLookup start.market_indexes query <;>
        simp [List.mem_cons, here, later, eq_comm (a := key) (b := query)]

/-- All requested assets absent from the source cache can be fetched. -/
def PricesResolve (start : context.Context) (keys : List types.HubAssetKey) : Prop :=
  ∀ key ∈ keys, mapLookup start.token_prices key.asset = none →
    ∃ price, oraclePrice start.env key.asset = some price

theorem load_markets_returns_iff (start : context.Context) (keys : List types.HubAssetKey) :
    (∃ next, context.Context.load_markets start keys = ok next) ↔ PricesResolve start keys := by
  unfold context.Context.load_markets
  induction keys generalizing start with
  | nil =>
    change (∃ next, ok start = ok next) ↔ PricesResolve start []
    simp [PricesResolve]
  | cons key keys ih =>
    simp only [List.foldlM_cons, bind_tc_eq]
    constructor
    · rintro ⟨next, returned⟩ requested member absent
      obtain ⟨middle, first, later⟩ := SupplyRefresh.returned_from_bind returned
      rcases List.mem_cons.mp member with rfl | inTail
      · have somePrice := (load_one_returns_iff start requested).mp ⟨middle, first⟩
        cases fetched : oraclePrice start.env requested.asset
        · simp [absent, fetched] at somePrice
        · exact ⟨_, rfl⟩
      · have tailResolves := (ih middle).mp ⟨next, later⟩
        obtain ⟨firstPrice, _⟩ := load_one_lookups first
        cases fetched : oraclePrice start.env requested.asset with
        | some price => exact ⟨price, rfl⟩
        | none =>
          have stillAbsent : mapLookup middle.token_prices requested.asset = none := by
            simp [firstPrice, absent, fetched]
          obtain ⟨price, found⟩ := tailResolves requested inTail stillAbsent
          simp [load_one_keeps_env first, fetched] at found
    · intro resolves
      have firstPrice :
          ((mapLookup start.token_prices key.asset).or (oraclePrice start.env key.asset)).isSome := by
        cases cached : mapLookup start.token_prices key.asset with
        | some price => simp
        | none =>
          obtain ⟨price, found⟩ := resolves key (by simp) cached
          simp [found]
      obtain ⟨middle, first⟩ := (load_one_returns_iff start key).mpr firstPrice
      obtain ⟨firstLookup, _⟩ := load_one_lookups first
      have tailResolves : PricesResolve middle keys := by
        intro requested member absent
        rw [load_one_keeps_env first]
        apply resolves requested (List.mem_cons_of_mem _ member)
        rw [firstLookup] at absent
        cases cached : mapLookup start.token_prices requested.asset with
        | none => rfl
        | some price => simp [cached] at absent
      obtain ⟨next, later⟩ := (ih middle).mpr tailResolves
      exact ⟨next, by simp [first, later]⟩

/-- A successful load serves every requested portfolio key. -/
theorem load_markets_serves {start next : context.Context} {keys : List types.HubAssetKey}
    (returned : context.Context.load_markets start keys = ok next) :
    ∀ key ∈ keys, Serves next key := by
  have resolves := (load_markets_returns_iff start keys).mp ⟨next, returned⟩
  obtain ⟨prices, indexes⟩ := load_markets_lookups returned
  intro key member
  refine ⟨?_, ?_⟩
  · have requested : ∃ k ∈ keys, k.asset = key.asset := ⟨key, member, rfl⟩
    cases cached : mapLookup start.token_prices key.asset with
    | none =>
      obtain ⟨price, found⟩ := resolves key member cached
      exact ⟨price, by simp [prices, cached, requested, found]⟩
    | some price => exact ⟨price, by simp [prices, cached]⟩
  · cases cached : mapLookup start.market_indexes key with
    | none => exact ⟨poolIndex start.env key, by simp [indexes, cached, member]⟩
    | some index => exact ⟨index, by simp [indexes, cached]⟩

end ControllerAeneas.Proofs.SupplySourceMarkets
