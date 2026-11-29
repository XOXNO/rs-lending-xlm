import SorobanLean.ProofAudit

open Lean Elab Command

namespace LendingVerification

open SorobanLean.Host

/-- A property of any validated linked registry containing the exact ordered
release artifacts. The runner also constructs such a registry from the pins. -/
def ForExactRegistry (bytes : List ByteArray) (protocol : UInt32)
    (property : LinkedLedger.Registry protocol → Prop) : Prop :=
  ∀ registry, registry.map LinkedLedger.Artifact.bytes = bytes → property registry

private def matchesArtifactConstants (artifacts : Expr) : List Name → Bool
  | [] => artifacts.isAppOfArity ``List.nil 1
  | name :: rest =>
    match artifacts.getAppArgs.toList with
    | [_, head, tail] =>
      artifacts.getAppFn.isConstOf ``List.cons && head.isConstOf name &&
        matchesArtifactConstants tail rest
    | _ => false

/-- Match a closed theorem to the independently reviewed statement definition.
The linked statement must start at the four release artifacts on Protocol 28. -/
elab "#audit_lending_endpoint " proof:ident " from " proofModule:ident
    " against " specification:ident " from " specModule:ident " for "
    controller:ident pool:ident positionNft:ident priceAggregator:ident : command => do
  let env ← getEnv
  let some (.thmInfo theoremInfo) := env.find? proof.getId
    | throwErrorAt proof "expected a kernel-checked theorem"
  let some (.defnInfo specInfo) := env.find? specification.getId
    | throwErrorAt specification "expected a reviewed proposition definition"
  unless (env.getModuleIdxFor? proof.getId).isSome &&
      env.getModuleIdxFor? proof.getId == env.getModuleIdx? proofModule.getId do
    throwErrorAt proof "the theorem must be declared by its reviewed source module"
  unless (env.getModuleIdxFor? specification.getId).isSome &&
      env.getModuleIdxFor? specification.getId == env.getModuleIdx? specModule.getId do
    throwErrorAt specification "the statement must be declared by its reviewed source module"
  unless specInfo.levelParams.isEmpty && specInfo.type == .sort .zero do
    throwErrorAt specification "expected a closed proposition"
  let [artifacts, protocol, _] := specInfo.value.getAppArgs.toList
    | throwErrorAt specification "expected a linked artifact statement"
  let predicate := specInfo.value.getAppFn
  unless predicate.isConstOf ``LinkedArtifact.Satisfies || predicate.isConstOf ``ForExactRegistry do
    throwErrorAt specification "expected a linked artifact statement"
  let expectedArtifacts := [controller.getId, pool.getId, positionNft.getId, priceAggregator.getId]
  unless matchesArtifactConstants artifacts expectedArtifacts do
    throwErrorAt specification "expected the four pinned artifacts in release order"
  let exactProtocol ← liftTermElabM do
    let expected ← Term.elabTerm (← `((28 : UInt32))) (some (mkConst ``UInt32))
    Meta.isDefEq protocol expected
  unless exactProtocol do
    throwErrorAt specification "expected protocol 28"
  let exactType ← liftTermElabM <|
    Meta.isDefEq theoremInfo.type (mkConst specification.getId)
  unless exactType do
    throwErrorAt proof "the theorem type differs from the reviewed endpoint statement"

end LendingVerification
