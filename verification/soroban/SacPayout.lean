import SorobanLean.Host.LinkedLedger
import SorobanLean.ProofAudit

namespace LendingVerification.SacPayout

open SorobanLean.Host SorobanLean.Wasm

private theorem binds_ok {ε α β : Type} {first : Except ε α} {next : α → Except ε β}
    {value : β} (success : first.bind next = .ok value) :
    ∃ input, first = .ok input ∧ next input = .ok value := by
  cases first <;> simp_all [Except.bind]

private theorem authorized_state_keeps_balances (before checked : GuestLedger.State)
    (sender : Auth.ContractId)
    (success : StellarAsset.authorize before (.contract sender) = .ok checked) :
    checked.store = before.store ∧ checked.classic = before.classic := by
  unfold StellarAsset.authorize at success
  obtain ⟨_, _, result⟩ := binds_ok success
  rw [← Except.ok.inj result]
  exact ⟨rfl, rfl⟩

private theorem extended_state_keeps_balances (ctx : GuestLedger.Context)
    (checked live : GuestLedger.State) (success : StellarAsset.extend ctx checked = .ok live) :
    live.store = checked.store ∧ live.classic = checked.classic := by
  unfold StellarAsset.extend at success
  obtain ⟨_, _, result⟩ := binds_ok success
  rw [← Except.ok.inj result]
  exact ⟨rfl, rfl⟩

private theorem spends_existing_balance (ctx : GuestLedger.Context) (state : GuestLedger.State)
    (sender : Auth.ContractId) (amount : Int) (balance : SacContractBalance.BalanceValue)
    (written debited : GuestLedger.FrameStore)
    (found : SacContractBalance.read ctx.storage state.store sender = .ok (some balance))
    (authorized : balance.authorized = true) (funded : amount ≤ balance.amount)
    (fits : SacContractBalance.Fits (balance.amount - amount))
    (write : Storage.putContractData ctx.storage state.store .persistent (SacContractBalance.key sender)
      ⟨SacContractBalance.encode {balance with amount := balance.amount - amount}, none⟩ = .ok written)
    (ttl : SacContractBalance.extend ctx.storage ctx.time written sender = .ok debited) :
    StellarAsset.spend ctx state (.contract sender) amount = .ok {state with store := debited} := by
  have take (authRequired : SacContractBalance.IssuerFlag) :
      SacContractBalance.spend ctx.storage ctx.time state.store sender amount authRequired = .ok debited := by
    have allowed := SacContractBalance.authorized_present ctx.storage state.store sender authRequired balance found
    unfold SacContractBalance.spend
    change (do
      (show Except Trap Unit from do
        unless ← SacContractBalance.authorized ctx.storage state.store sender authRequired do
          throw (Trap.hostError 0 11))
      SacContractBalance.spendWithoutAuthorization ctx.storage ctx.time state.store sender amount) = _
    simp only [allowed, authorized, ↓reduceIte, Bind.bind, Except.bind]
    simp only [SacContractBalance.spendWithoutAuthorization, found, Int.not_lt.mpr funded,
      fits, ↓reduceIte, Bind.bind, Except.bind]
    change (do
      let next ← (Storage.putContractData ctx.storage state.store .persistent (SacContractBalance.key sender)
        ⟨SacContractBalance.encode {balance with amount := balance.amount - amount}, none⟩).mapError
          GuestStorage.errorTrap
      SacContractBalance.extend ctx.storage ctx.time next sender) = _
    simp [write, ttl, Except.mapError, Bind.bind, Except.bind]
  simp [StellarAsset.spend, take, Except.map]

private theorem instance_read_preserved (ctx : GuestLedger.StorageContext) (sender : Auth.ContractId)
    (before after : GuestLedger.FrameStore)
    (outside : ∀ slot, slot ≠ ctx.slot .persistent (SacContractBalance.key sender) → after slot = before slot)
    (key : RuntimeVal) :
    SacMetadata.read ctx after key = SacMetadata.read ctx before key := by
  have different : ctx.slot .instance key ≠ ctx.slot .persistent (SacContractBalance.key sender) := by
    intro same
    have durability := congrArg Storage.Slot.durability same
    cases durability
  have unchanged := outside _ different
  unfold SacMetadata.read
  rw [Storage.get_contract_data_spec, Storage.get_contract_data_spec]
  simp only [Storage.valueAt, unchanged]

