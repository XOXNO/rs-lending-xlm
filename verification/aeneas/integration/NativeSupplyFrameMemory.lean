import SorobanLean.Host.BudgetFuel

namespace LendingVerification.NativeSupplyFrameMemory

open SorobanLean.Host

inductive FuelBlockKind where
  | consume | check

structure FuelBlock where
  kind : FuelBlockKind
  delta : UInt64

/-- Eager block charges update the counters. A lazy preflight checks the
same bound without charging until its operation succeeds. -/
def stepFuelBlock (fuel : Budget.VmFuel) (block : FuelBlock) : Except Unit Unit × Budget.VmFuel :=
  let (result, updated) := Budget.consumeWasmiFuel fuel block.delta
  (result, match block.kind with | .consume => updated | .check => fuel)

def runFuelBlocks (fuel : Budget.VmFuel) : List FuelBlock → Except Unit Unit × Budget.VmFuel
  | [] => (.ok (), fuel)
  | block :: later =>
    match stepFuelBlock fuel block with
    | (.ok (), next) => runFuelBlocks next later
    | (.error (), reached) => (.error (), reached)

/-- Reject the first block that exceeds the remaining fuel without
billing any part of that block or attempting a later block. -/
theorem fuel_blocks_first_rejection (initial reached : Budget.VmFuel)
    (before later : List FuelBlock) (denied : FuelBlock)
    (paid : runFuelBlocks initial before = (.ok (), reached))
    (insufficient : reached.total - reached.consumed < denied.delta) :
    runFuelBlocks initial (before ++ denied :: later) = (.error (), reached) := by
  have rejected : stepFuelBlock reached denied = (.error (), reached) := by
    cases denied with
    | mk kind delta =>
      cases kind <;> simp [stepFuelBlock, Budget.consumeWasmiFuel, UInt64.not_le.mpr insufficient]
  induction before generalizing initial with
  | nil =>
    have same : initial = reached := congrArg Prod.snd paid
    simp [runFuelBlocks, same, rejected]
  | cons block rest ih =>
    rcases step : stepFuelBlock initial block with ⟨result, next⟩
    cases result with
    | error err => cases err; simp [runFuelBlocks, step] at paid
    | ok success =>
      cases success
      simp only [List.cons_append, runFuelBlocks, step] at paid ⊢
      exact ih next paid

def remainingMemory (memory : Budget.Dimension) : UInt64 :=
  memory.limit - min memory.limit memory.consumed

def growthBytes (current desired : UInt64) : UInt64 :=
  desired - min desired current

def growthAllowed (bytes desired limit : UInt64) (maximum : Option UInt64) : Bool :=
  decide (bytes ≤ limit) && (maximum.map (fun cap => decide (desired ≤ cap))).getD true

def frameBalance (stack : List UInt64) : UInt64 :=
  stack.headD 0

def attributeMemory (stack : List UInt64) (charge : UInt64) : List UInt64 :=
  match stack with
  | [] => []
  | owner :: rest => Budget.satAdd owner charge :: rest

/-- Hand an allocation billed during VM instantiation to the new frame,
restoring the caller to its balance before the allocation. -/
def reclaimMemory (stack : List UInt64) (mark : UInt64) : UInt64 × List UInt64 :=
  match stack with
  | [] => (0, [])
  | billed :: rest => (billed - min billed mark, mark :: rest)

def popMemory (stack : List UInt64) : Option (UInt64 × List UInt64) :=
  match stack with
  | [] => none
  | balance :: rest => some (balance, rest)

/-- The native resource limiter attributes the resolved normal memory cost
of a successful MemAlloc charge. The input is the growth in bytes. -/
def linearMemoryCost (cost : Budget.Schedule) (bytes : UInt64) : UInt64 :=
  Budget.evaluate (cost.memory (1 : Budget.CostType)) 1 (some bytes)

def billAllocations (cost : Budget.Schedule) (stack : List UInt64)
    (allocations : List UInt64) : List UInt64 :=
  allocations.foldl (fun stack bytes => attributeMemory stack (linearMemoryCost cost bytes)) stack

