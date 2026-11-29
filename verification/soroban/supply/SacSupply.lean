import SorobanLean.Host.LinkedLedger
import Init.Data.String.Lemmas.Pattern.TakeDrop.String
import ReceiptSubtraction
import TransferRequest

namespace LendingSupply

open SorobanLean.Host SorobanLean.Wasm

private theorem except_bind_success {ε α β : Type} {action : Except ε α}
    {next : α → Except ε β} {result : β} (ran : action.bind next = .ok result) :
    ∃ value, action = .ok value ∧ next value = .ok result := by
  cases action <;> simp_all [Except.bind]

private theorem except_map_success {ε α β : Type} {action : Except ε α}
    {next : α → β} {result : β} (ran : action.map next = .ok result) :
    ∃ value, action = .ok value ∧ next value = result := by
  cases action <;> simp_all [Except.map]

private theorem source_account_auth_keeps_balances (before after : GuestLedger.State)
    (payer : SacClassic.AccountId)
    (authorized : StellarAsset.authorize before (.account payer) = .ok after) :
    after.store = before.store ∧ after.classic = before.classic := by
  unfold StellarAsset.authorize at authorized
  obtain ⟨_, _, returned⟩ := except_bind_success authorized
  rw [← Except.ok.inj returned]
  exact ⟨rfl, rfl⟩

private theorem sac_extension_keeps_balances (ctx : GuestLedger.Context)
    (before after : GuestLedger.State)
    (renewed : StellarAsset.extend ctx before = .ok after) :
    after.store = before.store ∧ after.classic = before.classic := by
  unfold StellarAsset.extend at renewed
  obtain ⟨_, _, returned⟩ := except_bind_success renewed
  rw [← Except.ok.inj returned]
  exact ⟨rfl, rfl⟩

private theorem account_debit_effect (ctx : GuestLedger.Context)
    (before after : GuestLedger.State) (payer : SacClassic.AccountId) (amount : Int)
    (spent : StellarAsset.spend ctx before (.account payer) amount = .ok after) :
    ∃ asset, SacMetadata.asset ctx.storage before.store = .ok asset ∧
      SacClassic.applyDelta (StellarAsset.classicContext ctx) asset before.classic payer (-amount) =
        .ok after.classic ∧ after.store = before.store := by
  change ((SacMetadata.asset ctx.storage before.store).bind fun asset =>
    (SacClassic.authorized (StellarAsset.classicContext ctx) asset before.classic payer).bind
      fun allowed =>
      if allowed then
        if amount > SacClassic.maxI64 then .error SacClassic.amountOverflow
        else (SacClassic.applyDelta (StellarAsset.classicContext ctx) asset before.classic payer
          (-amount)).bind fun classic => .ok { before with classic }
      else .error (.hostError 0 11)) = .ok after at spent
  obtain ⟨asset, identified, authorized⟩ := except_bind_success spent
  obtain ⟨allowed, _, debited⟩ := except_bind_success authorized
  by_cases tooLarge : amount > SacClassic.maxI64 <;> cases allowed <;>
    simp [tooLarge] at debited
  obtain ⟨_, updated, returned⟩ := except_bind_success debited
  rw [← Except.ok.inj returned]
  exact ⟨asset, identified, updated, rfl⟩

private theorem debit_existing_trustline (ctx : SacClassic.Context) (state after : SacClassic.State)
    (asset : ContractId.Asset) (issuer payer : SacClassic.AccountId)
    (line : SacClassic.Trustline) (amount : Int)
    (issued : SacClassic.issuer asset = some issuer) (different : issuer ≠ payer)
    (existing : state.trustlines asset payer = some line)
    (debited : SacClassic.applyDelta ctx asset state payer (-amount) = .ok after) :
    after = state.putTrustline asset payer { line with balance := line.balance - amount } := by
  unfold SacClassic.applyDelta at debited
  by_cases fits : SacClassic.fitsI64 (-amount)
  · simp only [fits, ite_false, Pure.pure, Except.pure,
      Bind.bind, Except.bind, issued, different] at debited
    obtain ⟨entry, found, changed⟩ := except_bind_success debited
    have sameEntry : entry = line := by
      unfold SacClassic.readTrustline at found
      simp [existing, Bind.bind] at found
      obtain ⟨_, _, value⟩ := except_bind_success found
      exact (Except.ok.inj value).symm
    subst entry
    obtain ⟨bounds, _, changed⟩ := except_bind_success changed
    obtain ⟨balance, changedBalance, committed⟩ := except_bind_success changed
    have exactBalance := (SacClassic.changed_balance_effect _ _ _ _ changedBalance).1
    change ((SacClassic.enforce ctx (.trustline asset payer) .readWrite).bind fun _ =>
      .ok (state.putTrustline asset payer { line with balance })) = .ok after at committed
    obtain ⟨_, _, assembled⟩ := except_bind_success committed
    rw [← Except.ok.inj assembled, exactBalance, Int.sub_eq_add_neg]
  · simp [fits, Bind.bind, Except.bind, throw, throwThe, MonadExceptOf.throw] at debited

/-- A successful nonissuer SAC transfer debits exactly the payer's trustline
    and credits the existing Pool balance by the same amount. The Pool's
    balance slot is the only contract data slot changed. -/
private theorem sac_transfer_existing_pool_with_bounds
    (ctx : GuestLedger.Context) (before after : GuestLedger.State)
    (payer issuer : SacClassic.AccountId) (pool : Auth.ContractId) (amount : Int)
    (asset : ContractId.Asset) (line : SacClassic.Trustline) (balance : SacContractBalance.BalanceValue)
    (identified : SacMetadata.asset ctx.storage before.store = .ok asset)
    (issued : SacClassic.issuer asset = some issuer) (different : issuer ≠ payer)
    (trustline : before.classic.trustlines asset payer = some line)
    (existing : SacContractBalance.read ctx.storage before.store pool = .ok (some balance))
    (executed : StellarAsset.transfer ctx before (.account payer) (.contract pool) none amount =
      .ok after) :
    let balanceSlot := ctx.storage.slot .persistent (SacContractBalance.key pool)
    SacContractBalance.Fits (balance.amount + amount) ∧
      after.classic = before.classic.putTrustline asset payer { line with balance := line.balance - amount } ∧
      Storage.valueAt after.store balanceSlot =
        some ⟨SacContractBalance.encode { balance with amount := balance.amount + amount }, none⟩ ∧
      ∀ slot, slot ≠ balanceSlot → after.store slot = before.store slot := by
  unfold StellarAsset.transfer at executed
  by_cases negative : amount < 0
  · simp [negative, Bind.bind, Except.bind, throw, throwThe, MonadExceptOf.throw] at executed
  · simp only [ite_eq_right negative] at executed
    obtain ⟨checked, authorized, next⟩ := except_bind_success executed
    obtain ⟨live, renewed, moved⟩ := except_bind_success next
    change ((StellarAsset.spend ctx live (.account payer) amount).bind fun spent =>
      (StellarAsset.receive ctx spent (.contract pool) amount).bind fun received =>
      (StellarAsset.transferEvent ctx received (.account payer) (.contract pool) none amount).bind
        fun events => .ok { received with events }) = .ok after at moved
    obtain ⟨spent, debited, next⟩ := except_bind_success moved
    obtain ⟨received, credited, emitted⟩ := except_bind_success next
    obtain ⟨_, _, returned⟩ := except_bind_success emitted
    obtain ⟨actualAsset, resolved, applied, spendStore⟩ :=
      account_debit_effect ctx live spent payer amount debited
    obtain ⟨authStore, authClassic⟩ := source_account_auth_keeps_balances before checked payer authorized
    obtain ⟨renewStore, renewClassic⟩ := sac_extension_keeps_balances ctx checked live renewed
    have liveStore := renewStore.trans authStore
    have preCredit := spendStore.trans liveStore
    have preDebit := renewClassic.trans authClassic
    rw [liveStore, identified] at resolved
    have assetMatches := Except.ok.inj resolved
    subst actualAsset
    rw [preDebit] at applied
    have exactDebit := debit_existing_trustline _ _ _ _ _ _ _ _ issued different trustline applied
    let policy (check : SacClassic.Context → ContractId.Asset → SacClassic.State → Except Trap Bool) :
        SacContractBalance.IssuerFlag :=
      fun _ => (SacMetadata.asset ctx.storage spent.store).bind fun asset =>
        check (StellarAsset.classicContext ctx) asset spent.classic
    change (SacContractBalance.receive ctx.storage ctx.time spent.store pool amount
      (policy SacClassic.authRequired) (policy SacClassic.clawbackEnabled)).map
        (fun store => { spent with store }) = .ok received at credited
    obtain ⟨store, written, rfl⟩ := except_map_success credited
    have prior : SacContractBalance.read ctx.storage spent.store pool = .ok (some balance) := by
      rw [preCredit]
      exact existing
    obtain ⟨_, fits, credit, frame⟩ :=
      SacContractBalance.receive_existing_effect _ _ _ _ _ _ _ _ _ prior written
    rw [← Except.ok.inj returned]
    exact ⟨fits, exactDebit, credit, fun slot outside => (frame slot outside).trans (congrFun preCredit slot)⟩

/-- A successful transfer changes the payer's trustline and the Pool's
    persistent SAC balance by the exact signed amount. -/