private theorem credits_existing_trustline (ctx : GuestLedger.Context) (state : GuestLedger.State)
    (recipient issuer : SacClassic.AccountId) (asset : ContractId.Asset) (entry : SacClassic.Trustline)
    (amount : Int) (bounds : Int × Int)
    (identified : SacMetadata.asset ctx.storage state.store = .ok asset)
    (issued : SacClassic.issuer asset = some issuer) (different : issuer ≠ recipient)
    (writable : (StellarAsset.classicContext ctx).footprint (.trustline asset recipient) = some .readWrite)
    (found : state.classic.trustlines asset recipient = some entry)
    (authorized : ((entry.flags &&& 1) != 0) = true)
    (amountFits : SacClassic.fitsI64 amount) (cap : SacClassic.trustlineBounds entry = .ok bounds)
    (within : SacClassic.fitsI64 (entry.balance + amount) ∧ bounds.1 ≤ entry.balance + amount ∧
      entry.balance + amount ≤ bounds.2) :
    StellarAsset.receive ctx state (.account recipient) amount = .ok {state with
      classic := state.classic.putTrustline asset recipient {entry with balance := entry.balance + amount} } := by
  have allowed : SacClassic.authorized (StellarAsset.classicContext ctx) asset state.classic recipient = .ok true := by
    simp [SacClassic.authorized, issued, different, SacClassic.readTrustline, SacClassic.enforce,
      Storage.Access.permits, writable, found, authorized, Bind.bind, Except.bind, Pure.pure, Except.pure]
  have credited := SacClassic.credit_trustline_changed (StellarAsset.classicContext ctx) asset state.classic
    issuer recipient entry amount bounds issued different amountFits writable found cap within
  change ((SacMetadata.asset ctx.storage state.store).bind fun token =>
    (SacClassic.authorized (StellarAsset.classicContext ctx) token state.classic recipient).bind fun allowed =>
      if allowed then
        if amount > SacClassic.maxI64 then .error SacClassic.amountOverflow
        else (SacClassic.applyDelta (StellarAsset.classicContext ctx) token state.classic recipient amount).bind
          fun classic => .ok {state with classic}
      else .error (.hostError 0 11)) = _
  simp [identified, allowed, Int.not_lt.mpr amountFits.2, credited, Except.bind]

private theorem records_payout (ctx : GuestLedger.Context) (state : GuestLedger.State)
    (sender : Auth.ContractId) (recipient issuer : SacClassic.AccountId)
    (asset : ContractId.Asset) (metadata : SacMetadata.Text) (amount : Int)
    (identified : SacMetadata.asset ctx.storage state.store = .ok asset)
    (issued : SacClassic.issuer asset = some issuer) (different : issuer ≠ recipient)
    (text : SacMetadata.metadata ctx.storage state.store = .ok metadata) :
    StellarAsset.transferEvent ctx state (.contract sender) (.account recipient) none amount =
      .ok (GuestEvents.record state.events ctx.contractId
        [SacMetadata.symbolValue "transfer", .contractAddress sender, .address recipient, .string metadata.name]
        (StellarAsset.intValue amount)) := by
  have recipientNotIssuer : SacClassic.isIssuer asset recipient = false := by
    simp [SacClassic.isIssuer, issued, different]
  unfold StellarAsset.transferEvent
  simp only [reduceCtorEq, ↓reduceIte]
  let data := StellarAsset.intValue amount
  let transfer : List RuntimeVal × RuntimeVal :=
    ([SacMetadata.symbolValue "transfer", .contractAddress sender, .address recipient], data)
  change (do
    let source ← (SacMetadata.asset ctx.storage state.store).bind fun _ => .ok false
    let destination ← (SacMetadata.asset ctx.storage state.store).bind fun asset =>
      .ok (SacClassic.isIssuer asset recipient)
    let topicsAndValue : List RuntimeVal × RuntimeVal ←
      if source then pure ([SacMetadata.symbolValue "mint", .address recipient], data)
      else if destination then pure ([SacMetadata.symbolValue "burn", .contractAddress sender], data)
      else pure transfer
    let info ← SacMetadata.metadata ctx.storage state.store
    pure (GuestEvents.record state.events ctx.contractId
      (topicsAndValue.1 ++ [RuntimeVal.string info.name]) topicsAndValue.2)) = _
  simp [identified, recipientNotIssuer, text, Bind.bind, Except.bind, Pure.pure, Except.pure, transfer, data]

