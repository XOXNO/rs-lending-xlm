import ControllerAeneas.Funs
import ControllerAeneas.Proofs.Value
import ControllerAeneas.Proofs.Curve
import ControllerAeneas.Proofs.Shares
import ControllerAeneas.Proofs.Seizure
import ControllerAeneas.Proofs.Sum
import ControllerAeneas.Proofs.Wrappers
import ControllerAeneas.Proofs.Model
import ControllerAeneas.Proofs.Saturating
import ControllerAeneas.Proofs.Scaling
import ControllerAeneas.Proofs.Totals
import ControllerAeneas.Proofs.Repayment
import ControllerAeneas.Proofs.Apply
-- Liquidation estimate (docs/controller-estimate.md)
import ControllerAeneas.Proofs.EstimateAbort

-- Seizure loop and post-liquidation health factor (docs/controller-seizure.md)
import ControllerAeneas.Proofs.HealthAfter
-- Repayment plan: normalize, whole-unit, excess, release (docs/controller-repayment.md)
import ControllerAeneas.Proofs.RepayPlan
-- Health factor of the executed production plan (docs/controller-seizure.md)
import ControllerAeneas.Proofs.HealthAfterPlan
-- Plan builder: seizure within the held shares (docs/controller-seizure.md)
import ControllerAeneas.Proofs.Plan
-- Existing-account Credit composition: plan bound, short-delivery scaling,
-- exact fee/receiver conservation, and the same-spoke ownership boundary.
import ControllerAeneas.Proofs.ExistingCredit
-- Transfer liquidation: exact ordered Pool action construction up to the
-- intentionally opaque external withdraw batch.
import ControllerAeneas.Proofs.TransferSeizure
import ControllerAeneas.Proofs.SupplyPayments
import ControllerAeneas.Proofs.SupplyEntry
import ControllerAeneas.Proofs.AccountLoad
import ControllerAeneas.Proofs.EntryGates
import ControllerAeneas.Proofs.PositionLimits
import ControllerAeneas.Proofs.SupplyIsolation
import ControllerAeneas.Proofs.SupplyDeposit
import ControllerAeneas.Proofs.SupplyRefresh
import ControllerAeneas.Proofs.SupplyRiskLoad
import ControllerAeneas.Proofs.SupplySourceMarkets
import ControllerAeneas.Proofs.SupplyMergeBatch
import ControllerAeneas.Proofs.SupplyMerge
import ControllerAeneas.Proofs.SpokeUsage
import ControllerAeneas.Proofs.WithdrawSettlement
import ControllerAeneas.Proofs.LiquidationVertical
import Audit

-- Fails the build on any `sorry`, `native_decide` or added axiom in this
-- library: generated code, external models and proofs (Audit.lean).
#assert_standard_axioms ControllerAeneas
