import SupplyPublicUnpaused
import SupplyPaymentIterator
import SorobanLean.ProofAudit

namespace LendingController.SupplyPrepared

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply
open LendingVerification.AccountIdDecoder

abbrev Word := GuestObjects.Word

def request (caller : GuestObjects.Account) (id : Word) (spoke : BitVec 32)
    (payments : List RuntimeVal) (grants : List (Auth.Tree RuntimeVal)) : GuestLedger.Request :=
  ⟨"supply", [.address caller, .u64 id, .u32 spoke, .vector payments], grants⟩

private theorem inlineDecoder (id : Word) (small : id.toNat < GuestU64.smallMaxExclusive) :
    Integer.wrapI64 (GuestU64.encodeInline id) &&& 255 = 6 ∧
      id = GuestU64.encodeInline id >>> 8 := by
  have encoded : (GuestU64.encodeInline id).toNat = 256 * id.toNat + 6 := by
    rw [GuestU64.encodeInline, Value.pack_nat, BitVec.toNat_setWidth,
      Nat.mod_eq_of_lt (show id.toNat < 2^56 from small)]
    change id.toNat * 256 + 6 = _
    omega
  constructor
  · apply BitVec.eq_of_toNat_eq
    simp only [Integer.wrapI64, BitVec.toNat_and, BitVec.toNat_setWidth]
    change ((GuestU64.encodeInline id).toNat % 2^32) &&& (2^8 - 1) = 6
    rw [Nat.and_two_pow_sub_one_eq_mod, Nat.mod_mod_of_dvd _ (by decide : 2^8 ∣ 2^32), encoded]
    omega
  · apply BitVec.eq_of_toNat_eq
    rw [BitVec.toNat_ushiftRight, encoded, Nat.shiftRight_eq_div_pow]
    omega

private def initialState (ctx : GuestLedger.Context) (ledger : GuestLedger.LedgerState)
    (call : GuestLedger.Request) (objects : GuestObjects.Table) : GuestLedger.State :=
  ⟨GuestLedger.startStorageFrame ledger.store,
    SourceAccountAuth.State.start ctx.source ⟨ctx.contractId, call.functionName, call.args⟩ call.grants,
    objects, ledger.contractTtl, #[], ctx.initialPrng, none, [], ledger.classic, [], none⟩

private theorem spokeTag (spoke : BitVec 32) : Value.fromU32 spoke &&& 255 = 4 := by
  apply BitVec.eq_of_toNat_eq
  rw [BitVec.toNat_and]
  change (Value.fromU32 spoke).toNat &&& (2^8 - 1) = 4
  rw [Nat.and_two_pow_sub_one_eq_mod]
  have tag : Value.rawTag (Value.fromU32 spoke) = 4 := by
    rw [Value.fromU32, Value.rawTag_packFields]
    rfl
  exact congrArg BitVec.toNat tag

private theorem referenceTag (index : Nat) (tag : BitVec 8) :
    GuestObjects.reference index tag &&& 255 = tag.setWidth 64 := by
  apply BitVec.eq_of_toNat_eq
  simp only [BitVec.toNat_and, BitVec.toNat_setWidth]
  change (GuestObjects.reference index tag).toNat &&& (2^8 - 1) = tag.toNat % 2^64
  have tagFits := tag.isLt
  rw [Nat.and_two_pow_sub_one_eq_mod, Nat.mod_eq_of_lt (by omega : tag.toNat < 2^64)]
  exact congrArg BitVec.toNat (GuestObjects.rawTag_reference index tag)

private theorem new_payment_entries (table : GuestObjects.Table) (payments : List RuntimeVal)
    (room : table.size < 2^31) :
    let entries := payments.map fun value => (⟨value, none⟩ : GuestObjects.VectorEntry)
    GuestObjects.vectorEntries (table.push (.vector entries)) (GuestObjects.reference table.size 75) = .ok entries := by
  intro entries
  have lookup : GuestObjects.lookup (table.push (.vector entries)) (GuestObjects.reference table.size 75) =
      .ok (.vector entries) := GuestObjects.alloc_lookup table (.vector entries) room
  unfold GuestObjects.vectorEntries
  rw [lookup]
  rfl