/-- A positive SAC payout for an issued asset from a funded, authorized
contract balance to an authorized nonissuer trustline. The footprint, both
TTL updates, and the destination's liability-adjusted limits are explicit. -/
theorem issued_asset_payout
    (ctx : GuestLedger.Context) (before checked live : GuestLedger.State)
    (sender : Auth.ContractId) (recipient issuer : SacClassic.AccountId)
    (asset : ContractId.Asset) (balance : SacContractBalance.BalanceValue) (entry : SacClassic.Trustline)
    (metadata : SacMetadata.Text) (amount : Int) (bounds : Int × Int)
    (written debited : GuestLedger.FrameStore)
    (positive : 0 < amount) (amountFits : SacClassic.fitsI64 amount)
    (authentication : StellarAsset.authorize before (.contract sender) = .ok checked)
    (executableTtl : StellarAsset.extend ctx checked = .ok live)
    (identified : SacMetadata.asset ctx.storage before.store = .ok asset)
    (text : SacMetadata.metadata ctx.storage before.store = .ok metadata)
    (issued : SacClassic.issuer asset = some issuer) (different : issuer ≠ recipient)
    (source : SacContractBalance.read ctx.storage before.store sender = .ok (some balance))
    (sourceAuthorized : balance.authorized = true) (funded : amount ≤ balance.amount)
    (sourceFits : SacContractBalance.Fits (balance.amount - amount))
    (sourceWrite : Storage.putContractData ctx.storage before.store .persistent (SacContractBalance.key sender)
      ⟨SacContractBalance.encode {balance with amount := balance.amount - amount}, none⟩ = .ok written)
    (balanceTtl : Storage.extendContractDataTtl ctx.storage written ctx.time .persistent
      (SacContractBalance.key sender) SacContractBalance.balanceThreshold SacContractBalance.balanceExtension = .ok debited)
    (destination : before.classic.trustlines asset recipient = some entry)
    (destinationAuthorized : ((entry.flags &&& 1) != 0) = true)
    (destinationWrite : (StellarAsset.classicContext ctx).footprint (.trustline asset recipient) = some .readWrite)
    (destinationCap : SacClassic.trustlineBounds entry = .ok bounds)
    (destinationWithin : SacClassic.fitsI64 (entry.balance + amount) ∧ bounds.1 ≤ entry.balance + amount ∧
      entry.balance + amount ≤ bounds.2) :
    let slot := ctx.storage.slot .persistent (SacContractBalance.key sender)
    let debit := {balance with amount := balance.amount - amount}
    let credited := before.classic.putTrustline asset recipient {entry with balance := entry.balance + amount}
    let events := GuestEvents.record live.events ctx.contractId
      [SacMetadata.symbolValue "transfer", .contractAddress sender, .address recipient, .string metadata.name]
      (StellarAsset.intValue amount)
    StellarAsset.transfer ctx before (.contract sender) (.account recipient) none amount =
      .ok {live with store := debited, classic := credited, events} ∧
    Storage.valueAt debited slot = some ⟨SacContractBalance.encode debit, none⟩ ∧
    (∀ other, other ≠ slot → debited other = before.store other) ∧
    ∃ old current, Storage.ttlAt before.store slot = some old ∧ Storage.ttlAt debited slot = some current ∧
      old.toNat ≤ current.toNat := by
  dsimp only
  let slot := ctx.storage.slot .persistent (SacContractBalance.key sender)
  obtain ⟨checkedStore, checkedClassic⟩ := authorized_state_keeps_balances before checked sender authentication
  obtain ⟨liveStore, liveClassic⟩ := extended_state_keeps_balances ctx checked live executableTtl
  have sameStore := liveStore.trans checkedStore
  have sameClassic := liveClassic.trans checkedClassic
  have renew : SacContractBalance.extend ctx.storage ctx.time written sender = .ok debited := by
    simp [SacContractBalance.extend, balanceTtl, Except.mapError]
  obtain ⟨data, writtenTtl, frame⟩ := Storage.put_contract_data_effect _ _ _ _ _ _ sourceWrite
  obtain ⟨preserved, ttl⟩ := SacContractBalance.extend_effect ctx.storage ctx.time written debited sender renew
  have ttlBeforeWrite : Storage.ttlAt written slot = Storage.ttlAt before.store slot := by
    cases existing : before.store slot with
    | none =>
      have absent : Storage.valueAt before.store slot = none := by simp [Storage.valueAt, existing]
      cases access : Storage.enforce ctx.storage slot .readOnly <;>
        simp [SacContractBalance.read, SacContractBalance.readRaw, ← show slot =
          ctx.storage.slot .persistent (SacContractBalance.key sender) from rfl, access, absent,
          Except.mapError, Bind.bind, Except.bind, Pure.pure, Except.pure] at source
    | some entry =>
      have putTtl : Storage.ttlAt written slot =
          (before.store slot).elim (ctx.storage.ttlForNewEntry .persistent) Storage.Entry.liveUntilLedger := writtenTtl
      rw [putTtl]
      simp [Storage.ttlAt, existing]
  have ttlFromBefore : ∃ old current, Storage.ttlAt before.store slot = some old ∧
      Storage.ttlAt debited slot = some current ∧ old.toNat ≤ current.toNat := by
    rw [← ttlBeforeWrite]
    exact ttl
  have outside slot (differentSlot : slot ≠ ctx.storage.slot .persistent (SacContractBalance.key sender)) :
      debited slot = before.store slot :=
    (Storage.extend_contract_data_ttl_other_slot _ _ _ _ _ _ _ _ balanceTtl _ differentSlot).trans
      (frame _ differentSlot)
  let spent := {live with store := debited}
  let received := {spent with classic :=
    before.classic.putTrustline asset recipient {entry with balance := entry.balance + amount}}
  have debit := spends_existing_balance ctx live sender amount balance written debited
    (by rw [sameStore]; exact source) sourceAuthorized funded sourceFits
    (by rw [sameStore]; exact sourceWrite) renew
  have sameInstance key := instance_read_preserved ctx.storage sender before.store debited outside key
  have spentAsset : SacMetadata.asset ctx.storage spent.store = .ok asset := by
    simpa only [spent, SacMetadata.asset, sameInstance] using identified
  have spentMetadata : SacMetadata.metadata ctx.storage spent.store = .ok metadata := by
    simpa only [spent, SacMetadata.metadata, sameInstance] using text
  have credit : StellarAsset.receive ctx spent (.account recipient) amount = .ok received := by
    have result := credits_existing_trustline ctx spent recipient issuer asset entry amount bounds spentAsset issued
      different destinationWrite (by change live.classic.trustlines _ _ = _; rwa [sameClassic])
      destinationAuthorized amountFits destinationCap destinationWithin
    simpa only [spent, received, sameClassic] using result
  have emitted := records_payout ctx received sender recipient issuer asset metadata amount
    spentAsset issued different spentMetadata
  exact ⟨StellarAsset.transfer_effect ctx before checked live spent received
    (.contract sender) (.account recipient) none amount _ (Int.le_of_lt positive)
    authentication executableTtl debit credit emitted, preserved.trans data, outside, ttlFromBefore⟩

