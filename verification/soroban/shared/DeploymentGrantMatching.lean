import SorobanLean.Host.LinkedArtifact
import SorobanLean.ProofAudit

namespace LendingVerification.DeploymentGrantMatching

open SorobanLean.Host

private def fresh (frame : Auth.Invocation RuntimeVal) (grant : Auth.Tree RuntimeVal) :
    Auth.Tracker RuntimeVal :=
  { root := grant, frames := [⟨frame, none⟩] }

private def consumed (frame : Auth.Invocation RuntimeVal) (grant : Auth.Tree RuntimeVal) :
    Auth.Tracker RuntimeVal :=
  { root := grant, frames := [⟨frame, some []⟩], consumed := [[]] }

private theorem consume_first_root (frame : Auth.Invocation RuntimeVal)
    (before after : List (Auth.Tree RuntimeVal)) (grant : Auth.Tree RuntimeVal)
    (matching : grant.invocation = frame)
    (skipped : ∀ tree ∈ before, tree.invocation ≠ frame) :
    SourceAccountAuth.consumeFirst true .current ((before ++ grant :: after).map (fresh frame)) =
      some (before.map (fresh frame) ++ consumed frame grant :: after.map (fresh frame)) := by
  induction before with
  | nil =>
    simp [SourceAccountAuth.consumeFirst, fresh, consumed, Auth.Tracker.extendMatch,
      Auth.nearestMatched, Auth.select, matching, Auth.Invocation.withArgs]
  | cons first rest ih =>
    have firstSkipped : first.invocation ≠ frame := skipped first (by simp)
    have restSkipped : ∀ tree ∈ rest, tree.invocation ≠ frame :=
      fun tree mem => skipped tree (List.mem_cons_of_mem _ mem)
    have unmatched : (fresh frame first).extendMatch true .current = none := by
      simp [fresh, Auth.Tracker.extendMatch, Auth.nearestMatched, Auth.select,
        Auth.Invocation.withArgs, firstSkipped]
    simp only [List.cons_append, List.map_cons, SourceAccountAuth.consumeFirst,
      unmatched, ih restSkipped, Option.map_some]

/-- At a fresh source-account creation frame, the earliest matching grant
    consumes the root. Every other tracker remains in its original order and
    carries only the unmatched frame. -/
theorem account_creation_consumes_first_matching_root
    (deployer : SourceAccountAuth.Account) (salt : BitVec 256)
    (executable : ContractTtl.Executable) (args : List RuntimeVal)
    (before after : List (Auth.Tree RuntimeVal)) (grant : Auth.Tree RuntimeVal) :
    let request : ContractCreation.Request := ⟨.fromAddress (.account deployer) salt, executable, args⟩
    let frame := CreationAuth.frame request (.account deployer)
    grant.invocation = frame →
    (∀ tree ∈ before, tree.invocation ≠ frame) →
    CreationAuth.authorize (SourceAccountAuth.State.ofGrants deployer (before ++ grant :: after))
      request = .ok {
        source := deployer
        frames := [frame]
        trackers := before.map (fresh frame) ++ consumed frame grant :: after.map (fresh frame)
      } := by
  let request : ContractCreation.Request := ⟨.fromAddress (.account deployer) salt, executable, args⟩
  let frame := CreationAuth.frame request (.account deployer)
  dsimp only
  intro matching skipped
  let state := SourceAccountAuth.State.start deployer frame (before ++ grant :: after)
  have canStart : SourceAccountAuth.allowNewRoot state.trackers = true := by
    simp [state, SourceAccountAuth.State.start, SourceAccountAuth.State.ofGrants,
      SourceAccountAuth.State.pushFrame, SourceAccountAuth.allowNewRoot,
      SourceAccountAuth.blocksNewRoot, Auth.Tracker.push]
  have first : SourceAccountAuth.consumeFirst true .current state.trackers =
      some (before.map (fresh frame) ++ consumed frame grant :: after.map (fresh frame)) := by
    calc
      _ = SourceAccountAuth.consumeFirst true .current
          ((before ++ grant :: after).map (fresh frame)) := by
        simp only [state, SourceAccountAuth.State.start, SourceAccountAuth.State.ofGrants,
          SourceAccountAuth.State.pushFrame, List.map_map]
        rfl
      _ = _ := consume_first_root frame before after grant matching skipped
  change (SourceAccountAuth.authorize state deployer .current).mapError GuestAuth.authTrap = _
  have active : state.frames.isEmpty = false := rfl
  have source : state.source = deployer := rfl
  simp [SourceAccountAuth.authorize, active, source, canStart, first, Except.mapError]
  exact ⟨rfl, rfl, rfl⟩

end LendingVerification.DeploymentGrantMatching

#audit_soroban_theorem LendingVerification.DeploymentGrantMatching.account_creation_consumes_first_matching_root
