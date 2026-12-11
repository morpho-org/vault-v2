import Mathlib

/-!
# Adapter operations don't decrease the vault's real assets

Model of a VaultV2 whose only adapter is a MidnightAdapter, with no bad debt in any market (`lossFactor == 0`, so `realAssets` reads the stored net credit and fee accrual leaves net credit unchanged).
Arithmetic uses unbounded integers with the contracts' exact rounding.
Public modeled operations return `none` for the encoded reverting conditions and `some` for successful state transitions.
The theorems cover every non-reverting modeled call, subject to the stated scope and accounting assumptions.
Other authorization, configuration (including market, rate, shortfall allowance and allocation caps), token, liquidity and overflow checks are outside this state abstraction.
Loan tokens are not tracked, so `LoanAssetMismatch` is outside the model.
Sales in forceSellable markets and `forceRemove` are excluded: `forceRemove` zeroes net credit and deallocates, lowering the share price by design.
The `*State` helpers describe only successful arithmetic transitions.

Time is fixed within a transaction, so each market has a fixed time to maturity `ttm`.
Adapter `allocate` only reports allocation changes to the vault, which are not tracked. Setters and `skim` leave the modeled fields unchanged, and `take` routes through `onBuy` or `onSell`.
`skim` can transfer even the asset token from the adapter, but not the vault's idle balance, and adapter-held tokens are not counted by `realAssets`.
-/

/-!
# Adapter operations don't decrease the vault's share price

`VaultV2.accrueInterestView` is modeled with no performance or management fee and no prior transaction-local `firstTotalAssets` cache.
Buys accrue against the pre-buy valuation exposed by `inProgressBuy*`, while force deallocation accrues after the adapter sale.
Sales and ordinary adapter withdrawals leave the vault accounting unchanged.
The theorems compare share prices at the operation's timestamp, with each market's `ttm` fixed.
Later accruals re-discount at a smaller `ttm`, and rate rounding can then leave the traded state a few units of assets below the untraded one; that isn't covered.
Force deallocation additionally accrues and burns penalty shares within the same state.
-/

namespace MidnightAdapterProofs

open Finset

def WAD : ℕ := 10 ^ 18

/-- `MathLib.mulDivDown`. -/
def mulDivDown (x y d : ℕ) : ℕ := x * y / d

/-- `MathLib.mulDivUp`. -/
def mulDivUp (x y d : ℕ) : ℕ := (x * y + (d - 1)) / d

/-- One term of `realAssets`: net credit `c` discounted at net rate `r` over `t` seconds to maturity. -/
def amortizedValue (c r t : ℕ) : ℕ := mulDivDown c WAD (WAD + r * t)

/-- Rate set by `onBuy` and `onSell`: the rate that values net credit `c` at amortized value `a` over `t` seconds. -/
def netRate (c a t : ℕ) : ℕ := mulDivDown (c - a) WAD (a * t)

variable {ι : Type*} [Fintype ι] [DecidableEq ι]

/-- The vault and its MidnightAdapter, with markets indexed in `marketIds` order.
Markets outside `marketIds` have zero net credit. -/
structure State (ι : Type*) where
  /-- The vault's idle balance, `IERC20(asset).balanceOf(vault)`. -/
  idle : ℕ
  /-- The adapter's `marketData[id].netCredit`. -/
  netCredit : ι → ℕ
  /-- The adapter's `marketData[id].netRate`. -/
  netRate : ι → ℕ
  /-- The adapter's `marketData[id].forceRemoved`. -/
  forceRemoved : ι → Bool
  /-- The adapter's `marketData[id].maturity.zeroFloorSub(block.timestamp)`. -/
  ttm : ι → ℕ
  /-- The vault's `_totalAssets`. -/
  totalAssets : ℕ
  /-- The vault's `totalSupply`. -/
  totalSupply : ℕ
  /-- The vault's `virtualShares`. -/
  virtualShares : ℕ
  /-- The vault's `maxRate`. -/
  maxRate : ℕ
  /-- `block.timestamp - lastUpdate` in the vault. -/
  elapsed : ℕ