/-- Exact public Host preparation for all U64 account identifiers and U32 spoke
    identifiers, with any admitted runtime payment vector and source grants. -/
theorem prepare_supply (artifact : LinkedLedger.Artifact 28) (ctx : GuestLedger.Context)
    (ledger : GuestLedger.LedgerState) (caller : GuestObjects.Account) (id : Word) (spoke : BitVec 32)
    (payments : List RuntimeVal) (grants : List (Auth.Tree RuntimeVal))
    (inlineChecked : inlineChecked artifact.loaded.core = true)
    (objectChecked : objectChecked artifact.loaded.core = true)
    (paymentsValid : GuestInt256.validateDecodedValue (.vector payments) = .ok ()) :
    let call := request caller id spoke payments grants
    ∃ (args : SupplyExport.Arguments) (objects : GuestObjects.Table),
      let initial := initialState ctx ledger call objects
      GuestLedger.prepare ctx ledger.store call ledger.contractTtl ledger.classic = .ok (args.words, initial) ∧
      args.caller &&& 255 = 77 ∧ args.spoke &&& 255 = 4 ∧ args.assets &&& 255 = 75 ∧
      GuestObjects.readAccount objects args.caller = .ok caller ∧
      SupplyExport.DecodableAccountId artifact.loaded.core objects args.account ∧
      SupplyExport.AccountIdValue objects args.account id ∧
      GuestObjects.vectorEntries objects args.assets = .ok (payments.map fun value => ⟨value, none⟩) ∧
      objects.size ≤ 3 := by
  intro call
  let account : GuestObjects.Object := .scalar (.address caller)
  let idObject : GuestObjects.Object := .scalar (.u64 id)
  let paymentObject : GuestObjects.Object := .vector (payments.map fun value => ⟨value, none⟩)
  by_cases inline : id.toNat < GuestU64.smallMaxExclusive
  · let objects := #[account, paymentObject]
    let args : SupplyExport.Arguments := ⟨GuestObjects.reference 0 77, GuestU64.encodeInline id,
      Value.fromU32 spoke, GuestObjects.reference 1 75⟩
    have callerRead : GuestObjects.readAccount objects args.caller = .ok caller := by
      change GuestObjects.readAccount objects (GuestObjects.reference 0 77) = _
      unfold GuestObjects.readAccount
      rw [GuestObjects.lookup_reference objects 0 77 (by decide)]
      rfl
    have decoded := inlineDecoder id inline
    refine ⟨args, objects, ?_, referenceTag 0 77, spokeTag spoke, referenceTag 1 75, callerRead, .inline inlineChecked decoded.1,
      .inl decoded, new_payment_entries #[account] payments (by change 1 < 2^31; decide),
      by change 2 ≤ 3; decide⟩
    simp [call, request, initialState, GuestLedger.prepare, GuestLedger.encodeArgs, GuestInt256.encode,
      GuestObjects.encode, GuestObjects.alloc, GuestObjects.Object.tag, SupplyExport.Arguments.words,
      args, inline, paymentsValid, account, paymentObject, objects, List.forIn_cons, List.forIn_nil,
      Bind.bind, Except.bind, Pure.pure, Except.pure]
  · let objects := #[account, idObject, paymentObject]
    let args : SupplyExport.Arguments := ⟨GuestObjects.reference 0 77, GuestObjects.reference 1 64,
      Value.fromU32 spoke, GuestObjects.reference 2 75⟩
    have callerRead : GuestObjects.readAccount objects args.caller = .ok caller := by
      change GuestObjects.readAccount objects (GuestObjects.reference 0 77) = _
      unfold GuestObjects.readAccount
      rw [GuestObjects.lookup_reference objects 0 77 (by decide)]
      rfl
    have readId : GuestObjects.readU64 objects args.account = .ok id := by
      change GuestObjects.readU64 objects (GuestObjects.reference 1 64) = _
      unfold GuestObjects.readU64
      rw [GuestObjects.lookup_reference objects 1 64 (by decide)]
      rfl
    refine ⟨args, objects, ?_, referenceTag 0 77, spokeTag spoke, referenceTag 2 75, callerRead,
      .object id objectChecked (GuestObjects.rawTag_reference 1 64) readId,
      .inr ⟨GuestObjects.rawTag_reference 1 64, readId⟩, new_payment_entries #[account, idObject] payments (by change 2 < 2^31; decide),
      by change 3 ≤ 3; decide⟩
    simp [call, request, initialState, GuestLedger.prepare, GuestLedger.encodeArgs, GuestInt256.encode,
      GuestObjects.encode, GuestObjects.alloc, GuestObjects.Object.tag, SupplyExport.Arguments.words,
      args, inline, paymentsValid, account, idObject, paymentObject, objects, List.forIn_cons, List.forIn_nil,
      Bind.bind, Except.bind, Pure.pure, Except.pure]