theorem sac_transfer_existing_pool_exact
    (ctx : GuestLedger.Context) (before after : GuestLedger.State)
    (payer issuer : SacClassic.AccountId) (pool : Auth.ContractId) (amount : Int)
    (asset : ContractId.Asset) (line : SacClassic.Trustline) (balance : SacContractBalance.BalanceValue)
    (identified : SacMetadata.asset ctx.storage before.store = .ok asset)
    (issued : SacClassic.issuer asset = some issuer) (different : issuer ≠ payer)
    (trustline : before.classic.trustlines asset payer = some line)
    (existing : SacContractBalance.read ctx.storage before.store pool = .ok (some balance))
    (executed : StellarAsset.transfer ctx before (.account payer) (.contract pool) none amount =
      .ok after) :
    let balanceSlot := ctx.storage.slot .persistent (SacContractBalance.key pool)
    after.classic = before.classic.putTrustline asset payer { line with balance := line.balance - amount } ∧
      Storage.valueAt after.store balanceSlot =
        some ⟨SacContractBalance.encode { balance with amount := balance.amount + amount }, none⟩ ∧
      ∀ slot, slot ≠ balanceSlot → after.store slot = before.store slot :=
  (sac_transfer_existing_pool_with_bounds ctx before after payer issuer pool amount asset line balance
    identified issued different trustline existing executed).2

def sacSupplyRequest (token : Auth.ContractId) (payer : SacClassic.AccountId)
    (pool : Auth.ContractId) (amount : BitVec 128) : GuestCall.Request :=
  TransferRequest.request token payer pool amount

def sacContext (ctx : GuestLedger.Context) (token : Auth.ContractId) : GuestLedger.Context :=
  { ctx with storage := { ctx.storage with currentContract := token } }

def sacAlreadyOnStack (parent : GuestLedger.State) (token : Auth.ContractId) : Bool :=
  (parent.auth.frames.filter (·.isContractCall)).any (·.contract == token)

private theorem sac_supply_args_encode (token : Auth.ContractId) (payer : SacClassic.AccountId)
    (pool : Auth.ContractId) (amount : BitVec 128) :
    ∃ argv objects, GuestLedger.encodeArgs (sacSupplyRequest token payer pool amount).args =
      .ok (argv, objects) := by
  by_cases small : -(2^55 : Int) ≤ amount.toInt ∧ amount.toInt < 2^55
  · change -36028797018963968 ≤ amount.toInt ∧ amount.toInt < 36028797018963968 at small
    simp [sacSupplyRequest, TransferRequest.request, GuestLedger.encodeArgs, GuestInt256.encode, GuestInt256.encode_int128_spec,
      GuestObjects.encode, GuestObjects.alloc, small, ForIn.forIn, Bind.bind, Except.bind, Pure.pure, Except.pure]
  · change ¬(-36028797018963968 ≤ amount.toInt ∧ amount.toInt < 36028797018963968) at small
    simp [sacSupplyRequest, TransferRequest.request, GuestLedger.encodeArgs, GuestInt256.encode, GuestInt256.encode_int128_spec,
      GuestObjects.encode, GuestObjects.alloc, small, ForIn.forIn, Bind.bind, Except.bind, Pure.pure, Except.pure]

def sacBalanceRequest (token pool : Auth.ContractId) : GuestCall.Request :=
  ⟨token, "balance", [.contractAddress pool]⟩

private inductive SupplySacOperation where
  | balance (pool : Auth.ContractId)
  | transfer (payer : SacClassic.AccountId) (pool : Auth.ContractId) (amount : BitVec 128)

private def SupplySacOperation.request (token : Auth.ContractId) : SupplySacOperation → GuestCall.Request
  | .balance pool => sacBalanceRequest token pool
  | .transfer payer pool amount => sacSupplyRequest token payer pool amount

private def SupplySacOperation.execute (ctx : GuestLedger.Context) (child : GuestLedger.State) :
    SupplySacOperation → Except Trap (RuntimeVal × GuestLedger.State)
  | .balance pool => StellarAsset.invoke ctx child "balance" [.contractAddress pool]
  | .transfer payer pool amount =>
      (StellarAsset.transfer ctx child (.account payer) (.contract pool) none amount.toInt).bind
        (fun next => .ok (.void, next))

private theorem linked_sac_child_step (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context)
    (fuel depth : Nat) (parent : GuestLedger.State) (token : Auth.ContractId) (operation : SupplySacOperation)
    (argv : Array Value) (objects : GuestObjects.Table)
    (available : sacAlreadyOnStack parent token = false)
    (resolved : LinkedLedger.resolve registry (sacContext ctx token) parent = .ok .stellarAsset)
    (encoded : GuestLedger.encodeArgs (operation.request token).args = .ok (argv, objects))
    (sourceAuth : match operation with
      | .balance _ => True
      | .transfer .. => parent.signedAuthorization = none) :
    let request := operation.request token
    let child := LinkedLedger.enterChild parent request objects
    LinkedLedger.runChild registry ctx fuel (depth + 1) request parent =
      match operation.execute (sacContext ctx token) child with
      | .ok (value, next) => (.ok value, LinkedLedger.leaveChild parent next token)
      | .error trap => (.error trap, LinkedLedger.rollbackChild parent child) := by
  intro request child
  have target : request.contractId = token := by cases operation <;> rfl
  have notOnStack : sacAlreadyOnStack parent request.contractId = false := by
    simpa [target] using available
  have resolvedTarget : LinkedLedger.resolve registry (sacContext ctx request.contractId) parent =
      .ok .stellarAsset := by rw [target, resolved]
  unfold LinkedLedger.runChild
  change (if sacAlreadyOnStack parent request.contractId then
    (Except.error GuestCall.invalidAction, parent) else _) = _
  rw [notOnStack]
  simp only [Bool.false_eq_true, ↓reduceIte]
  -- Expose preparation without depending on the names of private evaluator definitions.
  let readySAC : Except Trap (LinkedLedger.Executable (Module × VM.Instance × UInt32)) := do
    match ← LinkedLedger.resolve registry (sacContext ctx request.contractId) parent with
      | .stellarAsset => pure LinkedLedger.Executable.stellarAsset
      | .wasm artifact => do
        let wasm := artifact.loaded.core
        LinkedLedger.link wasm
        let inst ← (VM.instantiate wasm).mapError (fun
          | .unreachable => .hostError 1 6
          | .integer _ => .hostError 1 0
          | .memory _ => .hostError 1 1
          | .uninitializedElement | .unknownExport => .hostError 1 3
          | .indirectCallTypeMismatch => .hostError 1 8
          | other => other)
        pure (.wasm (wasm, inst, artifact.loaded.interfaceVersion.protocol))
  let prepareSAC : Except Trap (LinkedLedger.Executable (Module × VM.Instance × UInt32) ×
      Array Value × GuestObjects.Table) := do
    let executable ← readySAC
    let (args, table) ← GuestLedger.encodeArgs request.args
    pure (executable, args, table)
  change (match prepareSAC with | .error trap => (Except.error trap, parent) | .ok (executable, args, table) => _) = _
  have ready : prepareSAC = .ok (.stellarAsset, argv, objects) := by
    have encodedRequest : GuestLedger.encodeArgs request.args = .ok (argv, objects) := encoded
    simp [prepareSAC, readySAC, resolvedTarget, encodedRequest, Bind.bind, Except.bind, Pure.pure, Except.pure]
  rw [ready]
  dsimp only
  simp only [Bool.false_eq_true, ↓reduceIte]
  let exit := fun (returned : Except Trap RuntimeVal × GuestLedger.State) =>
    match returned.1 with
    | .error trap => (Except.error trap, LinkedLedger.rollbackChild parent returned.2)
    | .ok value => (Except.ok value, LinkedLedger.leaveChild parent returned.2 request.contractId)
  change exit _ = _
  refine Eq.trans (b := exit (match operation.execute (sacContext ctx token) child with
    | .error trap => (.error trap, child)
    | .ok (value, next) => (.ok value, next))) ?_ ?_
  · cases operation with
    | balance _ => rfl'
    | transfer payer pool amount =>
      cases parent with
      | mk store auth callerObjects ttl events prngBase prngFrame inadmissible classic delegated signed =>
        change signed = none at sourceAuth
        subst signed
        rfl'
  · cases operation.execute (sacContext ctx token) child with
    | error _ => rfl
    | ok result => cases result; simp [exit, target]

/-- Reduce a resolved linked SAC child to its native-host transfer. Both the
    success path and the rollback on transfer failure are part of the result. -/
theorem linked_sac_supply_step (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context)
    (fuel depth : Nat) (parent : GuestLedger.State) (token : Auth.ContractId) (payer : SacClassic.AccountId)
    (pool : Auth.ContractId) (amount : BitVec 128) (argv : Array Value) (objects : GuestObjects.Table)
    (available : sacAlreadyOnStack parent token = false)
    (resolved : LinkedLedger.resolve registry (sacContext ctx token) parent = .ok .stellarAsset)
    (encoded : GuestLedger.encodeArgs (sacSupplyRequest token payer pool amount).args = .ok (argv, objects))
    (sourceAuth : parent.signedAuthorization = none) :
    let request := sacSupplyRequest token payer pool amount
    let child := LinkedLedger.enterChild parent request objects
    LinkedLedger.runChild registry ctx fuel (depth + 1) request parent =
      match StellarAsset.transfer (sacContext ctx token) child (.account payer)
          (.contract pool) none amount.toInt with
      | .ok next => (.ok .void, LinkedLedger.leaveChild parent next token)
      | .error trap => (.error trap, LinkedLedger.rollbackChild parent child) := by
  dsimp only
  have stepped := linked_sac_child_step registry ctx fuel depth parent token (.transfer payer pool amount)
    argv objects available resolved encoded sourceAuth
  dsimp only [SupplySacOperation.request, SupplySacOperation.execute] at stepped
  rw [stepped]
  cases StellarAsset.transfer (sacContext ctx token)
    (LinkedLedger.enterChild parent (sacSupplyRequest token payer pool amount) objects)
    (.account payer) (.contract pool) none amount.toInt <;> rfl