/-- `IERC20(asset).balanceOf(vault) + MidnightAdapter.realAssets()`. -/
def realAssets (s : State ι) : ℕ := s.idle + ∑ i, amortizedValue (s.netCredit i) (s.netRate i) (s.ttm i)

/-- `newTotalAssets` in the vault's `accrueInterestView`. -/
def newTotalAssets (s : State ι) : ℕ :=
  min (realAssets s) (s.totalAssets + mulDivDown (s.totalAssets * s.elapsed) s.maxRate WAD)

def buyTarget (s : State ι) (m : ι) (buyerAssets : ℕ) : ℕ :=
  amortizedValue (s.netCredit m) (s.netRate m) (s.ttm m) + buyerAssets

/-- `onBuy` outside forceDeallocate, adapter side: `boughtNetCredit` is added to the market's net credit, and the market's rate is reset so that it is worth its pre-buy value plus `buyerAssets`. -/
def recordBuy (s : State ι) (m : ι) (buyerAssets boughtNetCredit : ℕ) : State ι :=
  let newNetCredit := s.netCredit m + boughtNetCredit
  { s with
    netCredit := Function.update s.netCredit m newNetCredit
    netRate := if 0 < newNetCredit then
        Function.update s.netRate m (netRate newNetCredit (buyTarget s m buyerAssets) (s.ttm m))
      else s.netRate }

/-- A buy funded from the vault's idle assets (`fundingAdapter == address(0)`).
`onBuy` accrues using pre-buy credit and rate via `inProgressBuy*` in `realAssets`.
The later `allocateInternal` accrual is unchanged when the first accrual is cached. -/
def buyState (s : State ι) (m : ι) (buyerAssets boughtNetCredit : ℕ) : State ι :=
  { recordBuy s m buyerAssets boughtNetCredit with
    idle := s.idle - buyerAssets
    totalAssets := newTotalAssets s
    elapsed := 0 }

/-- Net credit left by `Midnight.withdraw` after proportional pending-fee release.
`credit` and `pendingFee` are taken after position accrual, which preserves net credit without bad debt. -/
def netCreditAfterWithdraw (credit pendingFee assets : ℕ) : ℕ :=
  let feeDecrease := if 0 < credit then mulDivUp pendingFee assets credit else 0
  (credit - assets) - (pendingFee - feeDecrease)

/-- `withdrawToVault` pulls `assets` into the vault and reduces net credit only after accounting for fee release.
Used by `deallocate` and by self-funded buys. Neither this path nor `VaultV2.deallocateInternal` accrues. -/
def withdrawState (s : State ι) (m : ι) (assets netCreditDecrease : ℕ) : State ι :=
  { s with
    idle := s.idle + assets
    netCredit := Function.update s.netCredit m (s.netCredit m - netCreditDecrease) }

/-- The adapter's `forceDeallocate` branch, including the vault pulling `assets`, before the penalty exit.
The sender funds `assets + settlementFee`, and no sell rate reset or `onSell` runs.
The adapter passes `assets` as units in a reduce-only maker sell at tick 0.
In `Midnight.take`, seller credit decreases by the units, while proportional pending-fee release offsets that loss.
With no bad debt, fee accrual subtracts the same amount from credit and pending fee, so the net-credit loss is at most `assets`.
The theorem retains this bound as `soldNetCredit ≤ assets`. -/
def recordForceDeallocate (s : State ι) (m : ι) (assets soldNetCredit : ℕ) : State ι :=
  withdrawState s m assets soldNetCredit

/-- A self-funded buy (`fundingAdapter == address(this)`) records the buy, withdraws from the funding market, and pays `buyerAssets` from the vault.
The pre-buy accrual precedes the funding withdrawal. -/
def selfFundedBuyState (s : State ι) (m fundingMarket : ι)
    (buyerAssets boughtNetCredit netCreditDecrease : ℕ) : State ι :=
  let s₁ := withdrawState (recordBuy s m buyerAssets boughtNetCredit) fundingMarket buyerAssets netCreditDecrease
  { s₁ with
    idle := s₁.idle - buyerAssets
    totalAssets := newTotalAssets s
    elapsed := 0 }

