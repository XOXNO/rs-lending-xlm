import Audit
import ControllerAeneas
import PoolAeneas

open Aeneas.Std

#guard read_discriminant controller_aeneas.errors.GenericError.AmountMustBePositive = 14#u32
#guard read_discriminant pool_aeneas.errors.GenericError.AmountMustBePositive = 14#u32
#guard read_discriminant controller_aeneas.spoke_usage.UsageSide.Borrow = 1#isize

#assert_standard_axioms LendingAeneas.CoreModels
