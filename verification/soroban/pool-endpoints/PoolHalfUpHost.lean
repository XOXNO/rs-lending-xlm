import PoolHalfUpExecution
import SorobanLean.Host.GuestInt256

namespace LendingVerification.PoolHalfUp

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

private abbrev Word := BitVec 64

private def mulImport : Import := ⟨"i", "x", 1⟩
private def addImport : Import := ⟨"i", "v", 1⟩
private def divImport : Import := ⟨"i", "y", 1⟩

private theorem guest_mul (table : GuestObjects.Table) (memory : Option MemoryState) (left right : Word)
    (x y : Math.Word) (validLeft : GuestInt256.readInt256 table .signed left = .ok x)
    (validRight : GuestInt256.readInt256 table .signed right = .ok y)
    (result : Math.Word) (computed : Math.i256_mul x y = .ok result)
    (wire : Word) (next : GuestObjects.Table)
    (encoded : GuestInt256.encodeInt256 table .signed result = .ok (wire, next)) :
    GuestInt256.invoke mulImport #[.i64 left, .i64 right] memory table =
      ⟨.ok (some (.i64 wire)), memory, next⟩ := by
  rw [GuestInt256.invoke_binary _ _ _ .signed (fun a b => (Math.i256_mul a b).map some)
    _ _ _ _ rfl validLeft validRight, computed]
  exact congrArg _ encoded

private theorem guest_add (table : GuestObjects.Table) (memory : Option MemoryState) (left right : Word)
    (x y : Math.Word) (validLeft : GuestInt256.readInt256 table .signed left = .ok x)
    (validRight : GuestInt256.readInt256 table .signed right = .ok y)
    (result : Math.Word) (computed : Math.i256_add x y = .ok result)
    (wire : Word) (next : GuestObjects.Table)
    (encoded : GuestInt256.encodeInt256 table .signed result = .ok (wire, next)) :
    GuestInt256.invoke addImport #[.i64 left, .i64 right] memory table =
      ⟨.ok (some (.i64 wire)), memory, next⟩ := by
  rw [GuestInt256.invoke_binary _ _ _ .signed (fun a b => (Math.i256_add a b).map some)
    _ _ _ _ rfl validLeft validRight, computed]
  exact congrArg _ encoded

private theorem guest_div (table : GuestObjects.Table) (memory : Option MemoryState) (left right : Word)
    (x y : Math.Word) (validLeft : GuestInt256.readInt256 table .signed left = .ok x)
    (validRight : GuestInt256.readInt256 table .signed right = .ok y)
    (result : Math.Word) (computed : Math.i256_div x y = .ok result)
    (wire : Word) (next : GuestObjects.Table)
    (encoded : GuestInt256.encodeInt256 table .signed result = .ok (wire, next)) :
    GuestInt256.invoke divImport #[.i64 left, .i64 right] memory table =
      ⟨.ok (some (.i64 wire)), memory, next⟩ := by
  rw [GuestInt256.invoke_binary _ _ _ .signed (fun a b => (Math.i256_div a b).map some)
    _ _ _ _ rfl validLeft validRight, computed]
  exact congrArg _ encoded

private theorem lookup_survives_push (table : GuestObjects.Table) (object : GuestObjects.Object)
    (wire : Word) (found : GuestObjects.lookup table wire = .ok value) :
    GuestObjects.lookup (table.push object) wire = .ok value := by
  unfold GuestObjects.lookup at found ⊢
  dsimp only at found ⊢

  split at found
  · contradiction
  · rename_i invalid
    rw [ite_eq_right invalid]
    cases valueAt : table[(SorobanLean.Host.Value.major wire).toNat / 2]? with
    | none => simp [valueAt] at found
    | some stored =>
      have bound := (Array.getElem?_eq_some_iff.mp valueAt).1
      rw [Array.getElem?_push_lt bound, ← Array.getElem?_eq_getElem bound, valueAt]
      simpa [valueAt] using found

