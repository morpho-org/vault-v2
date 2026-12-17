This folder contains the formal verification of Vault V2 using CVL, Certora's Verification Language.

Vault V2 is a non-custodial ERC-4626 vault that allocates assets across markets through adapters.
See the repository [`README`](../README.md) and [`src/VaultV2.sol`](../src/VaultV2.sol) for the protocol itself.
The verified properties are listed below by theme, followed by the verification setup.

# Verified properties

## Core state and accounting

Global invariants and the accounting effects of each entry point.

- [`Invariants.spec`](specs/Invariants.spec) collects the core state invariants.
  Variables stay within their bounds, every allocation fits in an `int256`, virtual shares stay within their configured range, a non-zero fee always has a recipient, and the zero address has no shares.
  Total supply equals the sum of all balances.
  The adapter list and `isAdapter` mapping remain mutually consistent, list entries are distinct.
  Assuming an add-only registry, every adapter remains in the configured registry.
- [`TotalAssetsChange.spec`](specs/TotalAssetsChange.spec) pins down changes to `_totalAssets` when no interest accrues.
  Deposits and mints add exactly the transferred or previewed assets, withdrawals and redemptions subtract exactly the withdrawn or previewed assets, and `forceDeallocate` subtracts exactly its rounded-up penalty.
  Every other entry point leaves `_totalAssets` unchanged.
- [`TotalAssetsIsUpToDate.spec`](specs/TotalAssetsIsUpToDate.spec) checks that every state-changing entry point other than `accrueInterest` updates `_totalAssets` before reading it.
- [`AccrueInterestFirst.spec`](specs/AccrueInterestFirst.spec) checks that functions accruing interest do not read nor write the variables written by `accrueInterest` before accruing interest.
- [`AccrueInterestWrites.spec`](specs/AccrueInterestWrites.spec) checks that `accrueInterest` writes no storage variable other than `_totalAssets`, `lastUpdate`, `totalSupply` and `balanceOf`, and no transient storage variable other than `firstTotalAssets`.
- [`AllocationVaultV2.spec`](specs/AllocationVaultV2.spec) checks that allocations change only through ERC-4626 entry and exit functions, `allocate`, `deallocate`, or `forceDeallocate`.
  An ERC-4626 operation can change allocations only when a liquidity adapter is set.
- [`AllocationsHierarchy.spec`](specs/AllocationsHierarchy.spec) checks the leaf-group structure used by adapter ids.
  A group's allocation always equals the sum of its leaf allocations and is therefore greater than or equal to a given leaf allocation.

## Shares and ERC-4626 behavior

Share-price movement, rounding, previews, and equivalent entry points.

- [`ExchangeRate.spec`](specs/ExchangeRate.spec) checks that the seeded vault's share price does not decrease when the management fee is zero and interest has already been accrued.
  It separately shows that realizing a loss does not increase the share price and that `deposit`, `mint`, `withdraw`, and `redeem` use the tight protocol-favoring rounding direction.
- [`PreviewFunctions.spec`](specs/PreviewFunctions.spec) checks that `previewDeposit`, `previewMint`, `previewWithdraw`, and `previewRedeem` return exactly the value produced by the corresponding successful ERC-4626 operation.
  A preview never reverts when its corresponding operation can succeed.
- [`EntrypointEquivalence.spec`](specs/EntrypointEquivalence.spec) checks that `deposit` and `mint` pass identical values to the internal entry path when their inputs and outputs match.
  It establishes the analogous equivalence between withdraw and redeem for the internal exit path.
- [`RoundTrip.spec`](specs/RoundTrip.spec) checks the rounding inequalities between asset/share conversions and every relevant composition of `deposit`, `mint`, `withdraw`, and `redeem` previews.
  These round trips cannot create value through inconsistent rounding.

## Adapter ids and allocation tracking

Adapters report stable ids and keep the vault's allocation accounting aligned with their underlying positions.

