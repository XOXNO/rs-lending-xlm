import ControllerAeneas.Proofs.Model
import ControllerAeneas.Proofs.SupplyPayments

open Aeneas Aeneas.Std Result ControlFlow controller_aeneas

namespace ControllerAeneas.Proofs.SupplyDeposit

local notation "fromReceipt" => positions.supply_deposit.supply_entry_from_receipt
local notation "prepareEntry" => positions.supply_deposit.prepare_supply_entry
local notation "prepareLoop" => positions.supply_deposit.prepare_supply_batch_loop

/-- The production constructor copies the measured amount and market unchanged.
It takes old shares from the resolved account, using zero for an absent market. -/
theorem supply_entry_from_receipt_exact (account : types.Account) (market : types.HubAssetKey)
    (listing : types.AssetConfig) (received : I128) :
    fromReceipt account market listing received =
      ok ⟨⟨⟨((mapLookup account.supply_positions market).map (·.scaled_amount)).getD 0#i128⟩,
        received, market⟩⟩ := by
  have action (position : types.AccountPosition) :
      positions.make_pool_action (core.convert.IntoFrom
        types.ScaledPositionRaw.Insts.CoreConvertFromShared0AccountPosition)
        position received market =
          ok ⟨⟨position.scaled_amount⟩, received, market⟩ := by
    simp [positions.make_pool_action, core.convert.IntoFrom.into,
      types.ScaledPositionRaw.Insts.CoreConvertFromShared0AccountPosition.from, math.fp.Ray.raw]
  cases lookup : mapLookup account.supply_positions market with
  | none =>
    simp [positions.supply_deposit.supply_entry_from_receipt,
      types.Account.get_or_create_supply_position, SupplyPayments.clone_key, map_get_eq,
      lookup, core.option.Option.map, core.option.Option.unwrap_or, action, math.fp.Ray.ZERO]
  | some raw =>
    obtain ⟨position, converted, shares, _⟩ := spec_imp_eq_ok (account_position_from_spec raw)
    simp [positions.supply_deposit.supply_entry_from_receipt,
      types.Account.get_or_create_supply_position, SupplyPayments.clone_key, map_get_eq,
      lookup, core.option.Option.map, core.option.Option.unwrap_or,
      types.Account.get_or_create_supply_position.closure.Insts.CoreOpsFunctionFnOnceTupleAccountPositionRawAccountPosition.call_once,
      converted, action, shares]

theorem prepare_entry_uses_receipt (env caller account cache pool market requested listing next received)
    (listed : context.Context.require_spoke_asset cache account.spoke_id market = ok (listing, next))
    (measured : payment_legs.transfer_amount_measured env market.asset caller pool requested
      .AmountMustBePositive = ok received) :
    prepareEntry env caller account cache pool market requested =
      ok (⟨⟨⟨((mapLookup account.supply_positions market).map (·.scaled_amount)).getD 0#i128⟩,
        received, market⟩⟩, next) := by
  simp [positions.supply_deposit.prepare_supply_entry, listed, measured,
    supply_entry_from_receipt_exact]

noncomputable def prepareRows (env : aeneas_soroban_shim.Env)
    (caller : aeneas_soroban_shim.Address) (account : types.Account)
    (pool : aeneas_soroban_shim.Address) :
    List (types.HubAssetKey × I128) → context.Context → List types.PoolSupplyEntry →
      Result (List types.PoolSupplyEntry × context.Context)
  | [], cache, entries => ok (entries, cache)
  | (key, requested) :: rest, cache, entries => do
    let (entry, next) ← prepareEntry env caller account cache pool key requested
    prepareRows env caller account pool rest next (entries ++ [entry])

private theorem batch_step (env caller account pool rows cache entries) :
    prepareLoop rows env caller account cache pool entries = (do
      let step ← positions.supply_deposit.prepare_supply_batch_loop.body env caller account
        pool rows cache entries
      match step with
      | .done result => ok result
      | .cont (rest, next, accumulated) =>
        prepareLoop rest env caller account next pool accumulated) := by
  conv => lhs; unfold positions.supply_deposit.prepare_supply_batch_loop; rw [loop]
  congr 1
  funext result
  cases result <;> rfl

private theorem batch_uses_rows (env caller account pool)
    (rows : List (types.HubAssetKey × I128)) (cache entries) :
    prepareLoop rows env caller account cache pool entries =
      prepareRows env caller account pool rows cache entries := by
  induction rows generalizing cache entries with
  | nil =>
    rw [batch_step]
    simp [positions.supply_deposit.prepare_supply_batch_loop.body, prepareRows,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next]
  | cons row rest ih =>
    rcases row with ⟨key, requested⟩
    rw [batch_step]
    simp [positions.supply_deposit.prepare_supply_batch_loop.body, prepareRows,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
      aeneas_soroban_shim.Vec.push_back, Std.bind_assoc]
    congr 1
    funext pair
    obtain ⟨entry, next⟩ := pair
    simpa using ih next (entries ++ [entry])

/-- Supply prepares entries in payment order with a fixed old account. A
failed listing or transfer stops preparation before the Pool is invoked. -/
theorem prepare_supply_batch_exact (env caller account rows cache pool) :
    positions.supply_deposit.prepare_supply_batch env caller account rows cache pool =
      prepareRows env caller account pool rows cache [] := by
  simp [positions.supply_deposit.prepare_supply_batch, aeneas_soroban_shim.Vec.new,
    aeneas_soroban_shim.Vec.iter, batch_uses_rows]

/-- After admission, only indebted accounts run price discovery. The
prepared entries are the arguments to the child call, and those same
entries are paired with its returned mutations. -/
theorem deposit_orders_effects (env caller account rows cache) :
    positions.supply_deposit.process_deposit env caller account rows cache = (do
      let checked ← positions.validate_position_entry_gates env account rows cache .Deposit
      let (fundingAccount, priced) ←
        if (account.borrow_positions : List _).isEmpty then ok (account, checked)
        else do
          let (sameAccount, assets) ← positions.supply_deposit.process_deposit_loop rows account []
          let loaded ← context.Context.fetch_prices checked assets
          ok (sameAccount, loaded)
      let (pool, resolved) ← context.Context.cached_pool_address priced
      let (entries, prepared) ← prepareRows env caller fundingAccount pool rows resolved []
      let mutations ← external.pool.pool_supply_call env pool entries
      positions.supply_deposit.merge_supply_batch env fundingAccount entries mutations prepared) := by
  simp only [positions.supply_deposit.process_deposit, types.Account.debt_free,
    aeneas_soroban_shim.Map.is_empty, aeneas_soroban_shim.Vec.new,
    aeneas_soroban_shim.Vec.iter, bind_ok, prepare_supply_batch_exact]
  congr 1
  funext checked
  split <;> simp_all [Std.bind_assoc]
  congr 1
  funext value
  obtain ⟨fundingAccount, assets⟩ := value
  simp [Std.bind_assoc]

end ControllerAeneas.Proofs.SupplyDeposit
