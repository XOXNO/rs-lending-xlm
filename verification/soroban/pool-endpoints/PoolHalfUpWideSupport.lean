import PoolHalfUpHost

namespace LendingVerification.PoolHalfUp.WideSupport

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

private abbrev Word := BitVec 64

private def mulImport : Import := ⟨"i", "x", 1⟩
private def addImport : Import := ⟨"i", "v", 1⟩
private def divImport : Import := ⟨"i", "y", 1⟩

theorem guest_mul (table : GuestObjects.Table) (memory : Option MemoryState) (left right : Word)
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

theorem guest_add (table : GuestObjects.Table) (memory : Option MemoryState) (left right : Word)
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

theorem guest_div (table : GuestObjects.Table) (memory : Option MemoryState) (left right : Word)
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

theorem int256_survives_push (table : GuestObjects.Table) (object : GuestObjects.Object)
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

theorem encodes_with_room (table : GuestObjects.Table) (result : Math.Word)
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

inductive WideOp where
  | multiply
  | add
  | divide

def WideOp.imported : WideOp → Import
  | .multiply => mulImport
  | .add => addImport
  | .divide => divImport

theorem lift_arithmetic_reply (wasm : Module) (op : WideOp)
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

private def load64 (offset : Nat) : Instr := .memory (.load .i64 8 false 3 offset)
private def store64 (offset : Nat) : Instr := .memory (.store .i64 8 3 offset)
private def load32 (offset : Nat) : Instr := .memory (.load .i32 4 false 2 offset)
private def store32 (offset : Nat) : Instr := .memory (.store .i32 4 2 offset)
private def push32 (value : BitVec 32) : Instr := .const (.i32 value)
private def small (op : Integer.BinOp) : Instr := .numeric (.bin .i32 op)
private def cmp (op : Integer.RelOp) : Instr := .numeric (.rel .i64 op)

def multiplyAndHalve : List Instr :=
  [.localGet 7, push32 0, store32 36, .localGet 7, push32 16, small .add,
   .localGet 1, .localGet 2, .localGet 3, .localGet 4, .localGet 7, push32 36, small .add, .call 191,
   .localGet 6, push64 63, wide .shl, .localGet 5, push64 1, wide .shrU, wide .or, .localSet 10,
   .localGet 6, push64 1, wide .shrU, .localSet 8]

def narrowPath : List Instr :=
  [.localGet 7, load32 36, .brIf 0,
   .localGet 7, load64 24, .localTee 11, .localGet 8, wide .xor, push64 (-1), wide .xor,
   .localGet 11, .localGet 7, load64 16, .localTee 9, .localGet 10, wide .add,
   .localTee 12, .localGet 9, cmp .ltU, .numeric (.extendI32 false),
   .localGet 8, .localGet 11, wide .add, wide .add, .localTee 9, wide .xor, wide .and,
   push64 0, cmp .ltS, .brIf 0,
   .localGet 7, .localGet 12, .localGet 9, .localGet 5, .localGet 6, .call 194,
   .localGet 0, push64 0, store64 8, .localGet 0, push64 1, store64 0,
   .localGet 0, .localGet 7, load64 8, store64 24, .localGet 0, .localGet 7, load64 0, store64 16, .br 1]

end LendingVerification.PoolHalfUp.WideSupport