- [`IdsMorphoMarketV1AdapterV2.spec`](specs/IdsMorphoMarketV1AdapterV2.spec) checks that the Morpho Blue adapter always returns the three expected distinct ids.
- [`IdsMorphoVaultV1Adapter.spec`](specs/IdsMorphoVaultV1Adapter.spec) checks the same properties for the Morpho Vault V1 adapter's single, constant adapter id.
- [`AllocationMorphoMarketV1AdapterV2.spec`](specs/AllocationMorphoMarketV1AdapterV2.spec) checks that allocation and deallocation change every returned id by exactly the change reported by the Morpho Blue adapter and leave all other ids untouched.
  After either call, the adapter's allocation equals its expected supply assets.
  It also bounds the adapter's expected supply assets and shows that the adapter's internal supply-share is lower than or equal to its actual Morpho position.
- [`AllocationMorphoVaultV1Adapter.spec`](specs/AllocationMorphoVaultV1Adapter.spec) checks that allocation and deallocation change every returned id by exactly the change reported by the Morpho Vault V1 adapter and leave all other ids untouched.
  After allocation or deallocation, the reported allocation equals the assets previewed from the adapter's MetaMorpho shares.
- [`ChangesMorphoMarketV1AdapterV2.spec`](specs/ChangesMorphoMarketV1AdapterV2.spec) and [`ChangesMorphoVaultV1Adapter.spec`](specs/ChangesMorphoVaultV1Adapter.spec) check each adapter's returned allocation change.
  Allocating and deallocating zero assets report the same change from the same state, and no reported change can make the current allocation negative.
- [`MarketIds.spec`](specs/MarketIds.spec) checks the Morpho Blue adapter's market list.
  Its entries are distinct, and a market with zero allocation is absent from the list.
- [`MarketIdsMidnightAdapter.spec`](specs/MarketIdsMidnightAdapter.spec) checks the Midnight adapter's market list.
  It has at most `MAX_MAX_MARKETS` entries, the admission limit `maxMarkets()` is at most `MAX_MAX_MARKETS`, each listed market's stored index is its position in the list, and each listed market has a non-zero stored net credit.
  These hold whatever the adapter's net credit in Midnight is.
- [`NetCreditMidnightAdapter.spec`](specs/NetCreditMidnightAdapter.spec) checks that the adapter's net credit in Midnight never exceeds its stored net credit unless the market was force removed; its model assumes increases go through onBuy only when the adapter is the buyer-side callback, as proved by `netCreditIncreaseCallsOnBuy` in [midnight PR #1252](https://github.com/morpho-org/midnight/pull/1252). It also checks that the adapter's isRatified requires the adapter as callback outside forceDeallocate. `adapterOnlyAuthorizesItself` checks that the constructor and all adapter methods never grant Midnight authorization to another account.
  It follows that a market with a non-zero stored net credit is listed.
  It also checks that the stored net credit of a market increases only in `onBuy`, and not when `onBuy` is called back from `forceDeallocate`.
  It assumes that the loan token and the enter gate's `admit` and `unadmit` do not reenter the adapter.
- [`RatesMidnightAdapter.spec`](specs/RatesMidnightAdapter.spec) checks the Midnight adapter's guardrails: buys respect `maxTtm` and `minNetBuyRate` and are rejected in forceSellable markets, and sales respect `maxNetSellRate` and `shortfallAllowance`, or `minNetForceSellPrice` in forceSellable markets.
- [`ForceRemoveMidnightAdapter.spec`](specs/ForceRemoveMidnightAdapter.spec) checks the Midnight adapter's force removal: a force removed market has a zero stored net credit, and buys, sales, withdrawals and force deallocations of this market revert.
  It assumes that external calls do not reenter the adapter, which in particular requires the enter gate's `admit` and `unadmit` not to reenter it during force deallocations.
- [`SlippageMorphoMarketV1AdapterV2.spec`](specs/SlippageMorphoMarketV1AdapterV2.spec) checks that allocation mints the adapter at least one share per deposited asset, reverting when Blue's share price is above one, and that deallocation burns exactly the shares the withdrawn assets convert to, rounded up at the market's share price.

## Caps and configuration delays

Risk limits and timelocked configuration cannot be bypassed.

- [`RelativeCaps.spec`](specs/RelativeCaps.spec) checks that relative caps are preserved.
- [`EarliestTime.spec`](specs/EarliestTime.spec) checks the three ways a timelocked call can become executable: an existing submission, a fresh submission plus the current timelock, or a pending timelock decrease plus the new delay.
  For the covered configuration calls, the earliest execution time cannot move backward and the call cannot succeed before it.
