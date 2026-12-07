/-
Division-free facts relating floor, half-up and ceiling quotients by a
positive divisor (`FixedPoint.Rounding`), re-exported under `ControllerAeneas.Proofs`.
-/
import FixedPoint.Rounding

namespace ControllerAeneas.Proofs

export FixedPoint.Rounding (isFloor_pos isCeil_pos isFloor_exists isCeil_exists
  IsFloor.le_of IsCeil.ge_of IsHalfUp.le_of IsHalfUp.ge_of IsFloor.nonneg_of)

end ControllerAeneas.Proofs
