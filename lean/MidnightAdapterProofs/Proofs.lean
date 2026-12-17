import MidnightAdapterProofs.Lemmas
import MidnightAdapterProofs.Theorems

namespace MidnightAdapterProofs

variable {ι : Type*} [Fintype ι] [DecidableEq ι]

example (s : State ι) (m : ι) (hCredit : s.netCredit m = 0) :
    buy s m 0 1 = none := by
  simp [buy, buyAllowed, buyTarget, hCredit, amortizedValue_zero]

example (s : State ι) (m : ι) (hCredit : s.netCredit m = 0)
    (hMaturity : 0 < s.ttm m) (hRemoved : s.forceRemoved m = false) :
    buy s m 0 0 = some (buyState s m 0 0) := by
  simp [buy, buyAllowed, hCredit, hMaturity, hRemoved]

example (s : State ι) (m : ι) (a b d : ℕ) : selfFundedBuy s m m a b d = none := by
  simp [selfFundedBuy]

theorem sharePriceBuy : SharePriceBuy (ι := ι) := by
  intro s m buyerAssets boughtNetCredit s' hSuccess
  unfold buy at hSuccess
  split_ifs at hSuccess with h
  · cases hSuccess
    exact sharePrice_accrued
      (realAssets_buy s m buyerAssets boughtNetCredit h.1.2.1 h.2) rfl rfl rfl

theorem sharePriceSelfFundedBuy : SharePriceSelfFundedBuy (ι := ι) := by
  intro s m fundingMarket buyerAssets boughtNetCredit netCreditDecrease s' hSuccess
  unfold selfFundedBuy at hSuccess
  split_ifs at hSuccess with hBuy
  · unfold withdraw at hSuccess
    split_ifs at hSuccess with hWithdrawable
    · cases hSuccess
      exact sharePrice_accrued
        (realAssets_selfFundedBuy s m fundingMarket buyerAssets boughtNetCredit netCreditDecrease
          hBuy.1.2.1 hWithdrawable.2.1 hWithdrawable.2.2) rfl rfl rfl
    · cases hSuccess

theorem sharePriceSell [LinearOrder ι] : SharePriceSell (ι := ι) := by
  intro s m sellerAssets soldNetCredit s' hSuccess
  unfold sell at hSuccess
  dsimp only at hSuccess
  split_ifs at hSuccess with h
  · cases hSuccess
    exact sharePrice_mono
      (realAssets_sell s m sellerAssets soldNetCredit h.2.2) rfl rfl

theorem sharePriceWithdraw : SharePriceWithdraw (ι := ι) := by
  intro s m assets netCreditDecrease s' hSuccess
  unfold withdraw at hSuccess
  split_ifs at hSuccess with hWithdrawable
  · cases hSuccess
    exact sharePrice_mono
      (realAssets_withdraw s m assets netCreditDecrease hWithdrawable.2.1 hWithdrawable.2.2) rfl rfl

theorem sharePriceForceDeallocate : SharePriceForceDeallocate (ι := ι) := by
  intro s m assets soldNetCredit penalty s' hSuccess hSoldLessThanAssets hPositiveVirtualShares
  unfold forceDeallocate at hSuccess
  split_ifs at hSuccess with hSold
  · unfold penaltyExit at hSuccess
    split_ifs at hSuccess with h
    · cases hSuccess
      exact le_trans
        (sharePrice_mono
          (realAssets_recordForceDeallocate s m assets soldNetCredit hSold.2 hSoldLessThanAssets)
          rfl rfl)
        (sharePrice_penaltyExit _ penalty hPositiveVirtualShares h.1 h.2)

end MidnightAdapterProofs
