import Lean
import SorobanLean.Host.LinkedArtifact
import SorobanLean.Wasm.Artifact
import LendingVerification.Refinement.FunctionRefinement
import LendingVerification.Refinement.LinkedEndpoint

open Lean Elab Command

namespace LendingVerification.Refinement.ProofAudit

private def auditTheorem (site : Syntax) : CommandElabM TheoremVal := do
  let env ← getEnv
  let declaration := site.getId
  let some (.thmInfo theoremInfo) := env.find? declaration
    | throwErrorAt site "{declaration} is not a theorem in the imported environment"
  let axioms ← Lean.collectAxioms declaration
  let allowed := [``propext, ``Classical.choice, ``Quot.sound]
  let unexpected := axioms.filter fun axiomName => !allowed.contains axiomName
  unless unexpected.isEmpty do
    throwErrorAt site "{declaration} depends on unsupported axioms {unexpected.toList}"
  return theoremInfo

private def auditReviewedDefinition (site : Syntax) (declaration : Name) :
    CommandElabM Unit := do
  let env ← getEnv
  match env.find? declaration with
  | some (.defnInfo _) => pure ()
  | some (.opaqueInfo _) =>
      throwErrorAt site "{declaration} must be a transparent reviewed definition, not opaque"
  | some _ => throwErrorAt site "{declaration} must be a reviewed definition"
  | none => throwErrorAt site "unknown reviewed definition {declaration}"

elab "#audit_lending_theorem " name:ident : command => do
  let _ ← auditTheorem name

private def auditEffectFnTheorem (site : Syntax) : CommandElabM (Name × Name) := do
  let theoremInfo ← auditTheorem site
  let [_, _, _, _, actualModel, actualSpec] := theoremInfo.type.getAppArgs.toList
    | throwErrorAt site "expected FnSpec.Satisfies theorem"
  unless theoremInfo.type.getAppFn.isConstOf
      ``LendingVerification.Refinement.FnSpec.Satisfies do
    throwErrorAt site "expected FnSpec.Satisfies theorem"
  let some modelName := actualModel.getAppFn.constName?
    | throwErrorAt site "expected a named reviewed effect model"
  let some specName := actualSpec.getAppFn.constName?
    | throwErrorAt site "expected a named reviewed function specification"
  auditReviewedDefinition site modelName
  auditReviewedDefinition site specName
  return (modelName, specName)

elab "#audit_lending_effect_fn_theorem " name:ident " for " model:ident
    " against " spec:ident : command => do
  let (modelName, specName) ← auditEffectFnTheorem name
  unless modelName == model.getId do
    throwErrorAt model "expected theorem model {model.getId}, found {modelName}"
  unless specName == spec.getId do
    throwErrorAt spec "expected theorem specification {spec.getId}, found {specName}"

private def auditArtifact (site : Syntax) : CommandElabM Name := do
  let artifactName := site.getId
  let env ← getEnv
  let some (.defnInfo bytes) := env.find? artifactName
    | throwErrorAt site "{artifactName} is not a definition in the imported environment"
  unless bytes.type.isConstOf ``ByteArray do
    throwErrorAt site "{artifactName} must define a ByteArray"
  return artifactName

private def auditArtifactTheorem (theoremSite artifactSite : Syntax) :
    CommandElabM Expr := do
  let theoremInfo ← auditTheorem theoremSite
  let artifactName ← auditArtifact artifactSite
  let type := theoremInfo.type
  if let [target, _, property] := type.getAppArgs.toList then
    if type.getAppFn.isConstOf ``SorobanLean.Wasm.Artifact.Satisfies &&
        target.isConstOf artifactName then
      return property
  throwErrorAt theoremSite
    "{theoremSite.getId} must prove Artifact.Satisfies for {artifactName}"

private partial def dependsOnAny (env : Environment) (pending : List Name)
    (targets visited : NameSet := {}) : Bool :=
  match pending with
  | [] => false
  | declaration :: rest =>
      if targets.contains declaration then true
      else if visited.contains declaration then dependsOnAny env rest targets visited
      else
        let visited := visited.insert declaration
        match env.find? declaration with
        | none => dependsOnAny env rest targets visited
        | some info =>
            dependsOnAny env (info.getUsedConstantsAsSet.toList ++ rest) targets visited

private def auditBindingIndependence (site : Syntax) (bindingExpr : Expr)
    (bindingName sourceName specName : Name) : CommandElabM Unit := do
  let env ← getEnv
  let roots := bindingExpr.getUsedConstantsAsSet.toList
  if dependsOnAny env roots ({sourceName} : NameSet) then
    throwErrorAt site
      "{bindingName} must be representation-only; it depends on source model {sourceName}"
  if dependsOnAny env roots ({specName} : NameSet) then
    throwErrorAt site
      "{bindingName} must be representation-only; it depends on function specification {specName}"

/-- Audit a representation binding independently of an artifact theorem. This
also follows transitive dependencies, so hiding the source model or
specification behind a helper definition is rejected. -/
elab "#audit_lending_refinement_binding " binding:ident " independent_of "
    source:ident " against " spec:ident : command => do
  let bindingName := binding.getId
  let sourceName := source.getId
  let specName := spec.getId
  auditReviewedDefinition binding bindingName
  auditReviewedDefinition source sourceName
  auditReviewedDefinition spec specName
  auditBindingIndependence binding (.const bindingName []) bindingName sourceName specName

private def auditModelSourceRoots (site : Syntax) (sourceModel : Name)
    (roots : List Syntax) : CommandElabM Unit := do
  let env ← getEnv
  let sources ← roots.mapM fun root => do
    let source := root.getId
    auditReviewedDefinition root source
    return source
  let targets := sources.foldl (fun found source => found.insert source) ({} : NameSet)
  unless dependsOnAny env [sourceModel] targets do
    throwErrorAt site
      "{sourceModel} must semantically depend on at least one reviewed generated source root"

