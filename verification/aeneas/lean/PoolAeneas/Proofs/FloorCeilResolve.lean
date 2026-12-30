-- `RatesAeneas.Proofs.FloorCeilResolve` transported to the pool extraction (`transport_theorems`; every copy
-- is re-checked by the kernel against the pool definitions).
import RatesAeneas.Proofs.FloorCeilResolve
import PoolAeneas.Proofs.FloorCeilRoundTrip
import SorobanLeanAeneas.Transport

transport_theorems RatesAeneas.Proofs.FloorCeilResolve with
  rates_soroban_sdk_aeneas_shim.Env => pool_soroban_sdk_aeneas_shim.Env,
  rates_aeneas.constants.production => pool_aeneas.constants,
  rates_aeneas.rates_soroban_sdk_aeneas_shim => pool_aeneas.pool_soroban_sdk_aeneas_shim, rates_aeneas => pool_aeneas,
  RatesAeneas.Proofs => PoolAeneas.Proofs, rates_soroban_sdk_aeneas_shim => pool_soroban_sdk_aeneas_shim