- [`AbdicatedFunctions.spec`](specs/AbdicatedFunctions.spec) checks that an abdicated timelocked function cannot be called, that abdication is permanent, and that each affected configuration value remains unchanged in the direction the abdicated function would have modified it.
- [`Immutability.spec`](specs/Immutability.spec) checks that every `DELEGATECALL` targets the vault itself, preventing delegation to arbitrary implementation code.

## Authorization, input validation, and liveness

Privileged actions enforce their roles, while authorized accounts retain the operations needed to operate or derisk the vault.

- [`Reverts.spec`](specs/Reverts.spec) checks the revert conditions or required input validation of the entrypoints.
- [`AllocateDeallocateReverts.spec`](specs/AllocateDeallocateReverts.spec) checks the exact revert conditions for the vault `allocate` and `deallocate` functions.
- [`AllocateDeallocateInputValidation.spec`](specs/AllocateDeallocateInputValidation.spec) checks that allocation rejects any returned id with a zero absolute cap and deallocation rejects any returned id with a zero recorded allocation, preventing interaction with unknown markets.
- [`AccrueInterestReverts.spec`](specs/AccrueInterestReverts.spec) gives sufficient conditions under which `accrueInterestView` and `accrueInterest` do not revert.
  It bounds the returned total assets and fee shares as well.
- [`Liveness.spec`](specs/Liveness.spec) checks that a curator or sentinel can reduce an absolute or relative cap to zero and that the owner can set the owner, curator, and sentinel status without reverting.
- [`OwnerSafety.spec`](specs/OwnerSafety.spec) additionally checks the post-state of owner actions: the owner can always transfer ownership, replace the curator, and add or remove a sentinel, and each call writes the requested value.
- [`SentinelLiveness.spec`](specs/SentinelLiveness.spec) checks that a sentinel can always revoke pending data and decrease absolute or relative caps.
- [`SentinelLivenessDeallocateMarketV1.spec`](specs/SentinelLivenessDeallocateMarketV1.spec) and [`SentinelLivenessDeallocateVaultV1.spec`](specs/SentinelLivenessDeallocateVaultV1.spec) check that a sentinel can deallocate through either supported adapter when the underlying withdrawal succeeds, the relevant allocations are positive, and the adapter's accounting result stays in range.
- [`ForceDeallocate.spec`](specs/ForceDeallocate.spec) checks that `forceDeallocate` with zero requested assets remains callable to refresh allocation accounting, assuming the gates admit the exit, the adapter returns valid ids and changes, interest accrual is live, and the vault's accounting values are bounded.
- [`RemoveMarketLiveness.spec`](specs/RemoveMarketLiveness.spec) checks that a liquid Morpho Blue position can be fully deallocated and removed.
  Deallocating its expected supply assets reduces that value to zero, and a zero-allocation market is removed from the adapter's active-market list.
- [`LivenessMidnightAdapter.spec`](specs/LivenessMidnightAdapter.spec) checks that the Midnight adapter's `realAssets` doesn't revert outside of a buy or a sale, assuming Midnight's invariants that a position's pending fee is at most its credit and that its last loss factor is at most the market's.

## Gates and token transfers

Shares and assets move only through permitted paths and by the exact requested amounts.

- [`Gates.spec`](specs/Gates.spec) checks that a user who cannot receive shares never gains them and a user who cannot send shares never loses them.
  For asset transfers initiated by the vault, balances cannot increase or decrease contrary to the receive-assets or send-assets gate; adapter-initiated transfers are outside this property.
- [`IKRCompatibleEnterGate.spec`](specs/IKRCompatibleEnterGate.spec) checks that `admit` succeeds if and only if admission is enabled, the factory is registered, and the factory created the caller, that a registered factory stays registered, and that once `creditOpen || (admitEnabled && admitterFactory)` is true it stays true, assuming adapter factories' `isCreated` does not change or revert.
- [`InKindRedemptionMidnightAdapter.spec`](specs/InKindRedemptionMidnightAdapter.spec) checks in-kind redemptions (IKR) of the Midnight adapter in markets on an `IKRCompatibleEnterGate`.
  An account outside the whitelist gets credit only from an adapter that admitted it, and only credit that this adapter held. An account that can admit is never admitted, assuming one Midnight for all the adapters of the gate. If the adapter has an enter gate factory, the gate does not stop IKR in a market that the adapter lists. The adapter admits only shareholders of its parent vault.
