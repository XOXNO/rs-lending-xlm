-- `RatesAeneas.Proofs.HalfUp` transported to the pool extraction (`transport_theorems`; every copy
-- is re-checked by the kernel against the pool definitions).
import RatesAeneas.Proofs.HalfUp
import PoolAeneas.Proofs.MulDiv
import FixedPoint.HalfUpSpec
import SorobanLeanAeneas.ResultLemmas
import SorobanLeanAeneas.Transport

transport_theorems RatesAeneas.Proofs.HalfUp with
  rates_aeneas.constants.production => pool_aeneas.constants,
  rates_aeneas.aeneas_soroban_shim => pool_aeneas.aeneas_pool_shim, rates_aeneas => pool_aeneas,
  RatesAeneas.Proofs => PoolAeneas.Proofs, aeneas_soroban_shim => aeneas_pool_shim
