-- `RatesAeneas.Proofs.FloorCeilScaling` transported to the pool extraction (`transport_theorems`; every copy
-- is re-checked by the kernel against the pool definitions).
import RatesAeneas.Proofs.FloorCeilScaling
import PoolAeneas.Proofs.RayFloorCeil
import PoolAeneas.Proofs.Scaling
import SorobanLeanAeneas.Transport

transport_theorems RatesAeneas.Proofs.FloorCeilScaling with
  rates_soroban_sdk_aeneas_shim.Env => pool_aeneas.aeneas_pool_shim.Env,
  rates_aeneas.constants.production => pool_aeneas.constants,
  rates_aeneas.rates_soroban_sdk_aeneas_shim => pool_aeneas.aeneas_pool_shim, rates_aeneas => pool_aeneas,
  RatesAeneas.Proofs => PoolAeneas.Proofs, rates_soroban_sdk_aeneas_shim => aeneas_pool_shim
