// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.37;

import {IMidnight, Market} from "../../../../lib/midnight/src/interfaces/IMidnight.sol";
import {IdLib} from "../../../../lib/midnight/src/libraries/IdLib.sol";
import {IMorphoStaticTyping, MarketParams, Id} from "../../../../lib/morpho-blue/src/interfaces/IMorpho.sol";
import {MarketParamsLib} from "../../../../lib/morpho-blue/src/libraries/MarketParamsLib.sol";
import {IERC20} from "../../../interfaces/IERC20.sol";
import {IERC4626} from "../../../interfaces/IERC4626.sol";
import {MathLib} from "../../../libraries/MathLib.sol";
import {IMorphoMarketV1AdapterV2} from "../../interfaces/IMorphoMarketV1AdapterV2.sol";
import {IMorphoMarketV1AdapterV2Factory} from "../../interfaces/IMorphoMarketV1AdapterV2Factory.sol";
import {IMorphoVaultV1Adapter} from "../../interfaces/IMorphoVaultV1Adapter.sol";
import {IMorphoVaultV1AdapterFactory} from "../../interfaces/IMorphoVaultV1AdapterFactory.sol";
import {IMidnightAdapter} from "../interfaces/IMidnightAdapter.sol";
import {IMidnightAdapterBoundV1} from "./interfaces/IMidnightAdapterBoundV1.sol";

/// @dev Buyer assets bound contract for MidnightAdapter buy offers.
/// @dev Bounds idle vault assets, self-funded Midnight markets on the adapter, MorphoMarketV1AdapterV2 adapters created by morphoMarketV1AdapterV2Factory, and MorphoVaultV1Adapter adapters created by morphoVaultV1AdapterFactory.
contract MidnightAdapterBoundV1 is IMidnightAdapterBoundV1 {
    address public immutable morphoMarketV1AdapterV2Factory;
    address public immutable morphoVaultV1AdapterFactory;

    constructor(address _morphoMarketV1AdapterV2Factory, address _morphoVaultV1AdapterFactory) {
        morphoMarketV1AdapterV2Factory = _morphoMarketV1AdapterV2Factory;
        morphoVaultV1AdapterFactory = _morphoVaultV1AdapterFactory;
    }

    /// @dev Max buyerAssets amount that the funding source can provide.
    /// @dev Ignores some reasons why the bound can be smaller, such as caps, wrong loan token, wrong irm, zero allocation, or force-removed market.
    /// @dev Reverts if data is not well formed.
    /// @dev Returns 0 for same-market self-funding and type(uint256).max for unrecognized funding adapters.
    function buyerAssetsBound(bytes32 id, Market calldata, address buyer, bytes calldata data)
        external
        view
        returns (uint256)
    {
        (address fundingAdapter, bytes memory fundingData) = abi.decode(data, (address, bytes));
        if (fundingAdapter == address(0)) {
            return IERC20(IMidnightAdapter(buyer).asset()).balanceOf(IMidnightAdapter(buyer).parentVault());
        }
        if (fundingAdapter == buyer) {
            Market memory fundingMarket = abi.decode(fundingData, (Market));
            bytes32 fundingMarketId = IdLib.toId(fundingMarket);
            if (fundingMarketId == id) return 0;
            address midnight = IMidnightAdapter(buyer).midnight();
            (uint128 credit,,) = IMidnight(midnight).updatePositionView(fundingMarket, fundingMarketId, buyer);
            return MathLib.min(
                MathLib.min(credit, IMidnight(midnight).withdrawable(fundingMarketId)),
                IERC20(IMidnightAdapter(buyer).asset()).balanceOf(midnight)
            );
        }
        if (IMorphoMarketV1AdapterV2Factory(morphoMarketV1AdapterV2Factory).isMorphoMarketV1AdapterV2(fundingAdapter)) {
            MarketParams memory marketParams = abi.decode(fundingData, (MarketParams));
            Id marketId = MarketParamsLib.id(marketParams);
            address morpho = IMorphoMarketV1AdapterV2(fundingAdapter).morpho();
            (uint128 totalSupplyAssets,, uint128 totalBorrowAssets,,,) = IMorphoStaticTyping(morpho).market(marketId);
            return MathLib.min(
                MathLib.min(
                    IMorphoMarketV1AdapterV2(fundingAdapter).expectedSupplyAssets(Id.unwrap(marketId)),
                    totalSupplyAssets - totalBorrowAssets
                ),
                IERC20(IMidnightAdapter(buyer).asset()).balanceOf(morpho)
            );
        }
        if (IMorphoVaultV1AdapterFactory(morphoVaultV1AdapterFactory).isMorphoVaultV1Adapter(fundingAdapter)) {
            return IERC4626(IMorphoVaultV1Adapter(fundingAdapter).morphoVaultV1()).maxWithdraw(fundingAdapter);
        }
        return type(uint256).max;
    }
}