private theorem int256_survives_push (table : GuestObjects.Table) (object : GuestObjects.Object)
    (wire : Word) (found : GuestInt256.readInt256 table .signed wire = .ok bits) :
    GuestInt256.readInt256 (table.push object) .signed wire = .ok bits := by
  unfold GuestInt256.readInt256 at found ⊢
  split at found
  · rename_i inline
    rw [ite_eq_left inline]
    exact found
  · rename_i inline
    rw [ite_eq_right inline]
    unfold GuestInt256.readInt256Object at found ⊢
    split at found
    · contradiction
    · rename_i valid
      rw [ite_eq_right valid]
      cases lookup : GuestObjects.lookup table wire with
      | error error => simp [lookup, Bind.bind, Except.bind] at found
      | ok objectFound =>
        have retained := lookup_survives_push table object wire lookup
        rw [retained]
        simpa [lookup, Bind.bind, Except.bind] using found

private theorem encodes_with_room (table : GuestObjects.Table) (result : Math.Word)
    (capacity : table.size < 2^31) :
    ∃ wire next, GuestInt256.encodeInt256 table .signed result = .ok (wire, next) ∧
      next.size ≤ table.size + 1 ∧
      ∀ old bits, GuestInt256.readInt256 table .signed old = .ok bits →
        GuestInt256.readInt256 next .signed old = .ok bits := by
  rw [GuestInt256.encode_int256_spec]
  split
  · exact ⟨_, table, rfl, by omega, fun _ _ found => found⟩
  · unfold GuestObjects.alloc
    rw [ite_eq_left capacity]
    exact ⟨_, _, rfl, by simp, fun old _ found => int256_survives_push table _ old found⟩

private inductive WideOp where
  | multiply
  | add
  | divide

private def WideOp.imported : WideOp → Import
  | .multiply => mulImport
  | .add => addImport
  | .divide => divImport

private theorem lift_arithmetic_reply (wasm : Module) (op : WideOp)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested)
    (state : GuestLedger.State) (memory : Option MemoryState) (left right wire : Word)
    (objects : GuestObjects.Table)
    (exported : wasm.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true)
    (computed : GuestInt256.invoke op.imported #[.i64 left, .i64 right] memory state.objects =
      ⟨.ok (some (.i64 wire)), memory, objects⟩) :
    LinkedLedger.contractFrameHost 28 wasm ctx nested op.imported
      #[.i64 left, .i64 right] memory state =
      ⟨.ok (some (.i64 wire)), memory, {state with objects}⟩ := by
  let argv : Array SorobanLean.Wasm.Value := #[.i64 left, .i64 right]
  have noCall : GuestCall.supports op.imported = false := by cases op <;> rfl
  have noCreation : ContractCreation.supports op.imported = false := by cases op <;> rfl
  have noUpload : op.imported.moduleName ≠ "l" := by cases op <;> decide
  have noDelegation : GuestDelegatedAccountAuth.supports op.imported = false := by cases op <;> rfl
  have noSigned : state.signedAuthorization.bind
      (fun _ => GuestAuth.decodeRequest state.objects op.imported argv) = none := by
    cases op <;> cases state.signedAuthorization <;> rfl
  rw [LinkedLedger.contractFrameHost_ledger 28 wasm ctx nested op.imported argv memory state
    exported noCall noCreation (.inl noUpload) noDelegation noSigned]
  have route : GuestLedger.route op.imported = some .integer := by cases op <;> rfl
  change GuestLedger.invoke ctx op.imported argv memory state = _
  unfold GuestLedger.invoke
  rw [route]
  change (let reply := GuestInt256.invoke op.imported argv memory state.objects
          (⟨reply.result, reply.memory, {state with objects := reply.state}⟩ : VM.HostReply GuestLedger.State)) = _
  rw [computed]