/-- A prepared nonempty Supply from an authorized source account reaches the
    initialized accumulator in the loaded export with its exact original
    payment entries. The admitted ledger includes the inactive guard states.
    Checked iterator execution reaches the first payment fetched from that vector. -/
theorem public_supply_initializes_nonempty_aggregation
    (artifact : LinkedLedger.Artifact 28) (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (ledger : GuestLedger.LedgerState) (inst : VM.Instance)
    (caller : GuestObjects.Account) (id : Word) (spoke : BitVec 32)
    (payments : List RuntimeVal) (grants : List (Auth.Tree RuntimeVal))
    (inlineDecoderChecked : inlineChecked artifact.loaded.core = true)
    (objectDecoderChecked : objectChecked artifact.loaded.core = true)
    (entryChecked : SupplyExport.controllerSupplyEntryChecked artifact.loaded.core = true)
    (pauseChecked : SupplyExport.controllerSupplyPauseEntryChecked artifact.loaded.core = true)
    (branchChecked : SupplyPause.controllerSupplyPauseBranchChecked artifact.loaded.core = true)
    (readerChecked : PauseReader.controllerPauseReaderChecked artifact.loaded.core = true)
    (builderChecked : PauseKeyBuilder.controllerPauseKeyBuilderChecked artifact.loaded.core = true)
    (balance : BalanceRequest.controllerBalanceRequestsChecked artifact.loaded.core = true)
    (vectorImport : BalanceRequest.controllerBalanceVectorImportChecked artifact.loaded.core = true)
    (memoryExport : artifact.loaded.core.exports.any (fun item => item.name == "memory" &&
      item.kind == .memory && item.index == 0) = true)
    (authorizationChecked : SupplyAuthorization.controllerSupplyAuthorizationChecked artifact.loaded.core = true)
    (flashGuardChecked : SupplyFlashRead.controllerSupplyFlashGuardChecked artifact.loaded.core = true)
    (flashBuilderChecked : SupplyFlashBuilder.controllerFlashBuilderChecked artifact.loaded.core = true)
    (batchChecked : SupplyAggregation.controllerSupplyAggregationChecked artifact.loaded.core = true)
    (accumulatorsChecked : SupplyAggregationInit.checked artifact.loaded.core = true)
    (fuel : Nat) (memory : MemoryState)
    (stack : inst.globals[0]? = some (.i32 16384))
    (visible : inst.memory = some memory) (memorySize : memory.bytes.size = 65536)
    (literal : PauseSymbol.PauseBytes memory) (localsRoom : 12 ≤ limits.locals)
    (flashLiteral : SymbolCodec.newFromLinearMemory (some memory) 17423 16 = .ok SupplyFlashSymbol.label)
    (flashReadable : Storage.enforce ctx.storage (ctx.storage.slot .temporary SupplyFlashSymbol.key) .readOnly = .ok ())
    (flashAbsent : ledger.store (ctx.storage.slot .temporary SupplyFlashSymbol.key) = none)
    (flag : Option Bool) (deadline : Option UInt32)
    (unpaused : flag.getD false = false)
    (pauseStored : ledger.store (ctx.storage.slot .instance PauseStorage.key) =
      flag.map (fun value => ⟨.bool value, deadline⟩))
    (authorized : SourceAccountAuth.State)
    (grant : SourceAccountAuth.authorize
      (SourceAccountAuth.State.start ctx.source ⟨ctx.contractId, "supply", (request caller id spoke payments grants).args⟩ grants)
      caller .current = .ok authorized)
    (paymentsValid : GuestInt256.validateDecodedValue (.vector payments) = .ok ())
    (fits : payments.length < 2^32) (nonempty : 0 < payments.length) :
    let call := request caller id spoke payments grants
    let callback := LinkedLedger.contractFrameHost 28 artifact.loaded.core ctx nested
    ∃ args initial entryTail afterGuards final publicRest,
      GuestLedger.prepare ctx ledger.store call ledger.contractTtl ledger.classic = .ok (args.words, initial) ∧
      VM.runExportOnInstance artifact.loaded.core inst callback initial "supply" args.words fuel limits =
        (let (result, updated) :=
          VM.run artifact.loaded.core callback limits fuel (SupplyExport.entryState inst initial args entryTail)
         (result, updated.host)) ∧
      VM.Advances (VM.step artifact.loaded.core callback limits)
        (SupplyExport.entryState inst initial args entryTail) afterGuards ∧
      VM.Advances (VM.step artifact.loaded.core callback limits) afterGuards final ∧
      (SupplyAggregation.nonemptyContinuation artifact.loaded.core).map (·.drop 4) = some final.frame.code ∧
      final.frame.stack = [] ∧ final.frame.locals[0]? = some (.i64 args.assets) ∧
      final.frame.locals[1]? = some (.i32 (16384 - 320 - 112)) ∧
      final.callers = {afterGuards.frame with code := publicRest} :: afterGuards.callers ∧
      final.inst.memory = afterGuards.inst.memory ∧
      final.host = {afterGuards.host with
        objects := (afterGuards.host.objects.push (.vector [])).push (.map [])} ∧
      final.host.auth = authorized ∧ final.host.events = #[] ∧ final.host.classic = ledger.classic ∧
      GuestObjects.vectorEntries final.host.objects args.assets = .ok (payments.map fun value => ⟨value, none⟩) ∧
      ∃ vectorWire mapWire,
        final.frame.locals[5]? = some (.i64 vectorWire) ∧ final.frame.locals[6]? = some (.i64 mapWire) ∧
        GuestObjects.vectorEntries final.host.objects vectorWire = .ok [] ∧
        GuestObjects.mapEntries final.host.objects mapWire = .ok [] ∧
      (SupplyCursor.checked artifact.loaded.core = true →
        let base : BitVec 32 := 16384 - 320 - 112
        ∃ cursor priorMemory cursorMemory, ∃ path : SupplyCursor.LoopPath,
          VM.Advances (VM.step artifact.loaded.core callback limits) final cursor ∧
          cursor.frame.code = path.body ∧ cursor.frame.stack = [] ∧
          cursor.frame.labels = path.labels final.frame.labels ∧
          cursor.callers = final.callers ∧ cursor.host = final.host ∧
          final.inst.memory = some priorMemory ∧
          cursor.inst = {final.inst with memory := some cursorMemory} ∧
          cursorMemory.bytes.size = 65536 ∧
          (∀ i, i < base.toNat + 48 ∨ base.toNat + 64 ≤ i → cursorMemory.bytes[i]? = priorMemory.bytes[i]?) ∧
          cursor.frame.locals = final.frame.locals.setIfInBounds 4 (.i64 (Value.fromU32 (BitVec.ofNat 32 payments.length))) ∧
          Memory.load cursorMemory.bytes base 48 8 = .ok args.assets ∧
          Memory.load cursorMemory.bytes base 56 4 = .ok (0 : BitVec 32) ∧
          Memory.load cursorMemory.bytes base 60 4 = .ok (BitVec.ofNat 32 payments.length) ∧
          cursor.inst.globals[0]? = some (.i32 base) ∧
          (SupplyPaymentIterator.checked artifact.loaded.core = true →
            SupplyPaymentIterator.FirstFetch artifact.loaded.core callback limits cursor path base args.assets
              ⟨payments.head (List.ne_nil_of_length_pos nonempty), none⟩)) := by
  intro call callback
  obtain ⟨args, objects, ready, callerTag, spokeTag, assetsTag, callerRead, decodable, _, entries, count⟩ :=
    prepare_supply artifact ctx ledger caller id spoke payments grants inlineDecoderChecked objectDecoderChecked paymentsValid
  let initial := initialState ctx ledger call objects
  let batch := payments.map fun value => (⟨value, none⟩ : GuestObjects.VectorEntry)
  have flash : initial.store (ctx.storage.slot .temporary SupplyFlashSymbol.key) = none := by
    change (GuestLedger.startStorageFrame ledger.store) (ctx.storage.slot .temporary SupplyFlashSymbol.key) = _
    simp [GuestLedger.startStorageFrame, flashAbsent]
  have paused : initial.store (ctx.storage.slot .instance PauseStorage.key) =
      flag.map (fun value => ⟨⟨.bool value, none⟩, deadline⟩) := by
    change GuestLedger.startStorageFrame ledger.store (ctx.storage.slot .instance PauseStorage.key) = _
    simp only [GuestLedger.startStorageFrame, pauseStored]
    cases flag <;> rfl
  obtain ⟨entryTail, authorizationTail, account, afterGuards, tail, value, evaluates, throughGuards,
      code, _, _, _, assetsLocal, empty, publicStack, publicMemory, appends, auth, _, events, classic⟩ :=
    SupplyPublicUnpaused.loaded_supply_unpaused_source_account_passes_flash_guard artifact.loaded
      entryChecked pauseChecked branchChecked readerChecked builderChecked balance vectorImport memoryExport
      ctx nested limits inst initial args fuel memory stack visible memorySize literal (by omega)
      (by change objects.size + 2 < 2^31; omega) callerTag decodable spokeTag assetsTag
      authorizationChecked flashGuardChecked flashBuilderChecked flashLiteral flashReadable flash
      caller callerRead rfl authorized grant flag none deadline unpaused (fun _ _ => .inl rfl) paused
  have originalPayments : GuestObjects.vectorEntries afterGuards.host.objects args.assets = .ok batch := by
    rw [appends]
    apply SupplyUnpaused.vector_survives_append
    apply SupplyUnpaused.vector_survives_append
    apply SupplyUnpaused.vector_survives_append
    exact entries
  have allocationRoom : afterGuards.host.objects.size + 1 < 2^31 := by
    rw [appends]
    simp only [Array.size_push]
    change objects.size + 1 + 1 + 1 + 1 < 2^31
    omega
  have fitting : batch.length < 2^32 := by simpa [batch] using fits
  have positive : 0 < batch.length := by simpa [batch] using nonempty
  obtain ⟨publicRest, rest, final, shape, advances, resumed, stackEmpty, assetWord, scratchWord,
      zeroOutput, zeroLength, vector, map, callers, reservedStack, unchangedMemory, state⟩ :=
    SupplyAggregationInit.loaded_supply_nonempty_batch_initializes_accumulators artifact.loaded batchChecked accumulatorsChecked
      ctx nested limits afterGuards args.assets (16384 - 320) batch (by rw [code]; exact tail)
      assetsLocal empty publicStack localsRoom allocationRoom originalPayments fitting positive
  have checkedContinuation :
      (SupplyAggregation.nonemptyContinuation artifact.loaded.core).map (·.drop 4) = some final.frame.code := by
    rw [shape, resumed]
    rfl
  have finalPayments : GuestObjects.vectorEntries final.host.objects args.assets =
      .ok (payments.map fun value => ⟨value, none⟩) := by
    rw [state]
    apply SupplyUnpaused.vector_survives_append
    apply SupplyUnpaused.vector_survives_append
    exact originalPayments
  refine ⟨args, initial, entryTail, afterGuards, final, publicRest, ready, evaluates, throughGuards, advances,
    checkedContinuation, stackEmpty, assetWord, scratchWord, callers, unchangedMemory, state,
    state ▸ auth, state ▸ events, state ▸ classic, finalPayments, _, _, vector, map, ?_, ?_, ?_⟩
  · rw [state]
    have allocated : GuestObjects.lookup (afterGuards.host.objects.push (.vector []))
        (GuestObjects.reference afterGuards.host.objects.size 75) = .ok (.vector []) :=
      GuestObjects.alloc_lookup _ _ (by omega)
    have retained := SupplyUnpaused.lookup_survives_append _ (.map []) _ _ allocated
    unfold GuestObjects.vectorEntries
    rw [retained]
    rfl
  · rw [state]
    have allocated : GuestObjects.lookup ((afterGuards.host.objects.push (.vector [])).push (.map []))
        (GuestObjects.reference (afterGuards.host.objects.push (.vector [])).size 76) = .ok (.map []) :=
      GuestObjects.alloc_lookup _ _ (by simpa using allocationRoom)
    unfold GuestObjects.mapEntries
    rw [allocated]
    rfl

  · intro cursorChecked
    obtain ⟨cursorMemory, visible, size, _⟩ := publicMemory
    have finalVisible := unchangedMemory.trans visible
    have space : (16384 - 320 - 112 : BitVec 32).toNat + 64 ≤ cursorMemory.bytes.size := by
      rw [size]
      decide
    obtain ⟨cursor, cursorBytes, path, trace, cursorCode, cursorStack, cursorLabels, cursorLocals,
      cursorCallers, cursorHost, cursorInstance, vectorRead, indexRead, countRead, cursorSize, frame⟩ :=
      SupplyCursor.loaded_supply_initializes_payment_cursor artifact.loaded cursorChecked ctx nested limits final
        (16384 - 320 - 112) args.assets 0 batch cursorMemory checkedContinuation stackEmpty assetWord scratchWord
        zeroLength finalVisible space finalPayments fitting
    have sameLength : batch.length = payments.length := by simp [batch]
    have firstCount : Memory.load cursorBytes (16384 - 320 - 112) 60 4 = .ok (BitVec.ofNat 32 payments.length) := by
      simpa only [sameLength] using countRead
    refine ⟨cursor, cursorMemory, _, path, trace, cursorCode, cursorStack, cursorLabels,
      cursorCallers, cursorHost, finalVisible, cursorInstance, cursorSize.trans size, frame,
      by simpa only [sameLength] using cursorLocals, vectorRead, indexRead, firstCount, ?_, ?_⟩
    · rw [cursorInstance]
      exact reservedStack
    · intro iteratorChecked
      let base : BitVec 32 := 16384 - 320 - 112
      let first : GuestObjects.VectorEntry := ⟨payments.head (List.ne_nil_of_length_pos nonempty), none⟩
      let remaining : List GuestObjects.VectorEntry := payments.tail.map fun value => ⟨value, none⟩
      have batchShape : first :: remaining = batch := by
        exact congrArg (List.map fun value => (⟨value, none⟩ : GuestObjects.VectorEntry))
          (List.cons_head_tail (List.ne_nil_of_length_pos nonempty))
      have remainingLength : payments.length = 1 + remaining.length := by
        rw [← sameLength, ← batchShape]
        simp [Nat.add_comm]
      have baseAt : cursor.frame.locals[1]? = some (.i32 base) := by
        rw [cursorLocals, Array.getElem?_setIfInBounds_ne (by decide : 4 ≠ 1)]
        exact scratchWord
      have outputAt : cursor.frame.locals[2]? = some (.i32 0) := by
        rw [cursorLocals, Array.getElem?_setIfInBounds_ne (by decide : 4 ≠ 2)]
        exact zeroOutput
      have visibleAtCursor : cursor.inst.memory = some {cursorMemory with bytes := cursorBytes} :=
        congrArg VM.Instance.memory cursorInstance
      exact SupplyPaymentIterator.loaded_supply_fetches_first_payment artifact.loaded iteratorChecked ctx nested limits cursor
        path base 0 {cursorMemory with bytes := cursorBytes} args.assets first remaining cursorCode cursorStack baseAt outputAt
        (by omega) visibleAtCursor indexRead (remainingLength ▸ firstCount) vectorRead
        (by rw [batchShape, cursorHost]; exact finalPayments) (by decide) (by omega)

end LendingController.SupplyPrepared

#audit_soroban_theorem LendingController.SupplyPrepared.prepare_supply

#audit_soroban_theorem LendingController.SupplyPrepared.public_supply_initializes_nonempty_aggregation