private theorem sac_balance_args_encode (token pool : Auth.ContractId) :
    ∃ argv objects, GuestLedger.encodeArgs (sacBalanceRequest token pool).args = .ok (argv, objects) := by
  simp [sacBalanceRequest, GuestLedger.encodeArgs, GuestInt256.encode, GuestObjects.alloc, ForIn.forIn,
    Bind.bind, Except.bind, Pure.pure, Except.pure]

/-- The linked balance child dispatches the resolved native SAC's balance export. -/
theorem linked_sac_balance_step (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context)
    (fuel depth : Nat) (parent : GuestLedger.State) (token pool : Auth.ContractId)
    (available : sacAlreadyOnStack parent token = false)
    (resolved : LinkedLedger.resolve registry (sacContext ctx token) parent = .ok .stellarAsset) :
    ∃ objects, let request := sacBalanceRequest token pool
      let child := LinkedLedger.enterChild parent request objects
      LinkedLedger.runChild registry ctx fuel (depth + 1) request parent =
        match StellarAsset.invoke (sacContext ctx token) child "balance" [.contractAddress pool] with
        | .ok (value, next) => (.ok value, LinkedLedger.leaveChild parent next token)
        | .error trap => (.error trap, LinkedLedger.rollbackChild parent child) := by
  obtain ⟨argv, objects, encoded⟩ := sac_balance_args_encode token pool
  exact ⟨objects, linked_sac_child_step registry ctx fuel depth parent token (.balance pool)
    argv objects available resolved encoded trivial⟩

private theorem sac_balance_ttl_preserves_values (ctx : GuestLedger.StorageContext)
    (time : Storage.LedgerTime) (store next : GuestLedger.FrameStore) (pool : Auth.ContractId)
    (extended : SacContractBalance.extend ctx time store pool = .ok next) :
    ∀ slot, Storage.valueAt next slot = Storage.valueAt store slot := by
  let key := SacContractBalance.key pool
  let target := ctx.slot .persistent key
  let threshold := SacContractBalance.balanceThreshold
  let length := SacContractBalance.balanceExtension
  have accepted : Storage.extendContractDataTtl ctx store time .persistent key threshold length = .ok next := by
    change (Storage.extendContractDataTtl ctx store time .persistent key threshold length).mapError _ = _ at extended
    cases h : Storage.extendContractDataTtl ctx store time .persistent key threshold length <;>
      simp [h, Except.mapError] at extended
    simp [extended]
  intro slot
  by_cases same : slot = target
  · subst slot
    rw [Storage.extend_contract_data_ttl_spec] at accepted
    have ordered : ¬ length.toNat < threshold.toNat := by decide
    simp only [reduceCtorEq, ordered, ite_false] at accepted
    change (Storage.prepareTtl ctx store time target length).map _ = .ok next at accepted
    cases prepared : Storage.prepareTtl ctx store time target length with
    | error _ => simp [prepared, Except.map] at accepted
    | ok entry =>
      have before := Storage.prepare_ttl_entry ctx store time target length entry prepared
      by_cases renew : entry.remaining time ≤ threshold.toNat
      · simp [prepared, renew, Except.map] at accepted
        rw [← accepted]
        unfold Storage.valueAt
        rw [Storage.apply_ttl_at_slot _ _ _ _ before, before]
        rfl
      · simp [prepared, renew, Except.map] at accepted
        rw [← accepted]
  · unfold Storage.valueAt
    rw [Storage.extend_contract_data_ttl_other_slot ctx store next time .persistent key threshold length
      accepted slot same]

private theorem sac_balance_read_raw (ctx : GuestLedger.StorageContext) (store : GuestLedger.FrameStore)
    (pool : Auth.ContractId) (balance : SacContractBalance.BalanceValue)
    (existing : SacContractBalance.read ctx store pool = .ok (some balance)) :
    ∃ raw, SacContractBalance.readRaw ctx store pool = .ok (some raw) ∧
      SacContractBalance.decode raw = .ok balance := by
  unfold SacContractBalance.read at existing
  obtain ⟨entry, found, decoded⟩ := except_bind_success existing
  cases entry with
  | none => simp [Option.mapM, Pure.pure, Except.pure] at decoded
  | some raw =>
    cases ran : SacContractBalance.decode raw with
    | error _ => simp [Option.mapM, ran, Functor.map, Except.map] at decoded
    | ok value =>
      simp [Option.mapM, ran, Functor.map, Except.map] at decoded
      exact ⟨raw, found, by rw [ran, decoded]⟩

private theorem sac_balance_invocation_effect (ctx : GuestLedger.Context)
    (before next : GuestLedger.State) (pool : Auth.ContractId) (observed : RuntimeVal)
    (balance : SacContractBalance.BalanceValue)
    (existing : SacContractBalance.read ctx.storage before.store pool = .ok (some balance))
    (executed : StellarAsset.invoke ctx before "balance" [.contractAddress pool] = .ok (observed, next)) :
    observed = StellarAsset.intValue balance.amount ∧ next.classic = before.classic ∧
      next.signedAuthorization = before.signedAuthorization ∧
      ∀ slot, Storage.valueAt next.store slot = Storage.valueAt before.store slot := by
  obtain ⟨raw, found, decoded⟩ := sac_balance_read_raw ctx.storage before.store pool balance existing
  change ((StellarAsset.extend ctx before).bind fun live =>
    (StellarAsset.balance ctx live (.contract pool)).bind fun (amount, state) =>
      .ok (StellarAsset.intValue amount, state)) = .ok (observed, next) at executed
  obtain ⟨live, established, read⟩ := except_bind_success executed
  have ⟨sameStore, sameClassic⟩ := sac_extension_keeps_balances ctx before live established
  have sameAuth : live.signedAuthorization = before.signedAuthorization := by
    unfold StellarAsset.extend at established
    obtain ⟨_, _, returned⟩ := except_bind_success established
    rw [← Except.ok.inj returned]
  obtain ⟨⟨quantity, afterRead⟩, readBalance, returned⟩ := except_bind_success read
  change (SacContractBalance.balance ctx.storage ctx.time live.store pool).map
    (fun (amount, store) => (amount, { live with store })) = .ok (quantity, afterRead) at readBalance
  rw [sameStore] at readBalance
  obtain ⟨⟨measured, store⟩, balanced, projected⟩ := except_map_success readBalance
  change ((SacContractBalance.readRaw ctx.storage before.store pool).bind fun entry =>
    match entry with
    | none => .ok (0, before.store)
    | some raw => (SacContractBalance.extend ctx.storage ctx.time before.store pool).bind fun store =>
      (SacContractBalance.decode raw).bind fun value => .ok (value.amount, store)) =
        .ok (measured, store) at balanced
  rw [found] at balanced
  change ((SacContractBalance.extend ctx.storage ctx.time before.store pool).bind fun store =>
    (SacContractBalance.decode raw).bind fun value => .ok (value.amount, store)) =
      .ok (measured, store) at balanced
  rw [decoded] at balanced
  obtain ⟨renewed, extended, balanceResult⟩ := except_bind_success balanced
  have measuredExact : (balance.amount, renewed) = (measured, store) := Except.ok.inj balanceResult
  obtain ⟨rfl, rfl⟩ := Prod.mk.inj measuredExact
  have projection : (balance.amount, { live with store := renewed }) = (quantity, afterRead) := projected
  obtain ⟨rfl, rfl⟩ := Prod.mk.inj projection
  have same : (StellarAsset.intValue balance.amount, { live with store := renewed }) = (observed, next) :=
    Except.ok.inj returned
  obtain ⟨rfl, rfl⟩ := Prod.mk.inj same
  exact ⟨rfl, sameClassic, sameAuth,
    sac_balance_ttl_preserves_values ctx.storage ctx.time before.store renewed pool extended⟩

private theorem leave_child_keeps_data_values (parent child : GuestLedger.State)
    (token : Auth.ContractId) (slot : Storage.Slot Auth.ContractId RuntimeVal) :
    (Storage.valueAt (LinkedLedger.leaveChild parent child token).store slot).map (·.value) =
      (Storage.valueAt child.store slot).map (·.value) := by
  unfold Storage.valueAt
  simp only [LinkedLedger.leaveChild]
  split <;> cases child.store slot <;> rfl

/-- A successful linked SAC balance call reads the current payload. Any TTL
    renewal and object-handle cleanup preserve stored values and balances. -/
