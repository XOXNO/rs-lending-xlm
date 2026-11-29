import BadDebtGate
import ControllerArtifact

def main (args : List String) : IO Unit := do
  let artifact ← LendingControllerArtifact.load args
  let wasm := artifact.loaded.core
  let checks : List (String × Bool) := [
    ("clean_bad_debt exact body", LendingVerification.BadDebtGate.cleanBodyChecked wasm),
    ("force_socialize_bad_debt exact body",
      LendingVerification.BadDebtGate.forceBodyChecked wasm),
    ("shared socialize_bad_debt exact body",
      LendingVerification.BadDebtGate.socializeBodyChecked wasm)]
  for (name, accepted) in checks do
    unless accepted do
      throw (IO.userError s!"Controller bad-debt release mismatch at {name}")
    IO.println s!"PASS {name}"
