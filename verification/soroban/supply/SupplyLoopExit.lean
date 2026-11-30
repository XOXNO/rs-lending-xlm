import ReceiptSubtraction

namespace LendingSupply.SupplyLoopExit

open SorobanLean.Wasm

def exitGuard : List Instr :=
  [.localGet 5, .memory (.load .i32 4 false 2 16), .const (.i32 1),
    .numeric (.bin .i32 .and), .numeric (.eqz .i32), .brIf 0]

def saveAccumulator : List Instr :=
  [.localGet 5, .localGet 12, .memory (.store .i64 8 3 64),
    .const (.i32 0), .localSet 6, .const (.i64 2), .localSet 1]

def selectAccumulator : List Instr :=
  [.localGet 1, .localSet 3, .localGet 6, .const (.i32 1), .numeric (.bin .i32 .and),
    .localGet 12, .localSet 1, .const (.i32 1), .localSet 6, .numeric (.eqz .i32), .brIf 0]

private def after (state : VM.State σ) (locals : Array Value) (labels : List VM.Label)
    (code : List Instr) (stack : List Value := []) : VM.State σ :=
  { state with frame := { state.frame with locals, labels, code, stack } }

private theorem read_local (wasm : Module) (host : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (locals : Array Value) (labels : List VM.Label) (rest : List Instr)
    (stack : List Value) (idx : Nat) (value : Value) (found : locals[idx]? = some value) :
    VM.step wasm host limits (after state locals labels (.localGet idx :: rest) stack) =
      .next (after state locals labels rest (value :: stack)) := by
  simpa [after, found] using VM.local_get_step wasm host limits
    (after state locals labels [] stack) rest idx

private theorem write_local (wasm : Module) (host : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (locals : Array Value) (labels : List VM.Label) (rest : List Instr)
    (stack : List Value) (idx : Nat) (value old : Value) (found : locals[idx]? = some old)
    (typed : old.type = value.type) :
    VM.step wasm host limits (after state locals labels (.localSet idx :: rest) (value :: stack)) =
      .next (after state (locals.setIfInBounds idx value) labels rest stack) := by
  simpa [after, found, typed] using VM.local_write_step wasm host limits
    (after state locals labels [] (value :: stack)) rest idx false

private theorem selected_iteration
    (wasm : Module) (host : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (locals : Array Value) (labels : List VM.Label)
    (slot : BitVec 64) (flag : BitVec 32) (wire old : BitVec 64)
    (selected : locals[1]? = some (.i64 slot))
    (output : locals[3]? = some (.i64 old))
    (control : locals[6]? = some (.i32 flag))
    (accumulated : locals[12]? = some (.i64 wire)) :
    VM.Advances (VM.step wasm host limits)
      (after state locals labels selectAccumulator)
      (after state
        (((locals.setIfInBounds 3 (.i64 slot)).setIfInBounds 1 (.i64 wire)).setIfInBounds 6 (.i32 1))
        labels [.brIf 0] [.i32 (Integer.evalEqz (flag &&& 1))]) := by
  let read := read_local wasm host limits state
  let write := write_local wasm host limits state
  have u6 : (locals.setIfInBounds 3 (.i64 slot))[6]? = some (.i32 flag) := by simpa using control
  have u12 : (locals.setIfInBounds 3 (.i64 slot))[12]? = some (.i64 wire) := by simpa using accumulated
  have u1 : (locals.setIfInBounds 3 (.i64 slot))[1]? = some (.i64 slot) := by simpa using selected
  have v6 : ((locals.setIfInBounds 3 (.i64 slot)).setIfInBounds 1 (.i64 wire))[6]? = some (.i32 flag) :=
    by simpa using u6
  exact .next (read _ _ _ _ _ _ selected) (.next (write _ _ _ _ _ _ _ output rfl)
    (.next (read _ _ _ _ _ _ u6) (.next rfl (.next rfl (.next (read _ _ _ _ _ _ u12)
    (.next (write _ _ _ _ _ _ _ u1 rfl) (.next rfl (.next (write _ _ _ _ _ _ _ v6 rfl)
    (.next rfl .refl)))))))))

@[irreducible] def dispatchLocals (locals : Array Value) (wire : BitVec 64) : Array Value :=
  let initial := (locals.setIfInBounds 6 (.i32 0)).setIfInBounds 1 (.i64 2)
  let first := ((initial.setIfInBounds 3 (.i64 2)).setIfInBounds 1 (.i64 wire)).setIfInBounds 6 (.i32 1)
  ((first.setIfInBounds 3 (.i64 wire)).setIfInBounds 1 (.i64 wire)).setIfInBounds 6 (.i32 1)

theorem dispatch_preserves_local (locals : Array Value) (wire : BitVec 64) (idx : Nat)
    (one : 1 ≠ idx) (three : 3 ≠ idx) (six : 6 ≠ idx) :
    (dispatchLocals locals wire)[idx]? = locals[idx]? := by
  simp [dispatchLocals, one, three, six]

theorem dispatch_reads_accumulator (locals : Array Value) (wire : BitVec 64)
    (valid : 3 < locals.size) :
    (dispatchLocals locals wire)[3]? = some (.i64 wire) := by
  simp only [dispatchLocals, Array.getElem?_setIfInBounds_ne (by decide : 6 ≠ 3),
    Array.getElem?_setIfInBounds_ne (by decide : 1 ≠ 3)]
  apply Array.getElem?_setIfInBounds_self_of_lt
  simpa using valid

set_option maxHeartbeats 600000 in
private theorem run_selector
    (wasm : Module) (host : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (rest : List Instr)
    (wire old1 old3 : BitVec 64) (old6 : BitVec 32)
    (slot : state.frame.locals[1]? = some (.i64 old1))
    (target : state.frame.locals[3]? = some (.i64 old3))
    (control : state.frame.locals[6]? = some (.i32 old6))
    (accumulated : state.frame.locals[12]? = some (.i64 wire)) :
    VM.Advances (VM.step wasm host limits)
      (after state state.frame.locals state.frame.labels
        (.const (.i32 0) :: .localSet 6 :: .const (.i64 2) :: .localSet 1 ::
          .loop none selectAccumulator :: rest))
      (after state (dispatchLocals state.frame.locals wire) state.frame.labels rest) := by
  let original := state.frame.locals
  let label : VM.Label := ⟨.loop selectAccumulator, none, [], rest⟩
  let labels := label :: state.frame.labels
  let cleared := original.setIfInBounds 6 (.i32 0)
  let initial := cleared.setIfInBounds 1 (.i64 2)
  let first := (((initial.setIfInBounds 3 (.i64 2)).setIfInBounds 1 (.i64 wire)).setIfInBounds 6 (.i32 1))
  let final := (((first.setIfInBounds 3 (.i64 wire)).setIfInBounds 1 (.i64 wire)).setIfInBounds 6 (.i32 1))
  let step := VM.step wasm host limits
  have valid1 := (Array.getElem?_eq_some_iff.mp slot).1
  have valid3 := (Array.getElem?_eq_some_iff.mp target).1
  have valid6 := (Array.getElem?_eq_some_iff.mp control).1
  have start1 : initial[1]? = some (.i64 2) := by
    apply Array.getElem?_setIfInBounds_self_of_lt
    simpa [cleared] using valid1
  have start3 : initial[3]? = some (.i64 old3) := by simpa [initial, cleared, original] using target
  have start6 : initial[6]? = some (.i32 0) := by
    simp only [initial, Array.getElem?_setIfInBounds_ne (by decide : 1 ≠ 6), cleared]
    exact Array.getElem?_setIfInBounds_self_of_lt valid6
  have start12 : initial[12]? = some (.i64 wire) := by simpa [initial, cleared, original] using accumulated
  have next1 : first[1]? = some (.i64 wire) := by
    simp only [first, Array.getElem?_setIfInBounds_ne (by decide : 6 ≠ 1)]
    apply Array.getElem?_setIfInBounds_self_of_lt
    simpa [initial, cleared] using valid1
  have next3 : first[3]? = some (.i64 2) := by
    simp only [first, Array.getElem?_setIfInBounds_ne (by decide : 6 ≠ 3),
      Array.getElem?_setIfInBounds_ne (by decide : 1 ≠ 3)]
    apply Array.getElem?_setIfInBounds_self_of_lt
    simpa [initial, cleared] using valid3
  have next6 : first[6]? = some (.i32 1) := by
    apply Array.getElem?_setIfInBounds_self_of_lt
    simpa [initial, cleared] using valid6
  have next12 : first[12]? = some (.i64 wire) := by simpa [first] using start12
  have wentBack : step (after state first labels [.brIf 0] [.i32 1]) =
      .next (after state first labels selectAccumulator) := rfl
  have finished : step (after state final labels [.brIf 0] [.i32 0]) =
      .next (after state final labels []) := by
    simpa only [step, after, ite_true] using
      VM.branch_if_step wasm host limits (after state final labels [] [.i32 0]) 0 []
  have left : step (after state final labels []) =
      .next (after state final state.frame.labels rest) := by
    simpa only [step, after, label, Option.toList_none, List.nil_append, ite_true] using
      VM.end_label_step wasm host limits (after state final labels []) label state.frame.labels rfl
  have clearedSlot : cleared[1]? = some (.i64 old1) := by simpa [cleared, original] using slot
  have setSlot := write_local wasm host limits state cleared state.frame.labels
    (.loop none selectAccumulator :: rest) [] 1 (.i64 2) (.i64 old1) clearedSlot rfl
  let initTail : List Instr := .localSet 6 :: .const (.i64 2) :: .localSet 1 :: .loop none selectAccumulator :: rest
  have pushZero : step (after state original state.frame.labels (.const (.i32 0) :: initTail)) =
      .next (after state original state.frame.labels initTail [.i32 0]) := rfl
  have clear := write_local wasm host limits state original state.frame.labels
    (.const (.i64 2) :: .localSet 1 :: .loop none selectAccumulator :: rest) []
    6 (.i32 0) (.i32 old6) control rfl
  have pushTwo : step (after state cleared state.frame.labels
      (.const (.i64 2) :: .localSet 1 :: .loop none selectAccumulator :: rest)) =
      .next (after state cleared state.frame.labels (.localSet 1 :: .loop none selectAccumulator :: rest)
        [.i64 2]) := rfl
  have enter : step (after state initial state.frame.labels (.loop none selectAccumulator :: rest)) =
      .next (after state initial labels selectAccumulator) := rfl
  have firstPass := selected_iteration wasm host limits state initial labels 2 0 wire old3
    start1 start3 start6 start12
  have secondPass := selected_iteration wasm host limits state first labels wire 1 wire 2
    next1 next3 next6 next12
  unfold dispatchLocals
  exact .next pushZero (.next clear (.next pushTwo (.next setSlot (.next enter
    (firstPass.trans (.next wentBack (secondPass.trans (.next finished (.next left .refl)))))))))

/-- From the exhausted iterator's status word through the loop exit, the
    Controller keeps the vector in local 12 and places the same wire in local 3. -/
theorem advances_to_dispatch
    (wasm : Module) (host : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState)
    (bodyTail depositBody rest : List Instr) (base status : BitVec 32) (wire old1 old3 : BitVec 64)
    (old6 : BitVec 32) (written : Memory.LinearMemory)
    (scratch : state.frame.locals[5]? = some (.i32 base))
    (slot : state.frame.locals[1]? = some (.i64 old1))
    (target : state.frame.locals[3]? = some (.i64 old3))
    (control : state.frame.locals[6]? = some (.i32 old6))
    (accumulated : state.frame.locals[12]? = some (.i64 wire))
    (visible : state.inst.memory = some memory)
    (statusWord : Memory.loadU 32 4 memory.bytes base 16 = .ok status)
    (exhausted : status &&& 1 = 0)
    (saved : Memory.store memory.bytes base 64 8 wire = .ok written) :
    let post := saveAccumulator ++ .loop none selectAccumulator :: rest
    let labels := (⟨.block, none, [], []⟩ : VM.Label) ::
      ⟨.loop depositBody, none, [], post⟩ :: state.frame.labels
    VM.Advances (VM.step wasm host limits)
      (after state state.frame.locals labels (exitGuard ++ bodyTail))
      (after {state with inst := {state.inst with memory := some {memory with bytes := written}}}
        (dispatchLocals state.frame.locals wire) state.frame.labels rest) := by
  intro post labels
  let locals := state.frame.locals
  let atLoopEnd := after state locals (labels.drop 1) []
  let step := VM.step wasm host limits
  let guardTail := [.const (.i32 1), .numeric (.bin .i32 .and), .numeric (.eqz .i32), .brIf 0] ++ bodyTail
  have gotBase := read_local wasm host limits state locals labels
    (.memory (.load .i32 4 false 2 16) :: guardTail) [] 5 (.i32 base) scratch
  have readStatus : step (after state locals labels
      (.memory (.load .i32 4 false 2 16) :: guardTail) [.i32 base]) =
      .next (after state locals labels guardTail [.i32 status]) := by
    exact ReceiptSubtraction.step_load_i32 wasm host limits (after state locals labels []) memory
      base 16 4 2 status [] guardTail (by decide) visible statusWord
  have masked : step (after state locals labels
      (.numeric (.bin .i32 .and) :: .numeric (.eqz .i32) :: .brIf 0 :: bodyTail)
      [.i32 1, .i32 status]) =
      .next (after state locals labels (.numeric (.eqz .i32) :: .brIf 0 :: bodyTail) [.i32 0]) := by
    change (.next (after state locals labels (.numeric (.eqz .i32) :: .brIf 0 :: bodyTail)
      [.i32 (status &&& 1)]) : VM.Step σ) = _
    rw [exhausted]
  have exited : step (after state locals labels (.brIf 0 :: bodyTail) [.i32 1]) =
      .next atLoopEnd := rfl
  have done : step atLoopEnd = .next (after state locals state.frame.labels post) := rfl
  let selector := [.const (.i32 0), .localSet 6, .const (.i64 2), .localSet 1,
    .loop none selectAccumulator] ++ rest
  let op := MemoryOp.store .i64 8 3 64
  have savedBase : step (after state locals state.frame.labels post) =
      .next (after state locals state.frame.labels (.localGet 12 :: .memory op :: selector) [.i32 base]) :=
    read_local wasm host limits state locals state.frame.labels _ [] 5 (.i32 base) scratch
  have savedWire := read_local wasm host limits state locals state.frame.labels
    (.memory op :: selector) [.i32 base] 12 (.i64 wire) accumulated
  let stored := {state with inst := {state.inst with memory := some {memory with bytes := written}}}
  have wrote : step (after state locals state.frame.labels (.memory op :: selector)
      [.i64 wire, .i32 base]) = .next (after stored locals state.frame.labels selector) :=
    ReceiptSubtraction.step_store_i64 wasm host limits (after state locals state.frame.labels [])
      memory base 64 wire written selector visible saved
  exact .next gotBase (.next readStatus (.next rfl (.next masked (.next rfl (.next exited
    (.next done (.next savedBase (.next savedWire (.next wrote
      (run_selector wasm host limits stored rest wire old1 old3 old6 slot target control accumulated))))))))))

end LendingSupply.SupplyLoopExit
