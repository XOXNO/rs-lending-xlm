import BorrowPublicRecipientExecution
import ControllerArtifact

open SorobanLean.Wasm

private def mutateReturns : Nat → List Instr → List Instr
  | 0, code => code
  | _ + 1, [] => []
  | fuel + 1, .ite kind thenBody elseBody :: rest =>
    .ite kind (mutateReturns fuel thenBody) (mutateReturns fuel elseBody) :: mutateReturns fuel rest
  | fuel + 1, .ret :: rest => .unreachable :: mutateReturns fuel rest
  | fuel + 1, op :: rest => op :: mutateReturns fuel rest

private def check (args : List String) : IO Unit := do
  let artifact ← LendingControllerArtifact.load args
  let controller := artifact.loaded.core
  unless LendingBorrow.PublicRecipient.checked controller do
    throw (IO.userError "pinned Controller f359 decoder did not match")
  unless LendingBorrow.PublicRecipientExecution.checked controller do
    throw (IO.userError "pinned Controller f358/f359 recipient pipeline did not match")
  let fnIndex := 359 - controller.imports.size
  let some fn := controller.functions[fnIndex]?
    | throw (IO.userError "missing Controller f359")
  let changed := {fn with body := mutateReturns 256 fn.body}
  let corrupted := {controller with functions := controller.functions.setIfInBounds fnIndex changed}
  if LendingBorrow.PublicRecipient.checked corrupted ||
      LendingBorrow.PublicRecipientExecution.checked corrupted then
    throw (IO.userError "altered nested f359 return accepted")
  IO.println "PASS pinned Controller f359 decoder and f358/f359 pipeline"
  IO.println "PASS changed nested f359 return rejected by both checkers"

private def checkFromEnv : IO Unit := do
  let some controller ← IO.getEnv "LENDING_BORROW_CONTROLLER_WASM"
    | throw (IO.userError "LENDING_BORROW_CONTROLLER_WASM is required")
  check [controller]

#eval checkFromEnv