/-- With valid signed operands and at most three additional object slots, the
three exact linked Host calls always finish. Their reply keeps the same
linear memory and all Host fields except the integer object table. -/
theorem linked_half_up_arithmetic {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested)
    (state : GuestLedger.State) (memory : Option MemoryState) (left right half denominator : Word)
    (x y d : BitVec 128) (hx : 0 ≤ x.toInt) (hy : 0 ≤ y.toInt) (hd : 0 < d.toInt)
    (capacity : state.objects.size + 2 < 2^31)
    (exported : artifact.core.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true)
    (decodedLeft : GuestInt256.readInt256 state.objects .signed left = .ok (widen x))
    (decodedRight : GuestInt256.readInt256 state.objects .signed right = .ok (widen y))
    (decodedHalf : GuestInt256.readInt256 state.objects .signed half = .ok (BitVec.ofInt 256 (d.toInt / 2)))
    (decodedDen : GuestInt256.readInt256 state.objects .signed denominator = .ok (widen d)) :
    let guestHost := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    ∃ product shifted quotient afterMul afterAdd afterDiv result,
      guestHost mulImport #[.i64 left, .i64 right] memory state =
        ⟨.ok (some (.i64 product)), memory, {state with objects := afterMul}⟩ ∧
      guestHost addImport #[.i64 product, .i64 half] memory {state with objects := afterMul} =
        ⟨.ok (some (.i64 shifted)), memory, {state with objects := afterAdd}⟩ ∧
      guestHost divImport #[.i64 shifted, .i64 denominator] memory {state with objects := afterAdd} =
        ⟨.ok (some (.i64 quotient)), memory, {state with objects := afterDiv}⟩ ∧
      GuestInt256.readInt256 afterDiv .signed quotient = .ok result ∧ result.toInt = rounded x y d := by
  intro guestHost
  obtain ⟨product, shifted, quotient, productExact, addExact, divExact, intExact⟩ :=
    host_half_up_steps x y d hx hy hd
  obtain ⟨productWire, afterMul, productEncoded, afterMulSize, survivesMul⟩ :=
    encodes_with_room state.objects product (by omega)
  obtain ⟨shiftedWire, afterAdd, shiftedEncoded, afterAddSize, survivesAdd⟩ :=
    encodes_with_room afterMul shifted (by omega)
  obtain ⟨quotientWire, afterDiv, quotientEncoded, _, _⟩ :=
    encodes_with_room afterAdd quotient (by omega)
  have productDecoded := GuestInt256.read_int256_encoded productEncoded
  have shiftedDecoded := GuestInt256.read_int256_encoded shiftedEncoded
  have quotientDecoded := GuestInt256.read_int256_encoded quotientEncoded
  have halfDecoded := survivesMul half _ decodedHalf
  have denDecoded := survivesAdd denominator _ (survivesMul denominator _ decodedDen)
  have rawMul := guest_mul state.objects memory left right _ _ decodedLeft decodedRight
    product productExact productWire afterMul productEncoded
  have rawAdd := guest_add afterMul memory productWire half _ _ productDecoded halfDecoded
    shifted addExact shiftedWire afterAdd shiftedEncoded
  have rawDiv := guest_div afterAdd memory shiftedWire denominator _ _ shiftedDecoded denDecoded
    quotient divExact quotientWire afterDiv quotientEncoded
  exact ⟨productWire, shiftedWire, quotientWire, afterMul, afterAdd, afterDiv, quotient,
    lift_arithmetic_reply artifact.core .multiply ctx nested state memory left right productWire afterMul exported rawMul,
    lift_arithmetic_reply artifact.core .add ctx nested {state with objects := afterMul} memory productWire half
      shiftedWire afterAdd exported rawAdd,
    lift_arithmetic_reply artifact.core .divide ctx nested {state with objects := afterAdd} memory shiftedWire denominator
      quotientWire afterDiv exported rawDiv,
    quotientDecoded, intExact⟩

private def signWord (high : Word) : Word := high.sshiftRight 63

private theorem sign_word_int (high : Word) : (signWord high).toInt = if high.toInt < 0 then -1 else 0 := by
  rw [signWord, BitVec.toInt_sshiftRight, Int.shiftRight_eq_div_pow]
  have low := BitVec.le_toInt high
  have up := BitVec.toInt_lt (x := high)
  split <;> omega

