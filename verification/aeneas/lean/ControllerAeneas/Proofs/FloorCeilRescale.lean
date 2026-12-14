-- `RatesAeneas.Proofs.FloorCeilRescale` transported to the controller extraction (`transport_theorems`;
-- every copy is re-checked by the kernel against the controller definitions).
import RatesAeneas.Proofs.FloorCeilRescale
import ControllerAeneas.Proofs.FloorCeilCore
import SorobanLeanAeneas.Transport

transport_theorems RatesAeneas.Proofs.FloorCeilRescale with
  rates_aeneas.aeneas_soroban_shim => controller_aeneas.aeneas_controller_shim,
  rates_aeneas => controller_aeneas, RatesAeneas.Proofs => ControllerAeneas.Proofs,
  aeneas_soroban_shim => aeneas_controller_shim
