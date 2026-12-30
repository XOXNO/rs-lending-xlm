-- `RatesAeneas.Proofs.FloorCeilRescale` transported to the controller extraction (`transport_theorems`;
-- every copy is re-checked by the kernel against the controller definitions).
import RatesAeneas.Proofs.FloorCeilRescale
import ControllerAeneas.Proofs.FloorCeilCore
import SorobanLeanAeneas.Transport

transport_theorems RatesAeneas.Proofs.FloorCeilRescale with
  rates_soroban_sdk_aeneas_shim.Env => controller_soroban_sdk_aeneas_shim.Env,
  rates_aeneas.rates_soroban_sdk_aeneas_shim => controller_aeneas.controller_soroban_sdk_aeneas_shim,
  rates_aeneas => controller_aeneas, RatesAeneas.Proofs => ControllerAeneas.Proofs,
  rates_soroban_sdk_aeneas_shim => controller_soroban_sdk_aeneas_shim