def enterVm (cost : Budget.Schedule) (stack : List UInt64)
    (allocations : List UInt64) : List UInt64 :=
  let (opening, caller) := reclaimMemory (billAllocations cost stack allocations) (frameBalance stack)
  opening :: caller

private theorem allocation_fold_at_owner (cost : Budget.Schedule) (caller : UInt64)
    (rest : List UInt64) (allocations : List UInt64) :
    billAllocations cost (caller :: rest) allocations =
      allocations.foldl (fun balance bytes => Budget.satAdd balance (linearMemoryCost cost bytes))
        caller :: rest := by
  induction allocations generalizing caller with
  | nil => rfl
  | cons bytes later ih =>
    simpa only [billAllocations, List.foldl_cons, attributeMemory] using
      ih (Budget.satAdd caller (linearMemoryCost cost bytes))

/-- Every allocation is billed exactly once to the top frame. Moving a
child's initial balance preserves the entire caller stack. Even a
saturating allocation cannot decrease the parent's retained balance. -/
theorem enter_vm_moves_initial_balance (cost : Budget.Schedule) (caller : UInt64)
    (rest : List UInt64) (allocations : List UInt64) :
    let billed := allocations.foldl (fun balance bytes =>
      Budget.satAdd balance (linearMemoryCost cost bytes)) caller
    enterVm cost (caller :: rest) allocations =
      (billed - min billed caller) :: caller :: rest := by
  simp only [enterVm, allocation_fold_at_owner, frameBalance, List.headD_cons, reclaimMemory]

/-- On a reached pop, the refund includes the opening allocation and later
growth on that VM. It leaves every caller's outstanding balance in place. -/
theorem pop_vm_refunds_opening_and_growth (cost : Budget.Schedule) (caller : UInt64)
    (rest : List UInt64) (opening growth : List UInt64) :
    let billed := opening.foldl (fun balance bytes =>
      Budget.satAdd balance (linearMemoryCost cost bytes)) caller
    let owned := growth.foldl (fun balance bytes =>
      Budget.satAdd balance (linearMemoryCost cost bytes)) (billed - min billed caller)
    popMemory (billAllocations cost (enterVm cost (caller :: rest) opening) growth) =
      some (owned, caller :: rest) := by
  simp only [enter_vm_moves_initial_balance, allocation_fold_at_owner, popMemory]

/-- The successful allocation history of one still-open frame. Allocations
of a callee that has already popped are excluded from its caller's history. -/
structure VmAllocations where
  openingAllocations : List UInt64
  laterAllocations : List UInt64

/-- Reconstruct the open VM balances from the outermost to the innermost
successful frame pushes. The result is in unwind order. The root Host
frame keeps its balance separately and does not settle VM fuel. -/
def reachedVmBalances (cost : Budget.Schedule) (rootBalance : UInt64) (vms : List VmAllocations) :
    List UInt64 :=
  let stack := vms.foldl (fun stack vm =>
    billAllocations cost (enterVm cost stack vm.openingAllocations) vm.laterAllocations) [rootBalance]
  stack.take vms.length

theorem reached_vm_balances_length (cost : Budget.Schedule) (rootBalance : UInt64)
    (vms : List VmAllocations) :
    (reachedVmBalances cost rootBalance vms).length = vms.length := by
  have size (caller : UInt64) (rest : List UInt64) (frames : List VmAllocations) :
      (frames.foldl (fun stack vm =>
        billAllocations cost (enterVm cost stack vm.openingAllocations) vm.laterAllocations)
        (caller :: rest)).length = frames.length + (caller :: rest).length := by
    induction frames generalizing caller rest with
    | nil => simp
    | cons vm frames ih =>
      simp only [List.foldl_cons, enter_vm_moves_initial_balance, allocation_fold_at_owner,
        List.length_cons]
      rw [ih]
      simp only [List.length_cons]
      omega
  simp [reachedVmBalances, size]

end LendingVerification.NativeSupplyFrameMemory
