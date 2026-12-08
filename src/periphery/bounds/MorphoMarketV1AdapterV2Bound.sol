// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.28;

import {IMorpho, MarketParams, Id, Market} from "../../../lib/morpho-blue/src/interfaces/IMorpho.sol";
import {MarketParamsLib} from "../../../lib/morpho-blue/src/libraries/MarketParamsLib.sol";
import {IERC20} from "../../interfaces/IERC20.sol";
import {MathLib} from "../../libraries/MathLib.sol";
import {IMorphoMarketV1AdapterV2} from "../../adapters/interfaces/IMorphoMarketV1AdapterV2.sol";
import {IMorphoMarketV1AdapterV2Bound} from "./interfaces/IMorphoMarketV1AdapterV2Bound.sol";

/// @dev Target of the static call of MidnightAdapter.buyerAssetsBound, for buy offers funded by a MorphoMarketV1AdapterV2.
contract MorphoMarketV1AdapterV2Bound is IMorphoMarketV1AdapterV2Bound {
    /// @dev Max assets that the vault can deallocate from the market of the adapter.
    /// @dev Ignores some reasons why the bound might be smaller, such as wrong loan token, wrong irm, zero allocation...
    function buyerAssetsBound(address adapter, MarketParams memory marketParams) external view returns (uint256) {
        address morpho = IMorphoMarketV1AdapterV2(adapter).morpho();
        Id marketId = MarketParamsLib.id(marketParams);
        Market memory market = IMorpho(morpho).market(marketId);
        return MathLib.min(
            MathLib.min(
                IMorphoMarketV1AdapterV2(adapter).expectedSupplyAssets(Id.unwrap(marketId)),
                market.totalSupplyAssets - market.totalBorrowAssets
            ),
            IERC20(marketParams.loanToken).balanceOf(morpho)
        );
    }
}