/-- The shared linked SAC request for payouts from a contract to a classic account. -/
def request (token sender : Auth.ContractId) (recipient : SacClassic.AccountId)
    (amount : BitVec 128) : GuestCall.Request :=
  ⟨token, "transfer", [.contractAddress sender, .address recipient, .int128 .signed amount]⟩

/-- The host resolves and executes the token in its own contract context. -/
def tokenContext (ctx : GuestLedger.Context) (token : Auth.ContractId) : GuestLedger.Context :=
  {ctx with storage := {ctx.storage with currentContract := token}}

private theorem encodesPayout (token sender : Auth.ContractId) (recipient : SacClassic.AccountId)
    (amount : BitVec 128) :
    ∃ argv objects, GuestLedger.encodeArgs (request token sender recipient amount).args = .ok (argv, objects) := by
  by_cases inline : -(2^55 : Int) ≤ amount.toInt ∧ amount.toInt < 2^55
  · change -36028797018963968 ≤ amount.toInt ∧ amount.toInt < 36028797018963968 at inline
    simp [request, GuestLedger.encodeArgs, GuestInt256.encode, GuestInt256.encode_int128_spec,
      GuestObjects.encode, GuestObjects.alloc, inline, ForIn.forIn, Bind.bind, Except.bind, Pure.pure, Except.pure]
  · change ¬(-36028797018963968 ≤ amount.toInt ∧ amount.toInt < 36028797018963968) at inline
    simp [request, GuestLedger.encodeArgs, GuestInt256.encode, GuestInt256.encode_int128_spec,
      GuestObjects.encode, GuestObjects.alloc, inline, ForIn.forIn, Bind.bind, Except.bind, Pure.pure, Except.pure]