- [`TokensNoAdapter.spec`](specs/TokensNoAdapter.spec) checks exact sender, receiver, and vault asset-balance changes on deposit and withdrawal when no liquidity adapter is configured.
- [`TokensMorphoMarketV1AdapterV2.spec`](specs/TokensMorphoMarketV1AdapterV2.spec) checks the same flows through a Morpho Blue liquidity adapter.
  Deposits move assets from the sender into Morpho without leaving balances on the vault or adapter; withdrawals consume idle vault assets first, then Morpho liquidity, and pay the receiver exactly.
- [`TokensMorphoVaultV1Adapter.spec`](specs/TokensMorphoVaultV1Adapter.spec) checks those token flows through a Morpho Vault V1 liquidity adapter and its underlying Morpho markets.
- [`SkimMorphoMarketV1AdapterV2.spec`](specs/SkimMorphoMarketV1AdapterV2.spec) checks that `skim` does not change its reported assets.
  It also checks that changing the skim recipient follows the adapter's timelock conditions.
- [`SkimMorphoVaultV1Adapter.spec`](specs/SkimMorphoVaultV1Adapter.spec) checks that `skim` does not change its reported assets.
  It also checks that changing the skim recipient is only possible by the vault owner.

## External calls and reentrancy

The vault does not expose an untrusted callback after entering an unsafe intermediate state.

- [`Reentrancy.spec`](specs/Reentrancy.spec) checks that every external call, to any contract, is made either before the first storage write or after the last one, apart from the writes of interest accrual.
  For deposits and mints, it assumes there is no liquidity adapter. With one, they call it after creating the shares, so a second rule checks that only the caps allocations are written after that call.
  The rule assumes that the asset is a standard ERC20 token that does not reenter the vault on `transfer` and `transferFrom`.
  It does not check that values read from storage before a call are still up to date when they are used after the call.
- [`ReentrancyView.spec`](specs/ReentrancyView.spec) checks read-only reentrancy ordering: no external static calls in between storage writes.
  The rule assumes that calls to the asset’s `balanceOf`, adapters’ `realAssets`, gate checks, and the adapter registry do not reenter the vault.
- [`SettledAllocations.spec`](specs/SettledAllocations.spec) checks that the vault makes external calls only when it has applied all allocation changes returned by adapters, so allocations are up to date whenever another contract runs.

# Verification setup

Verification is performed according to the following modeling conventions:

- loops are bounded according to each configuration file, using `loop_iter` and, where enabled, `optimistic_loop`; hashing loops are similarly modeled with `optimistic_hashing`;
- vault-level properties summarize adapter calls with the id, cap, allocation, and liveness postconditions required by the rule, while adapter-level properties link the concrete adapters to Morpho Blue or Morpho Vault V1 (MetaMorpho) harnesses;
- ERC-20 behavior is checked against the [`ERC20Standard`](https://github.com/morpho-org/metamorpho/blob/main/certora/v1.0/dispatch/ERC20Standard.sol), [`ERC20NoRevert`](https://github.com/morpho-org/metamorpho/blob/main/certora/v1.0/dispatch/ERC20NoRevert.sol), and [`ERC20USDT`](https://github.com/morpho-org/metamorpho/blob/main/certora/v1.0/dispatch/ERC20USDT.sol) models.
  These cover standard reverting tokens, false-returning tokens, and tokens that omit return values; fee-on-transfer and reentrant tokens are not supported;
- `multicall` is removed in properties that reason about a single entry point.
  Because it only calls the vault itself, invariants preserved by every individual entry point are preserved by induction across a multicall;

# Getting started

Install the `certora-cli` package with `pip install certora-cli`.
To verify a spec, pass its configuration file in [`certora/confs`](confs) to `certoraRun`.
This requires a valid Certora key in the `CERTORAKEY` environment variable.
The complete suite uses `solc-0.8.19`, `solc-0.8.21`, `solc-0.8.26`, `solc-0.8.28`, and `solc-0.8.37`; the compiler versions required by a particular job are listed in its configuration.

Additional arguments can select a specific rule. For example, from the repository root:

```sh
certoraRun certora/confs/Invariants.conf --rule totalSupplyIsSumOfBalances
```

# Acknowledgments

Some rules and invariants are derived from work by ChainSecurity during its VaultV2 audit.