theorem linked_sac_balance_effect (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context)
    (fuel depth : Nat) (parent next : GuestLedger.State) (token pool : Auth.ContractId)
    (observed : RuntimeVal) (balance : SacContractBalance.BalanceValue)
    (available : sacAlreadyOnStack parent token = false)
    (resolved : LinkedLedger.resolve registry (sacContext ctx token) parent = .ok .stellarAsset)
    (existing : SacContractBalance.read (sacContext ctx token).storage parent.store pool = .ok (some balance))
    (executed : LinkedLedger.runChild registry ctx fuel (depth + 1) (sacBalanceRequest token pool) parent =
      (.ok observed, next)) :
    observed = StellarAsset.intValue balance.amount ∧ next.classic = parent.classic ∧
      (parent.signedAuthorization = none → next.signedAuthorization = none) ∧
      ∀ slot, (Storage.valueAt next.store slot).map (·.value) =
        (Storage.valueAt parent.store slot).map (·.value) := by
  obtain ⟨objects, step⟩ := linked_sac_balance_step registry ctx fuel depth parent token pool available resolved
  dsimp only at step
  rw [step] at executed
  let child := LinkedLedger.enterChild parent (sacBalanceRequest token pool) objects
  cases ran : StellarAsset.invoke (sacContext ctx token) child "balance" [.contractAddress pool] with
  | error trap =>
    change StellarAsset.invoke (sacContext ctx token)
      (LinkedLedger.enterChild parent (sacBalanceRequest token pool) objects) "balance" [.contractAddress pool] =
        .error trap at ran
    rw [ran] at executed
    have impossible : (Except.error trap : Except Trap RuntimeVal) = .ok observed := congrArg Prod.fst executed
    cases impossible
  | ok outcome =>
    obtain ⟨value, childAfter⟩ := outcome
    have ⟨observedValue, balances, auth, stored⟩ := sac_balance_invocation_effect (sacContext ctx token)
      child childAfter pool value balance existing ran
    change StellarAsset.invoke (sacContext ctx token)
      (LinkedLedger.enterChild parent (sacBalanceRequest token pool) objects) "balance" [.contractAddress pool] =
        .ok (value, childAfter) at ran
    rw [ran] at executed
    have results : (Except.ok value, LinkedLedger.leaveChild parent childAfter token) = (.ok observed, next) := executed
    obtain ⟨sameValue, rfl⟩ := Prod.mk.inj results
    have valueEq := Except.ok.inj sameValue
    subst observed
    refine ⟨observedValue, balances, ?_, ?_⟩
    · intro unsigned
      simp [LinkedLedger.leaveChild, auth, child, LinkedLedger.enterChild, unsigned]
    · intro slot
      rw [leave_child_keeps_data_values, stored slot]
      rfl

private theorem decoded_balance_fits (raw : RuntimeVal) (balance : SacContractBalance.BalanceValue)
    (decoded : SacContractBalance.decode raw = .ok balance) : SacContractBalance.Fits balance.amount := by
  unfold SacContractBalance.decode at decoded
  split at decoded
  · split at decoded
    · obtain ⟨_, _, fields⟩ := except_bind_success decoded
      obtain ⟨_, _, fields⟩ := except_bind_success fields
      obtain ⟨_, _, values⟩ := except_bind_success fields
      split at values
      · split at values
        · split at values
          · rw [← Except.ok.inj values]
            exact ⟨BitVec.le_toInt _, BitVec.toInt_lt⟩
          · contradiction
        · contradiction
      · contradiction
    · contradiction
  · contradiction

private theorem sac_asset_unchanged_by_balance (ctx : GuestLedger.StorageContext)
    (before next : GuestLedger.FrameStore)
    (payload : ∀ slot, (Storage.valueAt next slot).map (·.value) = (Storage.valueAt before slot).map (·.value)) :
    SacMetadata.asset ctx next = SacMetadata.asset ctx before := by
  unfold SacMetadata.asset SacMetadata.read
  rw [Storage.get_contract_data_spec, Storage.get_contract_data_spec]
  let slot := ctx.slot .instance SacMetadata.assetKey
  have same := payload slot
  cases permitted : Storage.enforce ctx slot .readOnly with
  | error _ => rfl
  | ok allowed =>
    cases allowed
    cases b : Storage.valueAt before slot <;> cases n : Storage.valueAt next slot <;>
      simp [b, n] at same <;>
      simp [same, Except.mapError, Except.map]

private theorem linked_sac_transfer_balance_payload (registry : LinkedLedger.Registry protocol)
    (ctx : GuestLedger.Context) (fuel depth : Nat) (parent next : GuestLedger.State)
    (token : Auth.ContractId) (payer issuer : SacClassic.AccountId) (pool : Auth.ContractId) (amount : BitVec 128)
    (asset : ContractId.Asset) (line : SacClassic.Trustline) (balance : SacContractBalance.BalanceValue)
    (available : sacAlreadyOnStack parent token = false)
    (resolved : LinkedLedger.resolve registry (sacContext ctx token) parent = .ok .stellarAsset)
    (sourceAuth : parent.signedAuthorization = none)
    (identified : SacMetadata.asset (sacContext ctx token).storage parent.store = .ok asset)
    (issued : SacClassic.issuer asset = some issuer) (different : issuer ≠ payer)
    (trustline : parent.classic.trustlines asset payer = some line)
    (existing : SacContractBalance.read (sacContext ctx token).storage parent.store pool = .ok (some balance))
    (executed : LinkedLedger.runChild registry ctx fuel (depth + 1) (sacSupplyRequest token payer pool amount) parent =
      (.ok .void, next)) :
    let slot := (sacContext ctx token).storage.slot .persistent (SacContractBalance.key pool)
    let credited := { balance with amount := balance.amount + amount.toInt }
    SacContractBalance.Fits credited.amount ∧
      (Storage.valueAt next.store slot).map (·.value) = some (SacContractBalance.encode credited) ∧
      next.classic = parent.classic.putTrustline asset payer { line with balance := line.balance - amount.toInt } := by
  obtain ⟨argv, objects, encoded⟩ := sac_supply_args_encode token payer pool amount
  have step := linked_sac_supply_step registry ctx fuel depth parent token payer pool amount argv objects
    available resolved encoded sourceAuth
  dsimp only at step
  rw [step] at executed
  cases moved : StellarAsset.transfer (sacContext ctx token)
      (LinkedLedger.enterChild parent (sacSupplyRequest token payer pool amount) objects)
      (.account payer) (.contract pool) none amount.toInt with
  | error trap =>
    rw [moved] at executed
    have impossible : (Except.error trap : Except Trap RuntimeVal) = .ok .void := congrArg Prod.fst executed
    cases impossible
  | ok childAfter =>
    rw [moved] at executed
    have result : LinkedLedger.leaveChild parent childAfter token = next := congrArg Prod.snd executed
    subst next
    obtain ⟨bounded, debited, stored, _⟩ := sac_transfer_existing_pool_with_bounds (sacContext ctx token)
      (LinkedLedger.enterChild parent (sacSupplyRequest token payer pool amount) objects) childAfter
      payer issuer pool amount.toInt asset line balance identified issued different trustline existing moved
    refine ⟨bounded, ?_, debited⟩
    rw [leave_child_keeps_data_values, stored]
    rfl

/-- Signed checked subtraction on the two runtime values returned by SAC. -/
def checkedSupplyReceipt (before after : RuntimeVal) : Option (BitVec 128) :=
  match before, after with
  | .int128 .signed pre, .int128 .signed post =>
    if post.ssubOverflow pre then none else some (post - pre)
  | _, _ => none

private theorem checked_supply_receipt_exact (initial : Int) (amount : BitVec 128)
    (preFits : SacContractBalance.Fits initial) (postFits : SacContractBalance.Fits (initial + amount.toInt)) :
    checkedSupplyReceipt (StellarAsset.intValue initial) (StellarAsset.intValue (initial + amount.toInt)) =
      some amount := by
  let pre := BitVec.ofInt 128 initial
  let post := BitVec.ofInt 128 (initial + amount.toInt)
  have preExact : pre.toInt = initial := BitVec.toInt_ofInt_eq_self (by decide) preFits.1 preFits.2
  have postExact : post.toInt = initial + amount.toInt :=
    BitVec.toInt_ofInt_eq_self (by decide) postFits.1 postFits.2
  have subtraction : post.toInt - pre.toInt = amount.toInt := by omega
  have amountFits : SacContractBalance.Fits amount.toInt := ⟨BitVec.le_toInt _, BitVec.toInt_lt⟩
  have noOverflow : post.ssubOverflow pre = false := by
    unfold BitVec.ssubOverflow
    rw [subtraction]
    exact Bool.or_eq_false_iff.mpr ⟨decide_eq_false (Int.not_le_of_gt amountFits.2),
      decide_eq_false (Int.not_lt_of_ge amountFits.1)⟩
  have checked : post - pre = amount := by
    apply BitVec.eq_of_toInt_eq
    rw [BitVec.toInt_sub_of_not_ssubOverflow (by simp [noOverflow]), subtraction]
  change (if post.ssubOverflow pre then none else some (post - pre)) = _
  simp [noOverflow, checked]

def sacChildReady (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context)
    (token : Auth.ContractId) (state : GuestLedger.State) : Prop :=
  sacAlreadyOnStack state token = false ∧
    LinkedLedger.resolve registry (sacContext ctx token) state = .ok .stellarAsset

/-- Compose the three linked SAC child calls used to measure a supply receipt.
    Success returns the exact signed `i128` payment, with no subtraction
    overflow. The two reads preserve the debit and credited balance. -/
