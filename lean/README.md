# Lean proofs

Proofs that, in a VaultV2 whose only adapter is a MidnightAdapter, with no bad debt and no performance or management fee, buys, withdrawals, force deallocations and sales outside forceSellable markets don't decrease the share price at the time of the operation.
The comparison uses the unrounded rational share price.
Reverting modeled calls return `none`, and successful calls return `some` of the resulting state.
The theorems cover every non-reverting modeled call within the documented scope.
The model excludes `forceRemove`, which zeroes net credit and deallocates, lowering the share price by design, as well as sales in forceSellable markets.
Force-removed markets revert in buys, sales, withdrawals and force deallocations, including the funding-market withdrawal of a self-funded buy.
Loan tokens are not tracked, so `LoanAssetMismatch` is outside the model.
Midnight releases pending fees proportionally on withdrawal, rounding the release up. The model allows the net credit decrease to be less than the assets withdrawn, and proves that Midnight's decrease satisfies the model's bounds.
Buys that reset the rate need a nonzero rate denominator, and self-funded buys must withdraw from a different market.
Sales use the difference of the separately rounded pre- and post-sale market values to compute shortfall, and the model excludes debt-increasing sales.
The proofs cover operations that perform the transaction's first vault accrual.
If the vault has already accrued earlier in the same transaction (`firstTotalAssets != 0`), `accrueInterestView` returns the cached `_totalAssets`, and that case is not modeled.
One state contains the vault accounting, its idle balance and the adapter's market data.
Buys accrue against the pre-buy valuation, while force deallocation accrues after pulling assets into the vault.
Sales and ordinary adapter withdrawals do not accrue.
The rounded `previewRedeem` and `previewDeposit` are floors of an amount times this ratio and its inverse, so redemption previews increase and deposit previews decrease with the price.
Force deallocation includes accrual and the vault's penalty-share burn, assuming any extra liquidity withdrawal preserves real assets.
The comparison is at the trade's timestamp: once time passes, rate rounding can leave the traded state a few units of assets below the untraded one.

- `Model.lean`: modelling scope and definitions for the adapter's valuation, trades and vault accounting.
- `Lemmas.lean`: arithmetic, projection and real-assets lemmas, and share-price monotonicity.
- `Theorems.lean`: the five vault share-price statements, defined as propositions without proofs.
- `Proofs.lean`: proofs of the five propositions.

To review the model and guarantees, read only `Model.lean` and `Theorems.lean`.