private theorem widens_i128_pieces (high low : Word) :
    Int256Codec.obj_from_i256_pieces (.ofBitVec (signWord high))
      (.ofBitVec (signWord high)) (.ofBitVec high) (.ofBitVec low) = widen (high ++ low) := by
  apply BitVec.eq_of_toInt_eq
  rw [Int256Codec.obj_from_i256_pieces_spec, widened_value, BitVec.toInt_append]
  change 2^128 * (2^64 * (signWord high).toInt + (signWord high).toNat) +
      (high.toNat * 2^64 + low.toNat : Nat) = 2^64 * high.toInt + low.toNat
  have highUnsigned := BitVec.toInt_eq_toNat_cond high
  have signUnsigned := BitVec.toInt_eq_toNat_cond (signWord high)
  have shiftSigned := sign_word_int high
  have highWithin := high.isLt
  have signWithin := (signWord high).isLt
  simp only [Int.natCast_add, Int.natCast_mul, Int.natCast_pow]
  by_cases negative : high.toInt < 0
  · rw [ite_eq_left negative] at shiftSigned
    have signEq : signWord high = -1 := BitVec.eq_of_toInt_eq (by exact shiftSigned)
    rw [signEq] at *
    change (2^128 : Int) * (2^64 * (-1) + 18446744073709551615) +
        (high.toNat * 2^64 + low.toNat : Int) = 2^64 * high.toInt + low.toNat
    split at highUnsigned <;> omega
  · rw [ite_eq_right negative] at shiftSigned
    have signEq : signWord high = 0 := BitVec.eq_of_toInt_eq (by exact shiftSigned)
    rw [signEq] at *
    have zeroInt : (0 : BitVec 64).toInt = 0 := rfl
    have zeroNat : (0 : BitVec 64).toNat = 0 := rfl
    rw [zeroInt, zeroNat]
    split at highUnsigned <;> omega

private def partsImport : Import := ⟨"i", "g", 15⟩

private theorem linked_widens_parts (wasm : Module) (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested)
    (state : GuestLedger.State) (memory : Option MemoryState) (high low : Word)
    (exported : wasm.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true)
    (room : state.objects.size < 2^31) :
    let object := GuestObjects.Object.int256 .signed (widen (high ++ low))
    let wire := GuestObjects.reference state.objects.size object.tag
    LinkedLedger.contractFrameHost 28 wasm ctx nested partsImport
      #[.i64 (signWord high), .i64 (signWord high), .i64 high, .i64 low] memory state =
      ⟨.ok (some (.i64 wire)), memory, {state with objects := state.objects.push object}⟩ := by
  intro object wire
  let argv : Array SorobanLean.Wasm.Value :=
    #[.i64 (signWord high), .i64 (signWord high), .i64 high, .i64 low]
  have noSigned : state.signedAuthorization.bind
      (fun _ => GuestAuth.decodeRequest state.objects partsImport argv) = none := by
    cases state.signedAuthorization <;> rfl
  rw [LinkedLedger.contractFrameHost_ledger 28 wasm ctx nested partsImport argv memory state
    exported rfl rfl (.inl (by decide)) rfl noSigned]
  have route : GuestLedger.route partsImport = some .integer := rfl
  change GuestLedger.invoke ctx partsImport argv memory state = _
  unfold GuestLedger.invoke
  rw [route]
  change (let reply := GuestInt256.invoke partsImport argv memory state.objects
          (⟨reply.result, reply.memory, {state with objects := reply.state}⟩ : VM.HostReply GuestLedger.State)) = _
  have invokes := GuestInt256.invoke_from_parts state.objects memory partsImport .signed
    (signWord high) (signWord high) high low rfl
  let bits := Int256Codec.obj_from_i256_pieces (.ofBitVec (signWord high)) (.ofBitVec (signWord high))
    (.ofBitVec high) (.ofBitVec low)
  let allocated := GuestObjects.alloc state.objects (.int256 .signed bits)
  have stored : allocated = .ok (wire, state.objects.push object) := by
    unfold allocated bits
    rw [widens_i128_pieces]
    change GuestObjects.alloc state.objects object = _
    simp only [GuestObjects.alloc, ite_eq_left room, wire]
  have raw : GuestInt256.invoke partsImport argv memory state.objects =
      ⟨.ok (some (.i64 wire)), memory, state.objects.push object⟩ := by
    rw [invokes]
    change (match allocated with
      | .error reason => (⟨.error reason, memory, state.objects⟩ : VM.HostReply GuestObjects.Table)
      | .ok (encoded, next) => ⟨.ok (some (.i64 encoded)), memory, next⟩) = _
    rw [stored]
  rw [raw]

private abbrev frame := @LendingSupply.ReceiptSubtraction.frame
private abbrev Value := SorobanLean.Wasm.Value