theorem linked_sac_measured_supply_receipt (registry : LinkedLedger.Registry protocol)
    (ctx : GuestLedger.Context) (fuel depth : Nat) (initial beforeTransfer beforePost final : GuestLedger.State)
    (token : Auth.ContractId) (payer issuer : SacClassic.AccountId) (pool : Auth.ContractId) (amount : BitVec 128)
    (asset : ContractId.Asset) (line : SacClassic.Trustline) (balance : SacContractBalance.BalanceValue)
    (pre post : RuntimeVal)
    (preReady : sacChildReady registry ctx token initial)
    (transferReady : sacChildReady registry ctx token beforeTransfer)
    (postReady : sacChildReady registry ctx token beforePost)
    (sourceAuth : initial.signedAuthorization = none)
    (identified : SacMetadata.asset (sacContext ctx token).storage initial.store = .ok asset)
    (issued : SacClassic.issuer asset = some issuer) (different : issuer ≠ payer)
    (trustline : initial.classic.trustlines asset payer = some line)
    (existing : SacContractBalance.read (sacContext ctx token).storage initial.store pool = .ok (some balance))
    (preRead : LinkedLedger.runChild registry ctx fuel (depth + 1) (sacBalanceRequest token pool) initial =
      (.ok pre, beforeTransfer))
    (transferred : LinkedLedger.runChild registry ctx fuel (depth + 1) (sacSupplyRequest token payer pool amount)
      beforeTransfer = (.ok .void, beforePost))
    (postRead : LinkedLedger.runChild registry ctx fuel (depth + 1) (sacBalanceRequest token pool) beforePost =
      (.ok post, final)) :
    let slot := (sacContext ctx token).storage.slot .persistent (SacContractBalance.key pool)
    checkedSupplyReceipt pre post = some amount ∧
      final.classic = initial.classic.putTrustline asset payer { line with balance := line.balance - amount.toInt } ∧
      (Storage.valueAt final.store slot).map (·.value) =
        some (SacContractBalance.encode { balance with amount := balance.amount + amount.toInt }) := by
  let storage := (sacContext ctx token).storage
  let slot := storage.slot .persistent (SacContractBalance.key pool)
  obtain ⟨preValue, preClassic, preAuth, prePayload⟩ := linked_sac_balance_effect registry ctx fuel depth initial
    beforeTransfer token pool pre balance preReady.1 preReady.2 existing preRead
  have samePool : SacContractBalance.read storage beforeTransfer.store pool = .ok (some balance) := by
    have prior : SacContractBalance.read storage initial.store pool = .ok (some balance) := existing
    have preserved := prePayload slot
    dsimp only [slot] at preserved
    unfold SacContractBalance.read SacContractBalance.readRaw at prior ⊢
    dsimp only at prior ⊢
    rw [preserved]
    exact prior
  have sameAsset : SacMetadata.asset storage beforeTransfer.store = .ok asset :=
    (sac_asset_unchanged_by_balance storage initial.store beforeTransfer.store prePayload).trans identified
  have sameLine : beforeTransfer.classic.trustlines asset payer = some line := by rw [preClassic, trustline]
  obtain ⟨bounded, credit, debit⟩ := linked_sac_transfer_balance_payload registry ctx fuel depth beforeTransfer
    beforePost token payer issuer pool amount asset line balance transferReady.1 transferReady.2
    (preAuth sourceAuth) sameAsset issued different sameLine samePool transferred
  let credited := { balance with amount := balance.amount + amount.toInt }
  obtain ⟨raw, rawRead, decoded⟩ := sac_balance_read_raw storage initial.store pool balance existing
  have readable : (Storage.enforce storage slot .readOnly).mapError GuestStorage.errorTrap = .ok () := by
    unfold SacContractBalance.readRaw at rawRead
    obtain ⟨access, allowed, _⟩ := except_bind_success rawRead
    cases access
    exact allowed
  have afterCredit : SacContractBalance.read storage beforePost.store pool = .ok (some credited) := by
    have readPayload : (Storage.valueAt beforePost.store slot).map (·.value) =
        some (SacContractBalance.encode credited) := credit
    dsimp only [slot] at readable readPayload
    simp [SacContractBalance.read, SacContractBalance.readRaw, readable, readPayload,
      SacContractBalance.decode_encode credited bounded, Option.mapM, Bind.bind, Except.bind, Pure.pure,
      Except.pure, Functor.map, Except.map]
  obtain ⟨postValue, postClassic, _, postPayload⟩ := linked_sac_balance_effect registry ctx fuel depth beforePost
    final token pool post credited postReady.1 postReady.2 afterCredit postRead
  refine ⟨?_, postClassic.trans (debit.trans ?_), (postPayload slot).trans credit⟩
  · rw [preValue, postValue]
    exact checked_supply_receipt_exact balance.amount amount (decoded_balance_fits raw balance decoded) bounded
  · rw [preClassic]

def invokeSupplyChild (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context)
    (fuel depth : Nat) : VM.Host GuestLedger.State :=
  GuestCall.invokeKeepingState (·.objects) (fun state objects => { state with objects })
    (LinkedLedger.runChild registry ctx fuel (depth + 1))


/-- The release's exact balance operands dispatch the linked SAC and marshal
the returned i128 into the caller's existing object table. -/
theorem linked_sac_balance_call_success (registry : LinkedLedger.Registry protocol)
    (ctx : GuestLedger.Context) (fuel depth typeIndex : Nat) (parent next : GuestLedger.State)
    (token pool : Auth.ContractId) (tokenWire vectorWire wire : BitVec 64)
    (value : BitVec 128) (objects : GuestObjects.Table) (memory : Option MemoryState)
    (decoded : GuestCall.decodeRequest parent.objects
      [.i64 tokenWire, .i64 BalanceRequest.balanceSymbol, .i64 vectorWire] =
        .ok (BalanceRequest.balanceRequest token pool))
    (returned : LinkedLedger.runChild registry ctx fuel (depth + 1)
      (sacBalanceRequest token pool) parent = (.ok (.int128 .signed value), next))
    (encoded : GuestInt256.encode parent.objects (.int128 .signed value) = .ok (wire, objects)) :
    invokeSupplyChild registry ctx fuel depth ⟨"d", "_", typeIndex⟩
      #[.i64 tokenWire, .i64 BalanceRequest.balanceSymbol, .i64 vectorWire] memory parent =
        ⟨.ok (some (.i64 wire)), memory, {next with objects}⟩ := by
  unfold invokeSupplyChild GuestCall.invokeKeepingState
  change (match GuestCall.decodeRequest parent.objects
      [.i64 tokenWire, .i64 BalanceRequest.balanceSymbol, .i64 vectorWire] with
    | .error trap => (⟨.error trap, memory, parent⟩ : VM.HostReply GuestLedger.State)
    | .ok request => _) = _
  rw [decoded]
  have external : (BalanceRequest.balanceRequest token pool).functionName.startsWith "__" = false := by
    change "balance".startsWith "__" = false
    rw [String.startsWith_string_eq_false_iff]
    decide
  simp only [external, Bool.false_eq_true, ↓reduceIte]
  change LinkedLedger.runChild registry ctx fuel (depth + 1)
    (BalanceRequest.balanceRequest token pool) parent = _ at returned
  rw [returned]
  change (match GuestInt256.encode parent.objects (.int128 .signed value) with
    | .error trap => (⟨.error trap, memory, parent⟩ : VM.HostReply GuestLedger.State)
    | .ok (wire, table) => ⟨.ok (some (.i64 wire)), memory, {next with objects := table}⟩) = _
  rw [encoded]

/-- The Controller's plain call import dispatches `transfer(payer, pool, amount)`
    to the linked SAC. The replies expose the exact caller state after child
    commit or rollback, and the guest memory is preserved. -/
theorem linked_sac_supply_call_step (registry : LinkedLedger.Registry protocol)
    (ctx : GuestLedger.Context) (fuel depth typeIndex : Nat) (parent : GuestLedger.State)
    (token : Auth.ContractId) (payer : SacClassic.AccountId) (pool : Auth.ContractId)
    (amount : BitVec 128) (args : Array Value) (memory : Option MemoryState)
    (available : sacAlreadyOnStack parent token = false)
    (resolved : LinkedLedger.resolve registry (sacContext ctx token) parent = .ok .stellarAsset)
    (sourceAuth : parent.signedAuthorization = none)
    (decoded : GuestCall.decodeRequest parent.objects args.toList = .ok (sacSupplyRequest token payer pool amount)) :
    ∃ objects, let request := sacSupplyRequest token payer pool amount
      let child := LinkedLedger.enterChild parent request objects
      invokeSupplyChild registry ctx fuel depth ⟨"d", "_", typeIndex⟩ args memory parent =
        match StellarAsset.transfer (sacContext ctx token) child (.account payer)
            (.contract pool) none amount.toInt with
        | .ok next =>
          ⟨.ok (some (.i64 SorobanLean.Host.Value.fromVoid)), memory, LinkedLedger.leaveChild parent next token⟩
        | .error trap => ⟨.error trap, memory, LinkedLedger.rollbackChild parent child⟩ := by
  obtain ⟨argv, objects, encoded⟩ := sac_supply_args_encode token payer pool amount
  refine ⟨objects, ?_⟩
  dsimp only
  have ran := linked_sac_supply_step registry ctx fuel depth parent token payer pool amount argv objects
    available resolved encoded sourceAuth
  unfold invokeSupplyChild GuestCall.invokeKeepingState
  change (match GuestCall.decodeRequest parent.objects args.toList with
    | .error trap => (⟨.error trap, memory, parent⟩ : VM.HostReply GuestLedger.State)
    | .ok request => _) = _
  rw [decoded]
  dsimp only
  have external : (sacSupplyRequest token payer pool amount).functionName.startsWith "__" = false := by
    change "transfer".startsWith "__" = false
    rw [String.startsWith_string_eq_false_iff]
    decide
  rw [external, ran]
  cases StellarAsset.transfer (sacContext ctx token)
      (LinkedLedger.enterChild parent (sacSupplyRequest token payer pool amount) objects)
      (.account payer) (.contract pool) none amount.toInt <;> rfl'

