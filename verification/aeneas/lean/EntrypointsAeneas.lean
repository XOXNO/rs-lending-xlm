import EntrypointsAeneas.Funs
import EntrypointsAeneas.Proofs.HostBridge
import EntrypointsAeneas.Proofs.SwapAggregator
import EntrypointsAeneas.Proofs.ControllerStrategies
import EntrypointsAeneas.Proofs.PoolFlashMarket
import EntrypointsAeneas.Proofs.DeFindexStrategy
import EntrypointsAeneas.Proofs.PaymentsAndLegs
import EntrypointsAeneas.Proofs.PoolMarketInit
import EntrypointsAeneas.Proofs.MarketAccrue
import EntrypointsAeneas.Proofs.SwapAggregatorReserves
import Audit

-- Fails the build on any `sorry`, `native_decide` or added axiom in this
-- library: generated code, external models and proofs (Audit.lean).
#assert_standard_axioms EntrypointsAeneas
