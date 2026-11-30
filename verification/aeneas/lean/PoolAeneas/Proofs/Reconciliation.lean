import FixedPoint.Spec

namespace PoolAeneas.Reconciliation

/-- One account's shares for a single market, with the spoke that owns the
    usage associated with the position. -/
structure Position where
  spoke : Nat
  supply : Int
  debt : Int

structure Market where
  supplied : Int
  revenue : Int
  borrowed : Int

def accountSupply (positions : List Position) : Int := (positions.map Position.supply).sum
def accountDebt (positions : List Position) : Int := (positions.map Position.debt).sum

def forSpoke (positions : List Position) (spoke : Nat) : List Position :=
  positions.filter (fun position => position.spoke == spoke)

def Reconciles (positions : List Position) (market : Market)
    (spokeSupply spokeDebt : Nat → Int) : Prop :=
  accountSupply positions = market.supplied - market.revenue ∧
  accountDebt positions = market.borrowed ∧
  ∀ spoke, accountSupply (forSpoke positions spoke) = spokeSupply spoke ∧
    accountDebt (forSpoke positions spoke) = spokeDebt spoke

theorem empty_market_reconciles :
    Reconciles [] ⟨0, 0, 0⟩ (fun _ => 0) (fun _ => 0) := by
  simp [Reconciles, accountSupply, accountDebt, forSpoke]

private theorem reconciles_permutation {left right : List Position} {market : Market}
    {supply debt : Nat → Int} (permuted : left.Perm right)
    (agreed : Reconciles left market supply debt) : Reconciles right market supply debt := by
  obtain ⟨supplyBefore, debtBefore, spokeBefore⟩ := agreed
  refine ⟨?_, ?_, ?_⟩
  · exact (permuted.map Position.supply).sum_eq.symm.trans supplyBefore
  · exact (permuted.map Position.debt).sum_eq.symm.trans debtBefore
  · intro spoke
    obtain ⟨oldSupply, oldDebt⟩ := spokeBefore spoke
    have localPerm := permuted.filter (fun position => position.spoke == spoke)
    exact ⟨(localPerm.map Position.supply).sum_eq.symm.trans oldSupply,
      (localPerm.map Position.debt).sum_eq.symm.trans oldDebt⟩

/-- Any batch whose net Pool and spoke deltas match the replaced Controller
    rows preserves reconciliation. The outside rows stay identical, so their
    contribution cancels for every spoke and the market as a whole. -/
theorem replacement_preserves_reconciliation
    (before after : Market) (prior next kept removed inserted : List Position)
    (oldSupply oldDebt newSupply newDebt : Nat → Int)
    (priorBook : prior.Perm (kept ++ removed)) (nextBook : next.Perm (kept ++ inserted))
    (agreed : Reconciles prior before oldSupply oldDebt)
    (poolSupply : after.supplied - after.revenue - (before.supplied - before.revenue) =
      accountSupply inserted - accountSupply removed)
    (poolDebt : after.borrowed - before.borrowed = accountDebt inserted - accountDebt removed)
    (spokeSupply : ∀ spoke, newSupply spoke - oldSupply spoke =
      accountSupply (forSpoke inserted spoke) - accountSupply (forSpoke removed spoke))
    (spokeDebt : ∀ spoke, newDebt spoke - oldDebt spoke =
      accountDebt (forSpoke inserted spoke) - accountDebt (forSpoke removed spoke)) :
    Reconciles next after newSupply newDebt := by
  obtain ⟨supplyBefore, debtBefore, spokeBefore⟩ := reconciles_permutation priorBook agreed
  apply reconciles_permutation nextBook.symm
  refine ⟨?_, ?_, ?_⟩
  · simp only [accountSupply, List.map_append, List.sum_append] at supplyBefore poolSupply ⊢
    omega
  · simp only [accountDebt, List.map_append, List.sum_append] at debtBefore poolDebt ⊢
    omega
  · intro spoke
    obtain ⟨supplyAtSpoke, debtAtSpoke⟩ := spokeBefore spoke
    have supplyDelta := spokeSupply spoke
    have debtDelta := spokeDebt spoke
    constructor
    · simp only [forSpoke, accountSupply, List.filter_append, List.map_append, List.sum_append]
        at supplyAtSpoke supplyDelta ⊢
      omega
    · simp only [forSpoke, accountDebt, List.filter_append, List.map_append, List.sum_append]
        at debtAtSpoke debtDelta ⊢
      omega

end PoolAeneas.Reconciliation