private theorem childKeepsRenewal (ctx : GuestLedger.Context) (parent renewed : GuestLedger.State)
    (invocation : GuestCall.Request) (objects : GuestObjects.Table)
    (renewedExecutable : StellarAsset.extend ctx parent = .ok renewed) :
    let child := LinkedLedger.enterChild parent invocation objects
    StellarAsset.extend ctx child = .ok {child with contractTtl := renewed.contractTtl} := by
  dsimp only
  unfold StellarAsset.extend at renewedExecutable ⊢
  obtain ⟨lifecycle, evaluated, returned⟩ := binds_ok renewedExecutable
  rw [← Except.ok.inj returned]
  change (((ContractTtl.extendBoth ctx.ttlContext
      (GuestExecutableStorage.effectiveReferences parent.store parent.contractTtl) ctx.time ctx.contractId
      (6 * 17280) (7 * 17280)).mapError GuestContractTtl.errorTrap).bind fun updated =>
      .ok {LinkedLedger.enterChild parent invocation objects with contractTtl := updated}) =
    .ok {LinkedLedger.enterChild parent invocation objects with contractTtl := lifecycle}
  rw [evaluated]
  rfl

private theorem childDirectlyAuthorized (parent : GuestLedger.State) (invocation : GuestCall.Request)
    (objects : GuestObjects.Table) (sender : Auth.ContractId)
    (invoker : Auth.Invocation RuntimeVal) (ancestors : List (Auth.Invocation RuntimeVal))
    (frames : parent.auth.frames = invoker :: ancestors) (contractCall : invoker.isContractCall = true)
    (isSender : invoker.contract = sender) :
    let child := LinkedLedger.enterChild parent invocation objects
    StellarAsset.authorize child (.contract sender) = .ok child := by
  simp [StellarAsset.authorize, LinkedLedger.enterChild, SourceAccountAuth.authorizeContract,
    SourceAccountAuth.State.pushFrame, frames, contractCall, isSender, Except.mapError, Bind.bind,
    Except.bind, Pure.pure, Except.pure]

private theorem returnedEntryContents (parent child : GuestLedger.State) (token : Auth.ContractId)
    (slot : Storage.Slot Auth.ContractId RuntimeVal) :
    let returned := LinkedLedger.leaveChild parent child token
    (Storage.valueAt returned.store slot).map (·.value) = (Storage.valueAt child.store slot).map (·.value) ∧
    Storage.ttlAt returned.store slot = Storage.ttlAt child.store slot := by
  unfold Storage.valueAt Storage.ttlAt
  simp only [LinkedLedger.leaveChild]
  split <;> cases child.store slot <;> exact ⟨rfl, rfl⟩

