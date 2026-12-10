// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.37;

import {IMidnight, Market} from "../../../../lib/midnight/src/interfaces/IMidnight.sol";
import {IdLib} from "../../../../lib/midnight/src/libraries/IdLib.sol";
import {IMorphoStaticTyping, MarketParams, Id} from "../../../../lib/morpho-blue/src/interfaces/IMorpho.sol";
import {MarketParamsLib} from "../../../../lib/morpho-blue/src/libraries/MarketParamsLib.sol";
import {IERC20} from "../../../interfaces/IERC20.sol";
import {IERC4626} from "../../../interfaces/IERC4626.sol";
import {IVaultV2} from "../../../interfaces/IVaultV2.sol";
import {WAD} from "../../../libraries/ConstantsLib.sol";
import {MathLib} from "../../../libraries/MathLib.sol";
import {IMorphoMarketV1AdapterV2} from "../../interfaces/IMorphoMarketV1AdapterV2.sol";
import {IMorphoMarketV1AdapterV2Factory} from "../../interfaces/IMorphoMarketV1AdapterV2Factory.sol";
import {IMorphoVaultV1Adapter} from "../../interfaces/IMorphoVaultV1Adapter.sol";
import {IMorphoVaultV1AdapterFactory} from "../../interfaces/IMorphoVaultV1AdapterFactory.sol";
import {IMidnightAdapter} from "../interfaces/IMidnightAdapter.sol";
import {IMidnightAdapterBoundV1} from "./interfaces/IMidnightAdapterBoundV1.sol";

