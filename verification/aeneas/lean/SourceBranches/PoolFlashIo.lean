import PoolAeneas.Funs

open Aeneas Aeneas.Std Result pool_aeneas

namespace SourceBranches.PoolFlashIo

private def forwardsFailure {α β : Type} (call : Result α) (settlement : Result β) : Prop :=
  ∀ error, call = fail error → settlement = fail error

/-- Each reached token or callback failure is the settlement's exact first
failure. The observations and intermediate states come from the supplied
effect implementation. Every continuation requires its actual prefix reads
and checks to have succeeded. -/
def settlementFailures : Prop :=
  ∀ (Io : Type) (driver : ops.flash.FlashIo Io) env initial loan,
    let settlement := ops.flash.settle driver env initial loan
    forwardsFailure (driver.balance initial loan.pool) settlement ∧
    ∀ preBalance beforePayout,
      driver.balance initial loan.pool = ok (preBalance, beforePayout) →
      forwardsFailure (ops.flash.terms env loan.amount loan.fee_bps preBalance) settlement ∧
      ∀ terms,
      ops.flash.terms env loan.amount loan.fee_bps preBalance = ok terms →
      forwardsFailure (driver.payout beforePayout loan.pool loan.receiver loan.amount) settlement ∧
      ∀ afterPayout,
        driver.payout beforePayout loan.pool loan.receiver loan.amount = ok afterPayout →
        forwardsFailure (driver.balance afterPayout loan.pool) settlement ∧
        ∀ payoutBalance beforeCallback,
          driver.balance afterPayout loan.pool = ok (payoutBalance, beforeCallback) →
          forwardsFailure (ops.flash.require_flash_balance env payoutBalance
            terms.balance_after_payout) settlement ∧
          (payoutBalance = terms.balance_after_payout →
          forwardsFailure (driver.callback beforeCallback loan.receiver loan.initiator
            loan.amount terms.fee loan.pool loan.data) settlement ∧
          ∀ afterCallback,
            driver.callback beforeCallback loan.receiver loan.initiator loan.amount terms.fee
              loan.pool loan.data = ok afterCallback →
            forwardsFailure (driver.balance afterCallback loan.pool) settlement ∧
            ∀ callbackBalance beforeAllowance,
              driver.balance afterCallback loan.pool = ok (callbackBalance, beforeAllowance) →
              forwardsFailure (ops.flash.require_flash_balance env callbackBalance
                terms.balance_after_payout) settlement ∧
              (callbackBalance = terms.balance_after_payout →
              forwardsFailure (driver.allowance beforeAllowance loan.receiver loan.pool) settlement ∧
              ∀ allowance beforePull,
                driver.allowance beforeAllowance loan.receiver loan.pool = ok (allowance, beforePull) →
                forwardsFailure (ops.flash.require_flash_allowance env allowance
                  terms.total_repayment) settlement ∧
                (terms.total_repayment ≤ allowance →
                forwardsFailure (driver.pull beforePull loan.receiver loan.pool
                  terms.total_repayment) settlement ∧
                ∀ afterPull,
                  driver.pull beforePull loan.receiver loan.pool terms.total_repayment = ok afterPull →
                  forwardsFailure (driver.balance afterPull loan.pool) settlement ∧
                  ∀ finalBalance final,
                    driver.balance afterPull loan.pool = ok (finalBalance, final) →
                    settlement =
                      if finalBalance = terms.balance_after_repayment then ok (terms.fee, final)
                      else fail .assertionFailure)))

theorem settlement_failures : settlementFailures := by
  intro Io driver env initial loan
  dsimp only
  constructor
  · intro error failed
    simp [ops.flash.settle, failed]
  intro preBalance beforePayout readPre
  constructor
  · intro error failed
    simp [ops.flash.settle, readPre, failed]
  intro terms termsReady
  constructor
  · intro error failed
    simp [ops.flash.settle, readPre, termsReady, failed]
  intro afterPayout paid
  constructor
  · intro error failed
    simp [ops.flash.settle, readPre, termsReady, paid, failed]
  intro payoutBalance beforeCallback readPayout
  constructor
  · intro error failed
    simp [ops.flash.settle, readPre, termsReady, paid, readPayout, failed]
  intro payoutExact
  have guardPayout : ops.flash.require_flash_balance env payoutBalance terms.balance_after_payout = ok () := by
    simp [ops.flash.require_flash_balance, payoutExact, massert]
  constructor
  · intro error failed
    simp [ops.flash.settle, readPre, termsReady, paid, readPayout, guardPayout, failed]
  intro afterCallback called
  constructor
  · intro error failed
    simp [ops.flash.settle, readPre, termsReady, paid, readPayout, guardPayout, called, failed]
  intro callbackBalance beforeAllowance readCallback
  constructor
  · intro error failed
    simp [ops.flash.settle, readPre, termsReady, paid, readPayout, guardPayout, called,
      readCallback, failed]
  intro callbackExact
  have guardCallback : ops.flash.require_flash_balance env callbackBalance terms.balance_after_payout = ok () := by
    simp [ops.flash.require_flash_balance, callbackExact, massert]
  constructor
  · intro error failed
    simp [ops.flash.settle, readPre, termsReady, paid, readPayout, guardPayout, called,
      readCallback, guardCallback, failed]
  intro allowance beforePull readAllowance
  constructor
  · intro error failed
    simp [ops.flash.settle, readPre, termsReady, paid, readPayout, guardPayout, called,
      readCallback, guardCallback, readAllowance, failed]
  intro sufficient
  have guardAllowance : ops.flash.require_flash_allowance env allowance terms.total_repayment = ok () := by
    simp [ops.flash.require_flash_allowance, sufficient, massert]
  constructor
  · intro error failed
    simp [ops.flash.settle, readPre, termsReady, paid, readPayout, guardPayout, called,
      readCallback, guardCallback, readAllowance, guardAllowance, failed]
  intro afterPull pulled
  constructor
  · intro error failed
    simp [ops.flash.settle, readPre, termsReady, paid, readPayout, guardPayout, called,
      readCallback, guardCallback, readAllowance, guardAllowance, pulled, failed]
  intro finalBalance final readFinal
  by_cases finalExact : finalBalance = terms.balance_after_repayment <;>
    simp [ops.flash.settle, readPre, termsReady, paid, readPayout, payoutExact, called,
      readCallback, callbackExact, readAllowance, guardAllowance, pulled, readFinal,
      ops.flash.require_flash_balance, finalExact, massert]

end SourceBranches.PoolFlashIo