/-- `onSell` subtracts the proceeds from the difference of the separately rounded pre- and post-sale values. -/
def shortfall (s : State ι) (m : ι) (sellerAssets soldNetCredit : ℕ) : ℕ :=
  let before := amortizedValue (s.netCredit m) (s.netRate m) (s.ttm m)
  let after := amortizedValue (s.netCredit m - soldNetCredit) (s.netRate m) (s.ttm m)
  before - after - sellerAssets

/-- `onSell` in a market that is not forceSellable: the vault receives `sellerAssets` for `soldNetCredit`; if the sale has a shortfall, visited markets' rates are reduced so that their amortized values grow by their shares (rounded up) of the shortfall, in proportion to their remaining interest.
Markets are visited in index order, stopping once the realized increase covers the shortfall.
`onSell` ends with `deallocate`, whose vault path does not accrue. -/
def sellState [LinearOrder ι] (s : State ι) (m : ι) (sellerAssets soldNetCredit : ℕ) : State ι :=
  let remainingNetCredit := Function.update s.netCredit m (s.netCredit m - soldNetCredit)
  let sf := shortfall s m sellerAssets soldNetCredit
  let amortizedValues := fun i => amortizedValue (remainingNetCredit i) (s.netRate i) (s.ttm i)
  let totalInterest := ∑ i, (remainingNetCredit i - amortizedValues i)
  let newRate := fun i =>
    if remainingNetCredit i = amortizedValues i then s.netRate i
    else netRate (remainingNetCredit i)
      (amortizedValues i + mulDivUp sf (remainingNetCredit i - amortizedValues i) totalInterest) (s.ttm i)
  let inc := fun i => amortizedValue (remainingNetCredit i) (newRate i) (s.ttm i) - amortizedValues i
  { s with
    idle := s.idle + sellerAssets
    netCredit := remainingNetCredit
    netRate := fun i =>
      if 0 < sf ∧ (∑ j ∈ Finset.univ.filter (· < i), inc j) < sf then newRate i else s.netRate i
    ttm := s.ttm }

/-- The unrounded vault share price without fees.
`previewRedeem` and `previewDeposit` floor an amount times this ratio and its inverse, so redemption previews increase and deposit previews decrease with the price. -/
def sharePrice (s : State ι) : ℚ :=
  (newTotalAssets s + 1 : ℚ) / (s.totalSupply + s.virtualShares)

/-- `previewWithdraw` without fees (`src/VaultV2.sol:671-675`). -/
def previewWithdraw (s : State ι) (assets : ℕ) : ℕ :=
  mulDivUp assets (s.totalSupply + s.virtualShares) (newTotalAssets s + 1)

/-- Accrual followed by the penalty withdrawal to the vault itself.
`s` is the post-deallocation state, and the self-transfer leaves `realAssets` unchanged.
If `exit` needs liquidity, assume its extra deallocation preserves this value; this is exact for matured or fully repaid credit withdrawn at face value.
`penaltyExit` checks sufficient total assets and supply, while positive virtual shares remain a constructor invariant. -/
def penaltyExitState (s : State ι) (penalty : ℕ) : State ι :=
  { s with
    totalAssets := newTotalAssets s - penalty
    totalSupply := s.totalSupply - previewWithdraw s penalty
    elapsed := 0 }

/-- Force deallocation followed by accrual and the penalty-share burn.
`VaultV2.forceDeallocate` deallocates first, then `withdraw` accrues and burns penalty shares.
`accrueInterest` stores the accrued assets and resets `lastUpdate`. -/
def forceDeallocateState (s : State ι) (m : ι) (assets soldNetCredit penalty : ℕ) : State ι :=
  penaltyExitState (recordForceDeallocate s m assets soldNetCredit) penalty