/-- The exact f170 wrapper sign-extends both I128 words, invokes the signed
I256 constructor, and returns a handle for the same integer. -/
theorem loaded_pool_widens_signed_i128 {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : executionChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (high low : Word) (rest : List Instr) (saved : List Value)
    (localCapacity : 3 ≤ limits.locals) (objectRoom : state.host.objects.size < 2^31)
    (exported : artifact.core.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true) :
    let guestHost := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let bits := widen (high ++ low)
    let object := GuestObjects.Object.int256 .signed bits
    let objects := state.host.objects.push object
    let wire := GuestObjects.reference state.host.objects.size object.tag
    VM.Advances (VM.step artifact.core guestHost limits)
      (frame state state.frame.locals (.call 170 :: rest) (.i64 high :: .i64 low :: saved))
      (frame {state with «host» := {state.host with objects}} state.frame.locals rest (.i64 wire :: saved)) ∧
    GuestInt256.readInt256 objects .signed wire = .ok bits := by
  intro guestHost bits object objects wire
  let step := VM.step artifact.core guestHost limits
  obtain ⟨fn, defined, found, signature, locals, body⟩ := signed_widening_shape checked
  let functionBody : List Instr :=
    [.localGet 1, .const (.i64 63), .numeric (.bin .i64 .shrS), .localTee 2, .localGet 2,
      .localGet 1, .localGet 0, .call 36]
  let before := frame state state.frame.locals (.call 170 :: rest) (.i64 high :: .i64 low :: saved)
  let entered : VM.State GuestLedger.State := {state with
    frame := {result := some .i64, locals := #[.i64 low, .i64 high, .i64 0], code := functionBody}
    callers := {state.frame with code := rest, stack := saved} :: state.callers}
  have enters : step before = .next entered := by
    have call := VM.call_defined_step artifact.core guestHost limits before rest 170 _ fn defined found signature
    simpa [step, before, entered, LendingSupply.ReceiptSubtraction.frame, locals, body, functionBody,
      Nat.not_lt.mpr localCapacity, SorobanLean.Wasm.Value.type, ValType.zero, binType, fromI128, push64, wide] using call
  let widenedLocals : Array Value := #[.i64 low, .i64 high, .i64 (signWord high)]
  let words : List Value := [.i64 low, .i64 high, .i64 (signWord high), .i64 (signWord high)]
  let beforeImport := frame entered widenedLocals [.call 36] words
  have signExtends : VM.Advances step entered beforeImport :=
    LendingController.PauseSymbol.steps_advance (count := 7) rfl
  obtain ⟨isImport, importAt, importedType⟩ := signed_widening_import checked
  have response := linked_widens_parts artifact.core ctx nested state.host state.inst.memory high low exported objectRoom
  let withObjects := {entered with «host» := {state.host with objects}}
  let nearReturn := frame withObjects widenedLocals [] [.i64 wire]
  have invokes : step beforeImport = .next nearReturn := by
    have call := VM.call_import_step artifact.core guestHost limits beforeImport [] 36 _ partsImport isImport importAt importedType
    simpa [step, guestHost, beforeImport, words, nearReturn, withObjects, LendingSupply.ReceiptSubtraction.frame,
      entered, piecesType, SorobanLean.Wasm.Value.type, response] using call
  have returns : step nearReturn = .next
      (frame {state with «host» := {state.host with objects}} state.frame.locals rest (.i64 wire :: saved)) := by
    have ended := VM.end_function_step artifact.core guestHost limits nearReturn rfl
    simpa [step, nearReturn, withObjects, entered, LendingSupply.ReceiptSubtraction.frame,
      SorobanLean.Wasm.Value.type] using ended
  refine ⟨.next enters (signExtends.trans (.next invokes (.next returns .refl))), ?_⟩
  have reads := GuestInt256.read_int256_allocated state.host.objects .signed bits objectRoom
  have objectTag : SorobanLean.Host.Value.rawTag wire = 71 := by
    simp [wire, object, GuestObjects.Object.tag]
  have notSmall : SorobanLean.Host.Value.rawTag wire ≠ 13 := by rw [objectTag]; decide
  unfold GuestInt256.readInt256
  exact (ite_eq_right notSmall) ▸ reads

end LendingVerification.PoolHalfUp

#audit_soroban_theorem LendingVerification.PoolHalfUp.linked_half_up_arithmetic

#audit_soroban_theorem LendingVerification.PoolHalfUp.loaded_pool_widens_signed_i128
