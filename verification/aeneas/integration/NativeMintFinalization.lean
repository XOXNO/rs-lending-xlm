import SorobanLean.Host.BudgetDispatch

namespace LendingVerification.NativeMintFinalization

open SorobanLean.Host

abbrev Charge := Budget.CostType × Option UInt64

private def copy (bytes : UInt64) : Charge := (2, some bytes)

private def bulk (header itemSize count : UInt64) : List Charge :=
  let bytes := Budget.satMul itemSize count
  [copy header, (1, some bytes), copy bytes]

private def visit : Charge := (5, none)

/-- Protocol 28 externalization of the Position NFT mint. Topics are an
inline symbol and an address. The data map contains one inline symbol
and one inline u32. The contract ID is a 32-byte object. -/
def mintCharges : List Charge :=
  -- Collect Result<ScVal, HostError> for the two topics.
  [visit] ++ bulk (24 + 16) (96 + 16) 2 ++ [visit, copy 48] ++
  -- Convert the one-entry data map, including the map scan.
  [visit] ++ bulk 24 192 1 ++ [copy 24] ++
  -- Copy the contract ID and push the HostEvent with its status.
  [visit, copy 32] ++ bulk 24 168 1

def total (model : Budget.CostType → Budget.CostModel) (charges : List Charge) : Nat :=
  (charges.map fun (kind, input) => (Budget.evaluate (model kind) 1 input).toNat).sum

def runCharges (cost : Budget.Schedule) (start : Budget.State) : List Charge → Except Budget.Error Budget.State
  | [] => .ok start
  | (kind, input) :: rest =>
    let (result, reached) := Budget.charge start
      (Budget.evaluate (cost.cpu kind) 1 input) (Budget.evaluate (cost.memory kind) 1 input)
    match result with
    | .error error => .error error
    | .ok () => runCharges cost reached rest

private theorem charge_consumed_exact (dim : Budget.Dimension) (amount : UInt64)
    (fits : dim.consumed.toNat + amount.toNat ≤ dim.limit.toNat) :
    (dim.charge amount).consumed.toNat = dim.consumed.toNat + amount.toNat := by
  rw [(Budget.dimension_charge_spec dim amount).2.1]
  apply Nat.min_eq_left
  have limit := dim.limit.toNat_lt
  unfold Budget.maxU64
  omega

theorem normal_charges_fit (cost : Budget.Schedule) (charges : List Charge) (start : Budget.State)
    (cpuFits : start.cpu.consumed.toNat + total cost.cpu charges ≤ start.cpu.limit.toNat)
    (memoryFits : start.memory.consumed.toNat + total cost.memory charges ≤ start.memory.limit.toNat) :
    ∃ after, runCharges cost start charges = .ok after ∧
      after.cpu.consumed.toNat = start.cpu.consumed.toNat + total cost.cpu charges ∧
      after.memory.consumed.toNat = start.memory.consumed.toNat + total cost.memory charges := by
  induction charges generalizing start with
  | nil => exact ⟨start, rfl, by simp [total], by simp [total]⟩
  | cons charge charges ih =>
    obtain ⟨kind, input⟩ := charge
    let cpu := Budget.evaluate (cost.cpu kind) 1 input
    let memory := Budget.evaluate (cost.memory kind) 1 input
    change start.cpu.consumed.toNat + (cpu.toNat + total cost.cpu charges) ≤ _ at cpuFits
    change start.memory.consumed.toNat + (memory.toNat + total cost.memory charges) ≤ _ at memoryFits
    have cpuUsed := charge_consumed_exact start.cpu cpu (by omega)
    have memoryUsed := charge_consumed_exact start.memory memory (by omega)
    have cpuAccepted : ¬start.cpu.limit < (start.cpu.charge cpu).consumed := by
      rw [UInt64.lt_iff_toNat_lt, cpuUsed]
      omega
    have memoryAccepted : ¬(start.memory.charge memory).limit < (start.memory.charge memory).consumed := by
      change ¬ start.memory.limit < (start.memory.charge memory).consumed
      rw [UInt64.lt_iff_toNat_lt, memoryUsed]
      omega
    let reached : Budget.State := ⟨start.cpu.charge cpu, start.memory.charge memory⟩
    obtain ⟨after, completed, cpuTotal, memoryTotal⟩ :=
      ih reached
        (by change (start.cpu.charge cpu).consumed.toNat + _ ≤ start.cpu.limit.toNat
            rw [cpuUsed]; omega)
        (by change (start.memory.charge memory).consumed.toNat + _ ≤ start.memory.limit.toNat
            rw [memoryUsed]; omega)
    refine ⟨after, ?_, ?_, ?_⟩
    · have safe : ¬ start.memory.limit < (start.memory.charge memory).consumed := memoryAccepted
      rw [runCharges, Budget.charge_cpu_within_limit _ _ _ cpuAccepted, ite_eq_right safe]
      exact completed
    · change after.cpu.consumed.toNat = start.cpu.consumed.toNat + (cpu.toNat + total cost.cpu charges)
      rw [cpuTotal, show reached.cpu.consumed.toNat = _ from cpuUsed, Nat.add_assoc]
    · change after.memory.consumed.toNat = start.memory.consumed.toNat + (memory.toNat + total cost.memory charges)
      rw [memoryTotal, show reached.memory.consumed.toNat = _ from memoryUsed, Nat.add_assoc]

end LendingVerification.NativeMintFinalization
