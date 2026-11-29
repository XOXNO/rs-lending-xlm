import LendingVerification.Refinement.FunctionRefinement

open SorobanLean.Wasm
open LendingVerification.Refinement
open LendingVerification.Refinement.WasmFunction

def signature : FuncType := { params := #[], result := none }

def function : Function :=
  { typeIndex := 0, locals := #[], body := [.unreachable] }

def wasm : Module :=
  { types := #[signature], functions := #[function] }

def wrongReference : Ref :=
  { index := 1, signature, function }

def host : VM.Host Unit := fun _ _ memory state =>
  { result := .error .unsupportedImport, memory, state }

def machine : VM.State Unit :=
  { frame := { result := none, code := function.body }
    inst := {}
    host := () }

def source : Unit → Unit → EffectResult Unit Trap Unit :=
  fun _ _ => .error .unreachable ()

def spec : FnSpec Unit Unit Trap Unit where
  pre := fun _ _ => True
  success := fun _ _ _ _ => False
  failure := fun _ _ error _ => error = .unreachable
  pre_nonempty := ⟨(), (), trivial⟩

def binding : Binding wrongReference Unit Unit Trap Unit Unit source spec where
  host := fun _ _ => host
  limits := fun _ _ => {}
  entry := fun _ _ state => state = machine
  project := fun _ _ outcome =>
    match outcome with
    | .trapped wasmTrap final => some (.error wasmTrap final.host)
    | .returned _ => none
  entry_total := by
    intro input state _
    exact ⟨machine, rfl⟩
  entry_shape := by
    intro input state entered atEntry
    subst entered
    exact ⟨rfl, rfl⟩

/- Function index one is absent from the exact module. -/
theorem wrong_function_refines : Refines wasm wrongReference source spec binding := by
  constructor
  · exact ⟨by decide, rfl, rfl⟩
  · intro input sourceState entered _ atEntry
    subst entered
    exact ⟨.trapped .unreachable machine, .trapped (.done rfl), rfl⟩