/-- Require the artifact property itself to be exactly
`fun core => RefinesWithoutResource core reference source spec binding`. -/
private def auditFunctionRefinement (site : Syntax) (property : Expr) :
    CommandElabM (Name × Name × Name) := do
  let property ← liftTermElabM <| Meta.whnf property
  let .lam _ _ body _ := property
    | throwErrorAt site
        "{site.getId} artifact property must be a function of the loaded module"
  let [_, _, _, _, _, wasm, _, source, spec, binding] := body.getAppArgs.toList
    | throwErrorAt site
        "{site.getId} must state one strict Wasm function refinement directly"
  unless body.getAppFn.isConstOf
      ``LendingVerification.Refinement.WasmFunction.RefinesWithoutResource do
    throwErrorAt site
      "{site.getId} must state RefinesWithoutResource directly; resource-conditional refinement earns no credit"
  unless wasm == .bvar 0 do
    throwErrorAt site "{site.getId} refinement must execute the exact loaded module"
  let some sourceName := source.getAppFn.constName?
    | throwErrorAt site "{site.getId} must refine a named reviewed source model"
  let some specName := spec.getAppFn.constName?
    | throwErrorAt site "{site.getId} must use a named reviewed function specification"
  let some bindingName := binding.getAppFn.constName?
    | throwErrorAt site "{site.getId} must use a named reviewed refinement binding"
  auditReviewedDefinition site sourceName
  auditReviewedDefinition site specName
  auditReviewedDefinition site bindingName
  auditBindingIndependence site binding bindingName sourceName specName
  return (sourceName, specName, bindingName)

elab "#audit_lending_source_refinement_theorem " name:ident " for " artifact:ident
    " from " "[" roots:ident,* "]" : command => do
  let property ← auditArtifactTheorem name artifact
  let (sourceModel, _, _) ← auditFunctionRefinement name property
  auditModelSourceRoots name sourceModel (roots.getElems.toList.map (·.raw))

/-- Enforce identical model/spec arguments across the semantic theorem and the
exact-artifact strict refinement theorem. -/
elab "#audit_lending_effect_refinement_chain " semantic:ident " with "
    refinement:ident " for " artifact:ident " from " "[" roots:ident,* "]" : command => do
  let (semanticModel, semanticSpec) ← auditEffectFnTheorem semantic
  let property ← auditArtifactTheorem refinement artifact
  let (refinedModel, refinedSpec, _) ← auditFunctionRefinement refinement property
  unless semanticModel == refinedModel do
    throwErrorAt refinement
      "semantic theorem model {semanticModel} does not match refinement model {refinedModel}"
  unless semanticSpec == refinedSpec do
    throwErrorAt refinement
      "semantic theorem specification {semanticSpec} does not match refinement specification {refinedSpec}"
  auditModelSourceRoots refinement refinedModel (roots.getElems.toList.map (·.raw))

private def matchesArtifacts (expr : Expr) : List Name → Bool
  | [] => expr.isAppOfArity ``List.nil 1
  | name :: rest =>
    match expr.getAppArgs.toList with
    | [_, head, tail] =>
      expr.getAppFn.isConstOf ``List.cons && head.isConstOf name &&
        matchesArtifacts tail rest
    | _ => false

private def auditLinkedArtifactTheorem (site : Syntax) (artifacts : List Syntax) :
    CommandElabM Expr := do
  let theoremInfo ← auditTheorem site
  let artifactNames ← artifacts.mapM auditArtifact
  if artifactNames.length < 2 || artifactNames.eraseDups.length != artifactNames.length then
    throwErrorAt site "expected at least two distinct linked artifact definitions"
  let type := theoremInfo.type
  if let [targets, _, property] := type.getAppArgs.toList then
    if type.getAppFn.isConstOf ``SorobanLean.Host.LinkedArtifact.Satisfies &&
        matchesArtifacts targets artifactNames then
      return property
  throwErrorAt site
    "{site.getId} must prove LinkedArtifact.Satisfies for {artifactNames}"

private def auditEndpointSpec (site : Syntax) (property : Expr) : CommandElabM Unit := do
  let property ← liftTermElabM <| Meta.whnf property
  let .lam _ _ body _ := property
    | throwErrorAt site
        "{site.getId} linked property must be a function of the loaded registry"
  let [_, _, _, _, _, registry, _, _, _, request, spec] := body.getAppArgs.toList
    | throwErrorAt site
        "{site.getId} must state one linked endpoint specification directly"
  unless body.getAppFn.isConstOf
      ``LendingVerification.Refinement.LinkedEndpoint.Satisfies do
    throwErrorAt site "{site.getId} must state LinkedEndpoint.Satisfies directly"
  unless registry == .bvar 0 do
    throwErrorAt site "{site.getId} endpoint must execute the exact loaded registry"
  let some requestName := request.getAppFn.constName?
    | throwErrorAt site "{site.getId} must use a named reviewed request constructor"
  let some specName := spec.getAppFn.constName?
    | throwErrorAt site "{site.getId} must use a named reviewed endpoint specification"
  auditReviewedDefinition site requestName
  auditReviewedDefinition site specName

elab "#audit_lending_linked_endpoint_theorem " name:ident " for "
    "[" artifacts:ident,* "]" : command => do
  let property ← auditLinkedArtifactTheorem name
    (artifacts.getElems.toList.map (·.raw))
  auditEndpointSpec name property

end LendingVerification.Refinement.ProofAudit