/-- The linked SAC call returns the exact transfer effects to its caller.
    Failure restores classic balances, contract data, TTL entries, and events.
    Success changes only the recipient's balance among committed data slots. -/
theorem linked_sac_supply_call_effect (registry : LinkedLedger.Registry protocol)
    (ctx : GuestLedger.Context) (fuel depth typeIndex : Nat) (parent : GuestLedger.State)
    (token : Auth.ContractId) (payer issuer : SacClassic.AccountId) (pool : Auth.ContractId)
    (amount : BitVec 128) (args : Array Value) (memory : Option MemoryState)
    (asset : ContractId.Asset) (line : SacClassic.Trustline) (balance : SacContractBalance.BalanceValue)
    (available : sacAlreadyOnStack parent token = false)
    (resolved : LinkedLedger.resolve registry (sacContext ctx token) parent = .ok .stellarAsset)
    (sourceAuth : parent.signedAuthorization = none)
    (decoded : GuestCall.decodeRequest parent.objects args.toList = .ok (sacSupplyRequest token payer pool amount))
    (identified : SacMetadata.asset (sacContext ctx token).storage parent.store = .ok asset)
    (issued : SacClassic.issuer asset = some issuer) (different : issuer ≠ payer)
    (trustline : parent.classic.trustlines asset payer = some line)
    (existing : SacContractBalance.read (sacContext ctx token).storage parent.store pool = .ok (some balance)) :
    let reply := invokeSupplyChild registry ctx fuel depth ⟨"d", "_", typeIndex⟩ args memory parent
    let slot := (sacContext ctx token).storage.slot .persistent (SacContractBalance.key pool)
    reply.memory = memory ∧ reply.state.objects = parent.objects ∧
    match reply.result with
    | .error _ => reply.state.store = parent.store ∧ reply.state.contractTtl = parent.contractTtl ∧
        reply.state.classic = parent.classic ∧ reply.state.events = parent.events
    | .ok value => value = some (.i64 SorobanLean.Host.Value.fromVoid) ∧
        reply.state.classic = parent.classic.putTrustline asset payer { line with balance := line.balance - amount.toInt } ∧
        Storage.valueAt (GuestLedger.commitStorageFrame reply.state.store) slot =
          some (SacContractBalance.encode { balance with amount := balance.amount + amount.toInt }) ∧
        ∀ other, other ≠ slot →
          GuestLedger.commitStorageFrame reply.state.store other = GuestLedger.commitStorageFrame parent.store other := by
  obtain ⟨objects, delivered⟩ := linked_sac_supply_call_step registry ctx fuel depth typeIndex parent token payer
    pool amount args memory available resolved sourceAuth decoded
  dsimp only at delivered ⊢
  rw [delivered]
  let child := LinkedLedger.enterChild parent (sacSupplyRequest token payer pool amount) objects
  cases moved : StellarAsset.transfer (sacContext ctx token) child (.account payer) (.contract pool)
      none amount.toInt with
  | error _ =>
    exact ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
  | ok next =>
    have ⟨debited, credited, frame⟩ := sac_transfer_existing_pool_exact (sacContext ctx token) child next
      payer issuer pool amount.toInt asset line balance identified issued different trustline existing moved
    have committed := (LinkedLedger.leaveChild_commits_ledger_and_events parent next token).1
    refine ⟨rfl, rfl, rfl, debited, ?_, ?_⟩
    · rw [committed]
      let slot := (sacContext ctx token).storage.slot .persistent (SacContractBalance.key pool)
      have projected : Storage.valueAt (GuestLedger.commitStorageFrame next.store) slot =
          (Storage.valueAt next.store slot).map GuestObjects.VectorEntry.value := by
        unfold Storage.valueAt GuestLedger.commitStorageFrame
        cases next.store slot <;> rfl
      rw [projected, credited]
      rfl
    · intro other differentSlot
      rw [committed]
      unfold GuestLedger.commitStorageFrame
      rw [frame other differentSlot]
      rfl

private def supplyCallType : FuncType := ⟨#[.i64, .i64, .i64], some .i64⟩

private def controllerCallImport : Import := ⟨"d", "_", 6⟩

def controllerSacImportChecked (wasm : Module) : Bool :=
  decide (10 < wasm.imports.size ∧ wasm.imports[10]? = some controllerCallImport ∧
    (VM.functionType wasm 10).toOption = some supplyCallType)

/-- The checked Controller import consumes the three request words, dispatches
    the SAC child, then either resumes with Void or traps with the rolled-back
    caller state. The caller's bytecode must establish the operand premise. -/