/-- A registry-linked native SAC payout from its direct contract invoker.
The unsigned child runs the verified transfer, returns Void, and commits
the exact debit, trustline credit, event, and TTL effects to the parent. -/
theorem linked_issued_asset_payout
    (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context) (fuel depth : Nat)
    (parent renewed : GuestLedger.State) (token sender : Auth.ContractId)
    (recipient issuer : SacClassic.AccountId) (amount : BitVec 128)
    (invoker : Auth.Invocation RuntimeVal) (ancestors : List (Auth.Invocation RuntimeVal))
    (asset : ContractId.Asset) (balance : SacContractBalance.BalanceValue) (entry : SacClassic.Trustline)
    (metadata : SacMetadata.Text) (bounds : Int × Int) (written debited : GuestLedger.FrameStore)
    (available : parent.auth.frames.any (fun frame => frame.isContractCall && frame.contract == token) = false)
    (resolved : LinkedLedger.resolve registry (tokenContext ctx token) parent = .ok .stellarAsset)
    (unsigned : parent.signedAuthorization = none)
    (frames : parent.auth.frames = invoker :: ancestors) (contractCall : invoker.isContractCall = true)
    (isSender : invoker.contract = sender)
    (executableTtl : StellarAsset.extend (tokenContext ctx token) parent = .ok renewed)
    (positive : 0 < amount.toInt) (amountFits : SacClassic.fitsI64 amount.toInt)
    (identified : SacMetadata.asset (tokenContext ctx token).storage parent.store = .ok asset)
    (text : SacMetadata.metadata (tokenContext ctx token).storage parent.store = .ok metadata)
    (issued : SacClassic.issuer asset = some issuer) (different : issuer ≠ recipient)
    (source : SacContractBalance.read (tokenContext ctx token).storage parent.store sender = .ok (some balance))
    (sourceAuthorized : balance.authorized = true) (funded : amount.toInt ≤ balance.amount)
    (sourceFits : SacContractBalance.Fits (balance.amount - amount.toInt))
    (sourceWrite : Storage.putContractData (tokenContext ctx token).storage parent.store .persistent
      (SacContractBalance.key sender)
      ⟨SacContractBalance.encode {balance with amount := balance.amount - amount.toInt}, none⟩ = .ok written)
    (balanceTtl : Storage.extendContractDataTtl (tokenContext ctx token).storage written ctx.time .persistent
      (SacContractBalance.key sender) SacContractBalance.balanceThreshold SacContractBalance.balanceExtension = .ok debited)
    (destination : parent.classic.trustlines asset recipient = some entry)
    (destinationAuthorized : ((entry.flags &&& 1) != 0) = true)
    (destinationWrite : (StellarAsset.classicContext (tokenContext ctx token)).footprint
      (.trustline asset recipient) = some .readWrite)
    (destinationCap : SacClassic.trustlineBounds entry = .ok bounds)
    (destinationWithin : SacClassic.fitsI64 (entry.balance + amount.toInt) ∧ bounds.1 ≤ entry.balance + amount.toInt ∧
      entry.balance + amount.toInt ≤ bounds.2) :
    let invocation := request token sender recipient amount
    let slot := (tokenContext ctx token).storage.slot .persistent (SacContractBalance.key sender)
    let debit := {balance with amount := balance.amount - amount.toInt}
    let credited := parent.classic.putTrustline asset recipient {entry with balance := entry.balance + amount.toInt}
    ∃ next, LinkedLedger.runChild registry ctx fuel (depth + 1) invocation parent = (.ok .void, next) ∧
      Storage.valueAt next.store slot = some ⟨SacContractBalance.encode debit, none⟩ ∧
      next.classic = credited ∧ next.contractTtl = renewed.contractTtl ∧ next.objects = parent.objects ∧
      next.auth = (parent.auth.pushFrame ⟨token, invocation.functionName, invocation.args⟩).popFrame ∧
      next.signedAuthorization = none ∧
      next.events = GuestEvents.record parent.events token
        [SacMetadata.symbolValue "transfer", .contractAddress sender, .address recipient, .string metadata.name]
        (StellarAsset.intValue amount.toInt) ∧
      (∀ other, other ≠ slot →
        (Storage.valueAt next.store other).map (·.value) = (Storage.valueAt parent.store other).map (·.value) ∧
        Storage.ttlAt next.store other = Storage.ttlAt parent.store other) ∧
      ∃ old current, Storage.ttlAt parent.store slot = some old ∧ Storage.ttlAt next.store slot = some current ∧
        old.toNat ≤ current.toNat := by
  dsimp only
  let invocation := request token sender recipient amount
  let childCtx := tokenContext ctx token
  let slot := childCtx.storage.slot .persistent (SacContractBalance.key sender)
  obtain ⟨argv, objects, encoded⟩ := encodesPayout token sender recipient amount
  let child := LinkedLedger.enterChild parent invocation objects
  let live := {child with contractTtl := renewed.contractTtl}
  have authenticated : StellarAsset.authorize child (.contract sender) = .ok child :=
    childDirectlyAuthorized parent invocation objects sender invoker ancestors frames contractCall isSender
  have childTtl : StellarAsset.extend childCtx child = .ok live :=
    childKeepsRenewal childCtx parent renewed invocation objects executableTtl
  obtain ⟨paid, stored, otherSlots, ttl⟩ := issued_asset_payout childCtx child child live sender recipient issuer
    asset balance entry metadata amount.toInt bounds written debited positive amountFits authenticated childTtl
    identified text issued different source sourceAuthorized funded sourceFits sourceWrite balanceTtl destination
    destinationAuthorized destinationWrite destinationCap destinationWithin
  let childAfter : GuestLedger.State := {live with
    store := debited
    classic := parent.classic.putTrustline asset recipient {entry with balance := entry.balance + amount.toInt}
    events := GuestEvents.record parent.events token
      [SacMetadata.symbolValue "transfer", .contractAddress sender, .address recipient, .string metadata.name]
      (StellarAsset.intValue amount.toInt)}
  let next := LinkedLedger.leaveChild parent childAfter token
  let authorizer := LinkedLedger.stellarAssetChildAuthorize registry childCtx fuel depth
  have authorized : authorizer child (.contract sender) = .ok child := by
    have childUnsigned : child.signedAuthorization = none := by
      simp [child, LinkedLedger.enterChild, unsigned]
    exact (LinkedLedger.stellarAssetChildAuthorize_unsigned registry childCtx fuel depth child
      (.contract sender) childUnsigned).trans authenticated
  have nativePaid : StellarAsset.transfer childCtx child (.contract sender) (.account recipient) none
      amount.toInt authorizer = .ok childAfter := by
    have standard : StellarAsset.authorize child (.contract sender) = .ok child := authenticated
    change StellarAsset.transfer childCtx child (.contract sender) (.account recipient) none
      amount.toInt StellarAsset.authorize = .ok childAfter at paid
    simp only [StellarAsset.transfer, Int.not_lt.mpr (Int.le_of_lt positive), ↓reduceIte, standard] at paid
    simp only [StellarAsset.transfer, Int.not_lt.mpr (Int.le_of_lt positive), ↓reduceIte, authorized]
    exact paid
  have invoked : StellarAsset.invoke childCtx child invocation.functionName invocation.args authorizer =
      .ok (.void, childAfter) := by
    change (StellarAsset.transfer childCtx child (.contract sender) (.account recipient) none
      amount.toInt authorizer).bind (fun result => .ok (RuntimeVal.void, result)) = _
    rw [nativePaid]
    rfl
  have ran : LinkedLedger.runChild registry ctx fuel (depth + 1) invocation parent = (.ok .void, next) := by
    have step := LinkedLedger.runChild_resolvedStellarAsset registry ctx fuel depth invocation parent
      argv objects available resolved encoded
    change _ = (match StellarAsset.invoke childCtx child invocation.functionName invocation.args authorizer with
      | .ok (value, after) => (Except.ok value, LinkedLedger.leaveChild parent after invocation.contractId)
      | .error trap => (Except.error trap, LinkedLedger.rollbackChild parent child)) at step
    rw [invoked] at step
    exact step
  have slotUnchanged : next.store slot = debited slot := by
    simp [next, LinkedLedger.leaveChild, slot, Storage.Context.slot, childAfter]
  have returnedUnsigned : next.signedAuthorization = none := by
    simp [next, childAfter, live, child, LinkedLedger.leaveChild, LinkedLedger.enterChild, unsigned]
  refine ⟨next, ran, ?_, rfl, rfl, rfl, rfl, returnedUnsigned, rfl, ?_, ?_⟩
  · change Storage.valueAt next.store slot = _
    simpa only [Storage.valueAt, slotUnchanged] using stored
  · intro other outside
    obtain ⟨raw, lifetime⟩ := returnedEntryContents parent childAfter token other
    have kept := otherSlots other outside
    change debited other = parent.store other at kept
    simpa only [next, childAfter, Storage.valueAt, Storage.ttlAt, kept] using And.intro raw lifetime
  · obtain ⟨old, current, initial, final, monotone⟩ := ttl
    refine ⟨old, current, initial, ?_, monotone⟩
    change Storage.ttlAt next.store slot = _
    simpa only [Storage.ttlAt, slotUnchanged] using final

end LendingVerification.SacPayout

#audit_soroban_theorem LendingVerification.SacPayout.issued_asset_payout
#audit_soroban_theorem LendingVerification.SacPayout.linked_issued_asset_payout