/-- `onBuy` rejects buying at or after maturity, a force-removed market, and a buy at a loss.
Only the positive-new-credit branch resets the rate and needs a nonzero denominator. -/
abbrev buyAllowed (s : State ι) (m : ι) (buyerAssets boughtNetCredit : ℕ) : Prop :=
  s.forceRemoved m = false ∧ buyerAssets ≤ boughtNetCredit ∧ 0 < s.ttm m ∧
    (0 < s.netCredit m + boughtNetCredit → 0 < buyTarget s m buyerAssets * s.ttm m)

/-- The idle-funded transfer also needs enough idle assets. -/
def buy (s : State ι) (m : ι) (buyerAssets boughtNetCredit : ℕ) : Option (State ι) :=
  if buyAllowed s m buyerAssets boughtNetCredit ∧ buyerAssets ≤ s.idle then
    some (buyState s m buyerAssets boughtNetCredit)
  else none

/-- `withdrawToVault` rejects force-removed markets. The abstract decrease is bounded by both
the withdrawn assets and starting net credit; the withdrawn assets can exceed net credit. -/
def withdraw (s : State ι) (m : ι) (assets netCreditDecrease : ℕ) : Option (State ι) :=
  if s.forceRemoved m = false ∧ netCreditDecrease ≤ s.netCredit m ∧ netCreditDecrease ≤ assets then
    some (withdrawState s m assets netCreditDecrease)
  else none

/-- A self-funded buy rejects same-market funding and propagates the funding withdrawal's revert. -/
def selfFundedBuy (s : State ι) (m fundingMarket : ι)
    (buyerAssets boughtNetCredit netCreditDecrease : ℕ) : Option (State ι) := do
  if buyAllowed s m buyerAssets boughtNetCredit ∧ fundingMarket ≠ m then
    let s₁ ← withdraw (recordBuy s m buyerAssets boughtNetCredit) fundingMarket buyerAssets netCreditDecrease
    pure { s₁ with
      idle := s₁.idle - buyerAssets
      totalAssets := newTotalAssets s
      elapsed := 0 }
  else none

/-- A sale succeeds only when credit remains nonnegative and the shortfall can be covered.
The model excludes debt-increasing sales; `isRatified` requires maker sells to be reduce-only.
`ShortfallTooHigh` checks `shortfall ≤ totalInterest` using post-sale net credits.
The on-chain check runs only for positive shortfall; for zero shortfall it holds automatically. -/
def sell [LinearOrder ι] (s : State ι) (m : ι)
    (sellerAssets soldNetCredit : ℕ) : Option (State ι) :=
  let remainingNetCredit := Function.update s.netCredit m (s.netCredit m - soldNetCredit)
  let totalInterest := ∑ i, (remainingNetCredit i -
    amortizedValue (remainingNetCredit i) (s.netRate i) (s.ttm i))
  if s.forceRemoved m = false ∧ soldNetCredit ≤ s.netCredit m ∧
      shortfall s m sellerAssets soldNetCredit ≤ totalInterest then
    some (sellState s m sellerAssets soldNetCredit)
  else none

/-- The penalty exit reverts when either checked accounting subtraction underflows.
The asset subtraction is at `src/VaultV2.sol:781`.
The share burn at `VaultV2.sol:780` checks total supply at `873`. -/
def penaltyExit (s : State ι) (penalty : ℕ) : Option (State ι) :=
  if penalty ≤ newTotalAssets s ∧ previewWithdraw s penalty ≤ s.totalSupply then
    some (penaltyExitState s penalty)
  else none

/-- Force deallocation rejects force-removed markets and propagates the penalty exit's checked-subtraction reverts.
The reduce-only take rejects seller debt increases. The model checks the net-credit decrease against the starting net credit. -/
def forceDeallocate (s : State ι) (m : ι)
    (assets soldNetCredit penalty : ℕ) : Option (State ι) :=
  if s.forceRemoved m = false ∧ soldNetCredit ≤ s.netCredit m then
    penaltyExit (recordForceDeallocate s m assets soldNetCredit) penalty
  else none

end MidnightAdapterProofs