theorem loaded_controller_sac_call
    {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (checked : controllerSacImportChecked artifact.core = true)
    (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context) (fuel depth : Nat)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (token : Auth.ContractId) (payer : SacClassic.AccountId) (pool : Auth.ContractId) (amount : BitVec 128)
    (address symbol argVector : BitVec 64) (tail : List Value) (rest : List Instr)
    (stack : state.frame.stack = [.i64 argVector, .i64 symbol, .i64 address] ++ tail)
    (available : sacAlreadyOnStack state.host token = false)
    (resolved : LinkedLedger.resolve registry (sacContext ctx token) state.host = .ok .stellarAsset)
    (sourceAuth : state.host.signedAuthorization = none)
    (decoded : GuestCall.decodeRequest state.host.objects [.i64 address, .i64 symbol, .i64 argVector] =
      .ok (sacSupplyRequest token payer pool amount)) :
    let guestHost := invokeSupplyChild registry ctx fuel depth
    let reply := guestHost controllerCallImport #[.i64 address, .i64 symbol, .i64 argVector] state.inst.memory state.host
    let before := { state with frame := { state.frame with code := .call 10 :: rest } }
    let after := { state with
      «host» := reply.state
      inst := { state.inst with memory := reply.memory }
      frame := { state.frame with code := rest } }
    VM.step artifact.core guestHost limits before =
      match reply.result with
      | .error trap => .done (.error trap) after
      | .ok value => .next { after with frame := { after.frame with stack := value.toList ++ tail } } := by
  obtain ⟨isImport, imported, accepted⟩ := of_decide_eq_true checked
  have sig : VM.functionType artifact.core 10 = .ok supplyCallType := by
    cases h : VM.functionType artifact.core 10 <;> simp_all [Except.toOption]
  dsimp only
  have step := VM.call_import_step artifact.core (invokeSupplyChild registry ctx fuel depth) limits
    state rest 10 supplyCallType controllerCallImport isImport imported sig
  dsimp only at step
  rw [step]
  obtain ⟨objects, delivered⟩ := linked_sac_supply_call_step registry ctx fuel depth 6 state.host
    token payer pool amount #[.i64 address, .i64 symbol, .i64 argVector] state.inst.memory
    available resolved sourceAuth decoded
  simp [supplyCallType, stack, Value.type]
  unfold controllerCallImport
  rw [delivered]
  cases StellarAsset.transfer (sacContext ctx token)
    (LinkedLedger.enterChild state.host (sacSupplyRequest token payer pool amount) objects)
    (.account payer) (.contract pool) none amount.toInt <;> rfl

/-- The released wrapper executes the linked SAC transfer and consumes its Void
reply. A child trap terminates the wrapper with the child rollback state. -/
theorem loaded_controller_transfer_wrapper
    {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (wrapperChecked : TransferRequest.transferHelpersChecked artifact.core = true)
    (importChecked : controllerSacImportChecked artifact.core = true)
    (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context) (fuel depth : Nat)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (token : Auth.ContractId) (payer : SacClassic.AccountId) (pool : Auth.ContractId)
    (amount : BitVec 128) (tokenWire vectorWire : BitVec 64)
    (available : sacAlreadyOnStack state.host token = false)
    (resolved : LinkedLedger.resolve registry (sacContext ctx token) state.host = .ok .stellarAsset)
    (sourceAuth : state.host.signedAuthorization = none)
    (decoded : GuestCall.decodeRequest state.host.objects
      [.i64 tokenWire, .i64 TransferRequest.transferSymbol, .i64 vectorWire] =
        .ok (sacSupplyRequest token payer pool amount)) :
    let guestHost := invokeSupplyChild registry ctx fuel depth
    let locals : Array Value := #[.i64 tokenWire, .i64 TransferRequest.transferSymbol, .i64 vectorWire]
    let reply := guestHost controllerCallImport locals state.inst.memory state.host
    let updated := { state with «host» := reply.state, inst := { state.inst with memory := reply.memory } }
    let before := ReceiptSubtraction.frame state locals TransferRequest.transferWrapperCode
    let step := VM.step artifact.core guestHost limits
    TransferRequest.helperBody artifact.core 177 = some TransferRequest.transferWrapperCode ∧
      match reply.result with
      | .error trap => VM.Terminates step before 4 (.error trap)
          (ReceiptSubtraction.frame updated locals TransferRequest.transferResultCheck
            [.i64 vectorWire, .i64 TransferRequest.transferSymbol, .i64 tokenWire])
      | .ok value => value = some (.i64 SorobanLean.Host.Value.fromVoid) ∧
          VM.Advances step before (ReceiptSubtraction.frame updated locals []) := by
  dsimp only
  let guestHost := invokeSupplyChild registry ctx fuel depth
  let locals : Array Value := #[.i64 tokenWire, .i64 TransferRequest.transferSymbol, .i64 vectorWire]
  let rest := TransferRequest.transferResultCheck
  let atImport := ReceiptSubtraction.frame state locals (.call 10 :: rest)
    [.i64 vectorWire, .i64 TransferRequest.transferSymbol, .i64 tokenWire]
  let reply := guestHost controllerCallImport locals state.inst.memory state.host
  let updated := { state with «host» := reply.state, inst := { state.inst with memory := reply.memory } }
  let before := ReceiptSubtraction.frame state locals TransferRequest.transferWrapperCode
  let step := VM.step artifact.core guestHost limits
  obtain ⟨body, _⟩ := TransferRequest.loaded_transfer_call_operands artifact wrapperChecked
    guestHost limits state tokenWire vectorWire
  refine ⟨body, ?_⟩
  change match reply.result with
    | .error trap => VM.Terminates step before 4 (.error trap)
        (ReceiptSubtraction.frame updated locals rest
          [.i64 vectorWire, .i64 TransferRequest.transferSymbol, .i64 tokenWire])
    | .ok value => value = some (.i64 SorobanLean.Host.Value.fromVoid) ∧
        VM.Advances step before (ReceiptSubtraction.frame updated locals [])
  have called := loaded_controller_sac_call artifact importChecked registry ctx fuel depth limits
    atImport token payer pool amount tokenWire TransferRequest.transferSymbol vectorWire [] rest
    rfl available resolved sourceAuth decoded
  have dispatched : step atImport =
      match reply.result with
      | .error trap => .done (.error trap)
          (ReceiptSubtraction.frame updated locals rest
            [.i64 vectorWire, .i64 TransferRequest.transferSymbol, .i64 tokenWire])
      | .ok value => .next (ReceiptSubtraction.frame updated locals rest value.toList) := by
    simpa only [step, atImport, ReceiptSubtraction.frame, reply, updated, locals, guestHost,
      List.append_nil] using called
  obtain ⟨objects, delivered⟩ := linked_sac_supply_call_step registry ctx fuel depth 6 state.host
    token payer pool amount locals state.inst.memory available resolved sourceAuth decoded
  change reply = _ at delivered
  cases outcome : reply.result with
  | error trap =>
    rw [outcome] at dispatched
    exact .next rfl (.next rfl (.next rfl (.done dispatched)))
  | ok value =>
    have isVoid : value = some (.i64 SorobanLean.Host.Value.fromVoid) := by
      rw [delivered] at outcome
      cases moved : StellarAsset.transfer (sacContext ctx token)
          (LinkedLedger.enterChild state.host (sacSupplyRequest token payer pool amount) objects)
          (.account payer) (.contract pool) none amount.toInt <;> simp [moved] at outcome
      exact outcome.symm
    subst value
    rw [outcome] at dispatched
    refine ⟨rfl, .next rfl (.next rfl (.next rfl (.next dispatched ?_)))⟩
    exact TransferRequest.transfer_accepts_void artifact.core guestHost limits
      (ReceiptSubtraction.frame updated locals rest)


/-- The Controller's d/_ call consumes the proved balance operand order
and pushes the linked SAC's encoded i128 result above the scratch pointer. -/
theorem loaded_controller_balance_import
    {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (checked : controllerSacImportChecked artifact.core = true)
    (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context) (fuel depth : Nat)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State) (next : GuestLedger.State)
    (token pool : Auth.ContractId) (tokenWire vectorWire wire : BitVec 64)
    (value : BitVec 128) (objects : GuestObjects.Table) (scratch : BitVec 32) (rest : List Instr)
    (operands : state.frame.stack =
      [.i64 vectorWire, .i64 BalanceRequest.balanceSymbol, .i64 tokenWire, .i32 scratch])
    (decoded : GuestCall.decodeRequest state.host.objects
      [.i64 tokenWire, .i64 BalanceRequest.balanceSymbol, .i64 vectorWire] =
        .ok (BalanceRequest.balanceRequest token pool))
    (returned : LinkedLedger.runChild registry ctx fuel (depth + 1)
      (sacBalanceRequest token pool) state.host = (.ok (.int128 .signed value), next))
    (encoded : GuestInt256.encode state.host.objects (.int128 .signed value) = .ok (wire, objects)) :
    VM.step artifact.core (invokeSupplyChild registry ctx fuel depth) limits
      {state with frame := {state.frame with code := .call 10 :: rest}} =
        .next {state with
          «host» := {next with objects}
          frame := {state.frame with code := rest, stack := [.i64 wire, .i32 scratch]}} := by
  obtain ⟨isImport, imported, accepted⟩ := of_decide_eq_true checked
  have sig : VM.functionType artifact.core 10 = .ok supplyCallType := by
    cases h : VM.functionType artifact.core 10 <;> simp_all [Except.toOption]
  have step := VM.call_import_step artifact.core (invokeSupplyChild registry ctx fuel depth) limits
    state rest 10 supplyCallType controllerCallImport isImport imported sig
  have reply := linked_sac_balance_call_success registry ctx fuel depth 6 state.host next token pool
    tokenWire vectorWire wire value objects state.inst.memory decoded returned encoded
  simpa [supplyCallType, controllerCallImport, operands, Value.type, reply] using step

private def releaseFunctionBody (wasm : Module) (index : Nat) : Option (List Instr) :=
  if index < wasm.imports.size then none
  else wasm.functions[index - wasm.imports.size]?.map (·.body)

private def measuredTransferBody (wasm : Module) : Option (List Instr) := do
  let code ← releaseFunctionBody wasm 213
  let .block none body :: _ := code.drop 5 | none
  let .ite none positive _ :: _ := body.drop 9 | none
  return positive

private def measurementCalls : List Instr :=
  [.localGet 7, .localGet 1, .localGet 3, .call 76,
    .localGet 7, .memory (.load .i64 8 false 3 0), .localSet 8,
    .localGet 7, .memory (.load .i64 8 false 3 8), .localSet 9,
    .localGet 1, .localGet 2, .localGet 3, .localGet 4, .localGet 5, .call 187,
    .localGet 7, .localGet 1, .localGet 3, .call 76]

private def checkMeasurementCalls : List Instr → Bool
  | .localGet 7 :: .localGet 1 :: .localGet 3 :: .call 76 ::
    .localGet 7 :: .memory (.load .i64 8 false 3 low) :: .localSet 8 ::
    .localGet 7 :: .memory (.load .i64 8 false 3 high) :: .localSet 9 ::
    .localGet 1 :: .localGet 2 :: .localGet 3 :: .localGet 4 :: .localGet 5 :: .call 187 ::
    .localGet 7 :: .localGet 1 :: .localGet 3 :: .call 76 :: _ => decide (low = 0 ∧ high = 8)
  | _ => false

def controllerMeasurementChecked (wasm : Module) : Bool :=
  (measuredTransferBody wasm).any checkMeasurementCalls

/-- The release's positive-amount branch has the two balance calls around
    the transfer call, reading the token and recipient from the same locals. -/
theorem loaded_controller_measurement_prefix {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (checked : controllerMeasurementChecked artifact.core = true) :
    ∃ rest, measuredTransferBody artifact.core = some (measurementCalls ++ rest) := by
  unfold controllerMeasurementChecked at checked
  cases found : measuredTransferBody artifact.core with
  | none => simp [found] at checked
  | some code =>
    have shape : checkMeasurementCalls code = true := by simpa [found] using checked
    unfold checkMeasurementCalls at shape
    split at shape
    · obtain ⟨rfl, rfl⟩ := of_decide_eq_true shape
      exact ⟨_, rfl⟩
    · contradiction

private def receiptArithmetic : List Instr :=
  ReceiptSubtraction.calculation ++ .brIf 1 :: ReceiptSubtraction.writeback

def controllerReceiptArithmeticChecked (wasm : Module) : Bool :=
  (measuredTransferBody wasm).any fun code =>
    ReceiptSubtraction.checksPrefix receiptArithmetic (code.drop measurementCalls.length)

/-- The pinned Controller writes the proven SAC receipt after its second
    balance read. The two loaded balance words and the saved pre-balance words
    must represent the two values supplied to the linked measurement theorem. -/
theorem loaded_controller_writes_checked_receipt
    {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (callsChecked : controllerMeasurementChecked artifact.core = true)
    (arithmeticChecked : controllerReceiptArithmeticChecked artifact.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (input : ReceiptSubtraction.Input) (memory : MemoryState) (postHi postLo : BitVec 64)
    (amount : BitVec 128) (visible : state.inst.memory = some memory)
    (loadedHigh : Memory.loadU 64 8 memory.bytes input.balancePtr 8 = .ok postHi)
    (loadedLow : Memory.loadU 64 8 memory.bytes input.balancePtr 0 = .ok postLo)
    (bounds : input.resultPtr.toNat + 16 ≤ memory.bytes.size)
    (measured : checkedSupplyReceipt (.int128 .signed (input.preHigh ++ input.preLow))
      (.int128 .signed (postHi ++ postLo)) = some amount) :
    ∃ rest middle written,
      measuredTransferBody artifact.core = some (measurementCalls ++ receiptArithmetic ++ rest) ∧
      Memory.store memory.bytes input.resultPtr 0 8 (amount.extractLsb' 0 64) = .ok middle ∧
      Memory.store middle input.resultPtr 8 8 (amount.extractLsb' 64 64) = .ok written ∧
      VM.Advances (VM.step artifact.core guestHost limits)
        (ReceiptSubtraction.frame state input.locals (receiptArithmetic ++ rest))
        (ReceiptSubtraction.frame
          { state with inst := { state.inst with memory := some { memory with bytes := written } } }
          (input.afterCalculation postHi postLo) rest) := by
  obtain ⟨afterCalls, found⟩ := loaded_controller_measurement_prefix artifact callsChecked
  have checkedTail : ReceiptSubtraction.checksPrefix receiptArithmetic afterCalls = true := by
    simpa [controllerReceiptArithmeticChecked, found] using arithmeticChecked
  obtain ⟨rest, rfl⟩ := ReceiptSubtraction.checked_has_prefix checkedTail
  change (if (postHi ++ postLo).ssubOverflow (input.preHigh ++ input.preLow) then none
    else some ((postHi ++ postLo) - (input.preHigh ++ input.preLow))) = some amount at measured
  have safe : (postHi ++ postLo).ssubOverflow (input.preHigh ++ input.preLow) = false := by
    cases h : (postHi ++ postLo).ssubOverflow (input.preHigh ++ input.preLow) with
    | false => rfl
    | true => rw [h] at measured; contradiction
  rw [safe] at measured
  have exactReceipt : (postHi ++ postLo) - (input.preHigh ++ input.preLow) = amount :=
    Option.some.inj measured
  have step := ReceiptSubtraction.writes_checked_receipt artifact.core guestHost limits state input memory
    postHi postLo rest visible loadedHigh loadedLow bounds safe
  dsimp only at step
  rw [exactReceipt] at step
  obtain ⟨middle, written, low, high, trace⟩ := step
  exact ⟨rest, middle, written, by simpa [List.append_assoc] using found, low, high,
    by simpa [receiptArithmetic, List.append_assoc] using trace⟩

private def poolEncoderBody (wasm : Module) : Option (List Instr) := do
  let body ← releaseFunctionBody wasm 277
  return body.drop 5

def controllerPoolAmountChecked (wasm : Module) : Bool :=
  (poolEncoderBody wasm).any (ReceiptSubtraction.checksPrefix (ReceiptSubtraction.poolReadAmount ++ [.call 136]))

/-- The Pool action serializer passes the written receipt to the `i128`
    encoder. The intervening guest steps must preserve the receipt bytes. -/
theorem loaded_controller_passes_receipt_to_pool_encoder
    {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (checked : controllerPoolAmountChecked artifact.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (base scratch result : BitVec 32) (receipt : BitVec 128)
    (original middle written : Memory.LinearMemory) (encoderMemory : MemoryState)
    (visible : state.inst.memory = some encoderMemory)
    (noWrap : base.toNat + 288 ≤ 2^32)
    (bounds : base.toNat + 288 ≤ original.size)
    (encoderBounds : base.toNat + 288 ≤ encoderMemory.bytes.size)
    (low : Memory.store original (base + 272) 0 8 (receipt.extractLsb' 0 64) = .ok middle)
    (high : Memory.store middle (base + 272) 8 8 (receipt.extractLsb' 64 64) = .ok written)
    (preserved : ∀ index, base.toNat + 272 ≤ index → index < base.toNat + 288 →
      encoderMemory.bytes[index]? = written[index]?) :
    ∃ rest atEncoder,
      poolEncoderBody artifact.core = some (ReceiptSubtraction.poolReadAmount ++ .call 136 :: rest) ∧
      VM.Advances (VM.step artifact.core guestHost limits)
        (ReceiptSubtraction.frame state (ReceiptSubtraction.poolEncoderLocals result (base + 256) scratch)
          (ReceiptSubtraction.poolReadAmount ++ .call 136 :: rest)) atEncoder ∧
      atEncoder.frame.code = .call 136 :: rest ∧
      atEncoder.frame.stack = [.i64 (receipt.extractLsb' 64 64), .i64 (receipt.extractLsb' 0 64), .i32 (scratch + 8)] ∧
      atEncoder.inst = state.inst ∧ atEncoder.host = state.host := by
  have found : ∃ rest,
      poolEncoderBody artifact.core = some (ReceiptSubtraction.poolReadAmount ++ .call 136 :: rest) := by
    unfold controllerPoolAmountChecked at checked
    cases body : poolEncoderBody artifact.core with
    | none => simp [body] at checked
    | some code =>
      have prefixChecked : ReceiptSubtraction.checksPrefix (ReceiptSubtraction.poolReadAmount ++ [.call 136]) code =
          true := by simpa [body] using checked
      obtain ⟨rest, rfl⟩ := ReceiptSubtraction.checked_has_prefix prefixChecked
      exact ⟨rest, by simp [List.append_assoc]⟩
  obtain ⟨rest, body⟩ := found
  have writtenSize := (Memory.store_spec high).1.trans (Memory.store_spec low).1
  have resultPointer : (base + 272).toNat = base.toNat + 272 := by
    rw [BitVec.toNat_add]
    exact Nat.mod_eq_of_lt (by change base.toNat + 272 < 2^32; omega)
  obtain ⟨readLow, readHigh⟩ := ReceiptSubtraction.reads_written_receipt original middle written (base + 272)
    receipt (by rw [resultPointer]; omega) low high
  obtain ⟨encodedLow, encodedHigh⟩ := ReceiptSubtraction.pool_amount_loads_after_receipt base written
    encoderMemory.bytes receipt noWrap (by omega) encoderBounds preserved readLow readHigh
  obtain ⟨atEncoder, advances, code, stack, memory, unchangedHost⟩ :=
    ReceiptSubtraction.advances_to_pool_amount_encoder artifact.core guestHost limits state result (base + 256)
      scratch encoderMemory receipt rest visible encodedLow encodedHigh
  exact ⟨rest, atEncoder, body, advances, code, stack, memory, unchangedHost⟩

private def hasInstructionPrefix (test : List Instr → Bool) : List Instr → Bool
  | [] => false
  | instruction :: tail => test (instruction :: tail) || hasInstructionPrefix test tail

private def hasInstructionPath (test : List Instr → Bool) : Nat → List Instr → Bool
  | 0, _ => false
  | depth + 1, body => hasInstructionPrefix test body || body.any fun
      | .block _ code | .loop _ code => hasInstructionPath test depth code
      | .ite _ yes no => hasInstructionPath test depth yes || hasInstructionPath test depth no
      | _ => false

private def callsFunction (index : Nat) : List Instr → Bool
  | .call target :: _ => target == index
  | _ => false

private def poolActionAfterReceipt : List Instr → Bool
  | .call 213 :: .localGet 6 :: .localGet 13 :: .localGet 3 :: .localGet 7 :: .localGet 10 ::
    .call 276 :: _ => true
  | _ => false

private def receiptPointerSetup : List Instr :=
  [.localGet 5, .const (.i32 272), .numeric (.bin .i32 .add), .localSet 8]

private def serializePoolAction : List Instr :=
  [.localGet 5, .const (.i32 336), .numeric (.bin .i32 .add), .localGet 5, .const (.i32 256),
    .numeric (.bin .i32 .add), .call 277]

private def poolSupplyInvocation : List Instr → Bool
  | .const (.i64 symbol) :: .localGet 5 :: .const (.i32 ptr) :: .numeric (.bin .i32 .add) ::
      .const (.i32 count) :: .call 95 :: .call 263 :: _ =>
    decide (ptr = 160 ∧ count = 1) &&
      (SymbolCodec.encodeSmall "supply".toUTF8).toOption == some symbol
  | _ => false

def controllerSupplyCallSitesChecked (wasm : Module) : Bool :=
  let onBody := fun index test => (releaseFunctionBody wasm index).any (hasInstructionPath test 16)
  wasm.exports.any (fun entry => entry.name == "supply" && entry.kind == .func && entry.index == 420) &&
    onBody 420 (callsFunction 275) && onBody 275 (ReceiptSubtraction.checksPrefix receiptPointerSetup) &&
    onBody 275 poolActionAfterReceipt && onBody 275 (ReceiptSubtraction.checksPrefix serializePoolAction) &&
    onBody 275 poolSupplyInvocation

end LendingSupply

#audit_soroban_theorem LendingSupply.linked_sac_balance_call_success
#audit_soroban_theorem LendingSupply.loaded_controller_balance_import
#audit_soroban_theorem LendingSupply.loaded_controller_transfer_wrapper

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected the Controller Wasm file")
  let bytes ← IO.FS.readBinFile (System.FilePath.mk path)
  let .ok artifact := Contract.load bytes 28 | throw (IO.userError "Controller Wasm failed to load")
  unless LendingSupply.controllerSacImportChecked artifact.core do
    throw (IO.userError "Controller call import differs from the checked SAC call signature")
  unless LendingSupply.controllerMeasurementChecked artifact.core do
    throw (IO.userError "Controller balance-transfer-balance branch differs from the checked instructions")
  unless LendingSupply.BalanceRequest.controllerBalanceRequestsChecked artifact.core &&
      LendingSupply.BalanceRequest.controllerBalanceVectorImportChecked artifact.core do
    throw (IO.userError "Controller SAC balance request helpers differ from the checked instructions")
  unless LendingSupply.TransferRequest.transferHelpersChecked artifact.core do
    throw (IO.userError "Controller SAC transfer helpers differ from the checked instructions")
  unless LendingSupply.controllerReceiptArithmeticChecked artifact.core do
    throw (IO.userError "Controller receipt subtraction or writeback differs from the checked instructions")
  unless LendingSupply.controllerPoolAmountChecked artifact.core do
    throw (IO.userError "Controller Pool action serializer differs from the checked amount loads")
  unless LendingSupply.controllerSupplyCallSitesChecked artifact.core do
    throw (IO.userError "Controller supply or Pool call sites differ from the checked release shape")
  IO.println "Controller SAC calls, checked receipt writeback, and Pool supply call sites match."
