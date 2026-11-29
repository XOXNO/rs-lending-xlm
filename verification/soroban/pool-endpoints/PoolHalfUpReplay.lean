import PoolHalfUpHost

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingVerification.PoolHalfUp

private def checkResult (pool : Module) (inst : VM.Instance) (label : String)
    (x y : Int) (expected : Option Int) (expectedObjects : Nat) : IO Unit := do
  let storage : GuestLedger.StorageContext := ⟨0, fun _ => none, 0, 0⟩
  let ctx : GuestLedger.Context := { storage, source := 0 }
  let initial := GuestLedger.prepare ctx (fun _ => none) ⟨"supply", [], []⟩
  let .ok (_, initialized) := initial | throw (IO.userError "failed to start linked Host")
  let nested : LinkedLedger.Nested := fun _ state => (.error .unsupportedImport, state)
  let dest : BitVec 32 := 256
  let count := BitVec.ofInt 128 x
  let index := BitVec.ofInt 128 y
  let state : VM.State GuestLedger.State := {
    inst
    «host» := initialized
    frame := {
      result := none
      code := [.call 93]
      stack := [.i64 (index.extractLsb' 64 64), .i64 (index.extractLsb' 0 64),
        .i64 (count.extractLsb' 64 64), .i64 (count.extractLsb' 0 64), .i32 dest]
    }
  }
  let (result, final) := VM.run pool (LinkedLedger.contractFrameHost 28 pool ctx nested) {} 25000 state
  let .ok none := result |
    throw (IO.userError s!"{label} valuation trapped with {repr result}")
  let some memory := final.inst.memory | throw (IO.userError "valuation memory missing")
  let .ok valid := Memory.loadU 32 4 memory.bytes dest 0 | throw (IO.userError "option read failed")
  unless valid = (if expected.isSome then 1 else 0) do
    throw (IO.userError s!"{label} valuation option tag differs")
  if let some amount := expected then
    let .ok low := Memory.loadU 64 8 memory.bytes dest 16 | throw (IO.userError "low limb read failed")
    let .ok high := Memory.loadU 64 8 memory.bytes dest 24 | throw (IO.userError "high limb read failed")
    unless (high ++ low).toInt = amount do
      throw (IO.userError s!"{label} valuation differs")
  unless final.host.objects.size = expectedObjects && final.inst.globals == inst.globals do
    throw (IO.userError s!"{label} valuation changed unexpected execution state")

/-- Replay the internal option adapter against the exact Pool instructions and linked Host. -/
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected pinned Pool Wasm path")
  let .ok pool := Contract.load (← IO.FS.readBinFile path) 28
    | throw (IO.userError "invalid Pool Wasm")
  unless valuationChecked pool.core && executionChecked pool.core do
    throw (IO.userError "Pool half-up instruction and import checker failed")
  let .ok inst := VM.instantiate pool.core | throw (IO.userError "failed to instantiate Pool")
  checkResult pool.core inst "narrow tie" 3 (ray / 2) (some 2) 0
  checkResult pool.core inst "wide exact" ray ray (some ray) 7
  checkResult pool.core inst "wide overflow" (2^127 - 1) (2 * ray) none 7
  checkResult pool.core inst "negative input" (-1) ray none 0
  IO.println "Replayed pinned Pool f93 and f181 with narrow tie, wide exact, wide overflow, and invalid signed input."