/// @dev Buyer assets bound contract for MidnightAdapter buy offers.
/// @dev Bounds buys by funding liquidity (vault idle assets, another Midnight market on the adapter, a Morpho Blue adapter, or a Morpho Vault V1 adapter) and by vault and duration cap headroom.
contract MidnightAdapterBoundV1 is IMidnightAdapterBoundV1 {
    using MathLib for uint256;

    address public immutable morphoMarketV1AdapterV2Factory;
    address public immutable morphoVaultV1AdapterFactory;

    constructor(address _morphoMarketV1AdapterV2Factory, address _morphoVaultV1AdapterFactory) {
        morphoMarketV1AdapterV2Factory = _morphoMarketV1AdapterV2Factory;
        morphoVaultV1AdapterFactory = _morphoVaultV1AdapterFactory;
    }

    /// @dev Max buyerAssets amount that the funding source and caps can handle.
    /// @dev Compares buyerAssets directly against cap headroom, ignoring bought interest (which depends on the offer rate) and some other reasons why the bound might be smaller, such as wrong loan token, wrong irm, zero allocation... But the routing layer can take that into account.
    /// @dev Reverts if data is not well formed.
    /// @dev Ignores funding liquidity (only applies cap headroom) for unrecognized funding adapters.
    function buyerAssetsBound(bytes32 id, Market calldata market, address buyer, bytes calldata data)
        external
        view
        returns (uint256)
    {
        address parentVault = IMidnightAdapter(buyer).parentVault();
        (address fundingAdapter,, bytes memory fundingData) = abi.decode(data, (address, address, bytes));

        uint256 bound;
        bytes32[] memory freedIds;
        uint256 freedDurationLimit;
        bytes32 blueCollateralId;
        int256 blueCollateralDrift;
        if (fundingAdapter == address(0)) {
            bound = IERC20(IMidnightAdapter(buyer).asset()).balanceOf(parentVault);
        } else if (fundingAdapter == buyer) {
            Market memory fundingMarket = abi.decode(fundingData, (Market));
            bytes32 fundingMarketId = IdLib.toId(fundingMarket);
            if (fundingMarketId == id) return 0;
            address midnight = IMidnightAdapter(buyer).midnight();
            (uint128 credit,,) = IMidnight(midnight).updatePositionView(fundingMarket, fundingMarketId, buyer);
            bound = MathLib.min(
                MathLib.min(credit, IMidnight(midnight).withdrawable(fundingMarketId)),
                IERC20(IMidnightAdapter(buyer).asset()).balanceOf(midnight)
            );
            freedIds = IMidnightAdapter(buyer).ids(fundingMarket);
            freedDurationLimit = fundingMarket.maturity.zeroFloorSub(block.timestamp);
        } else if (IMorphoMarketV1AdapterV2Factory(morphoMarketV1AdapterV2Factory)
                .isMorphoMarketV1AdapterV2(fundingAdapter)) {
            MarketParams memory marketParams = abi.decode(fundingData, (MarketParams));
            Id marketId = MarketParamsLib.id(marketParams);
            address morpho = IMorphoMarketV1AdapterV2(fundingAdapter).morpho();
            (uint128 totalSupplyAssets,, uint128 totalBorrowAssets,,,) = IMorphoStaticTyping(morpho).market(marketId);
            uint256 supplyAssets = IMorphoMarketV1AdapterV2(fundingAdapter).expectedSupplyAssets(Id.unwrap(marketId));
            bound = MathLib.min(
                MathLib.min(supplyAssets, totalSupplyAssets - totalBorrowAssets),
                IERC20(IMidnightAdapter(buyer).asset()).balanceOf(morpho)
            );
            blueCollateralId = keccak256(abi.encode("collateralToken", marketParams.collateralToken));
            // forge-lint: disable-next-item(unsafe-typecast) supplyAssets and allocation are well below 2**255.
            blueCollateralDrift =
                int256(supplyAssets) - int256(IMorphoMarketV1AdapterV2(fundingAdapter).allocation(marketParams));
        } else if (IMorphoVaultV1AdapterFactory(morphoVaultV1AdapterFactory).isMorphoVaultV1Adapter(fundingAdapter)) {
            bound = IERC4626(IMorphoVaultV1Adapter(fundingAdapter).morphoVaultV1()).maxWithdraw(fundingAdapter);
        } else {
            bound = type(uint256).max;
        }

        if (bound == 0 || block.timestamp >= market.maturity) return 0;

        uint256 totalAssets = IVaultV2(parentVault).firstTotalAssets();
        if (totalAssets == 0) totalAssets = IVaultV2(parentVault).totalAssets();

        bytes32[] memory marketIds = IMidnightAdapter(buyer).ids(market);
        for (uint256 i; i < marketIds.length; i++) {
            bytes32 capId = marketIds[i];
            (uint256 absCap, uint256 cap) = effectiveCap(parentVault, capId, totalAssets);
            if (absCap == 0) return 0;
            uint256 alloc = IVaultV2(parentVault).allocation(capId);
            if (capId == blueCollateralId) {
                // forge-lint: disable-next-item(unsafe-typecast) alloc and cap are well below 2**255.
                if (int256(alloc) + blueCollateralDrift > int256(cap)) return 0;
                continue;
            }
            if (alloc > cap) return 0;
            bool freed;
            for (uint256 j; j < freedIds.length; j++) {
                if (freedIds[j] == capId) {
                    freed = true;
                    break;
                }
            }
            if (!freed) bound = MathLib.min(bound, cap - alloc);
        }

        uint256 ttm = market.maturity - block.timestamp;
        uint256[] memory durations = IMidnightAdapter(buyer).durations();
        uint256 affectedDurationCount;
        while (affectedDurationCount < durations.length && durations[affectedDurationCount] <= ttm) {
            affectedDurationCount++;
        }
        if (affectedDurationCount > 0) {
            uint256[] memory durAllocations = IMidnightAdapter(buyer).durationAllocations(affectedDurationCount);
            for (uint256 i; i < affectedDurationCount; i++) {
                bytes32 durationId = keccak256(abi.encode("this/duration", buyer, durations[i]));
                (uint256 absCap, uint256 cap) = effectiveCap(parentVault, durationId, totalAssets);
                if (absCap == 0) return 0;
                uint256 alloc = durAllocations[i];
                if (alloc > cap) return 0;
                if (durations[i] > freedDurationLimit) bound = MathLib.min(bound, cap - alloc);
            }
        }

        return bound;
    }

    function effectiveCap(address parentVault, bytes32 capId, uint256 totalAssets)
        internal
        view
        returns (uint256 absCap, uint256 cap)
    {
        absCap = IVaultV2(parentVault).absoluteCap(capId);
        uint256 relCap = IVaultV2(parentVault).relativeCap(capId);
        cap = relCap == WAD ? absCap : MathLib.min(absCap, totalAssets.mulDivDown(relCap, WAD));
    }
}
