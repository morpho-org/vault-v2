# Periphery

Peripheral, non-core contracts that build on top of Vault V2.
Blue public allocator contracts are in [blue-public-allocator](./blue-public-allocator/).
Gate contracts are in [gates](./gates/).
Midnight enter gate and subgate contracts are in [midnight](../adapters/midnight/).
Adapter registry contracts are in [registries](./registries/).
Buyer assets bound contracts are in [bounds](./bounds/).

## Blue Public Allocator

`BluePublicAllocator` lets anyone (not only the vault's allocators) reallocate a Vault V2's liquidity between Morpho Blue markets reached through the `MorphoMarketV1AdapterV2`, within the vault's caps, and the public allocator's own limits.
Vault allocators configure which adapters are active, which markets can be pulled from, each market's absolute cap, and whether idle assets can be pulled from publicly.
Public callers must pay the vault's penalty on each `reallocate` or `allocateFromIdle` call, a proportion of the assets moved, paid in the market's loan token and sent directly to the vault (a donation).

## Vault V2 Gates

Vault V2 calls these gates to check transfers of vault shares or assets.
They are configured on the vault, not on a Midnight market.

### Whitelist Receive Shares Gate

`WhitelistReceiveSharesGate` is an implementation of the vault's `receiveSharesGate`.
It restricts who can receive vault shares, including shares minted on deposits/mints and shares received by transfer.
A whitelisted account can still hold shares on behalf of non-whitelisted accounts, so this gate does not fully restrict who can access the vault's payoff.
If an account transfers shares to another account, for example into another protocol, it may be unable to receive them back if that account is not whitelisted later.

### Whitelist Send Assets Gate

`WhitelistSendAssetsGate` is an implementation of the vault's `sendAssetsGate`.
It restricts who can send assets into the vault on deposits and mints.
Whitelisted accounts can still deposit assets that originally belong to non-whitelisted accounts, so this gate does not fully restrict whose funds can enter the vault.

## Buyer assets bounds

For a buy offer funded by another adapter, `MidnightAdapter.buyerAssetsBound` returns the result of a static call that the offer specifies.
`MorphoMarketV1AdapterV2Bound` is a target for offers funded by a `MorphoMarketV1AdapterV2`: `buyerAssetsBound(adapter, marketParams)` returns the maximum assets that the vault can deallocate from the market.
Offers funded by a `MorphoVaultV1Adapter` do not need such a contract: they can specify a call to `maxWithdraw(adapter)` on the Morpho Vault V1.

## Registries

Adapter registries implement the vault's `IAdapterRegistry` interface (`isInRegistry(address)`) so a vault can validate the adapters it uses.
`RegistryList` is an owner-controlled, append-only list of sub-registries; an adapter is in the registry if it is in any sub-registry.
`MorphoMarketV1RegistryV2` validates adapters created by the `MorphoMarketV1AdapterV2Factory`.
`MorphoVaultV1Registry` validates adapters created by the `MorphoVaultV1AdapterFactory` whose underlying MetaMorpho vault was created by the MetaMorpho factory.
`MidnightRegistry` validates adapters created by its configured `MidnightAdapterFactory` (which hardcodes the right Midnight instance).
