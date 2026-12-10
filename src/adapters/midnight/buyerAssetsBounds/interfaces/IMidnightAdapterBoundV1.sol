// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity >=0.8.0;

import {IBuyerAssetsBound} from "../../../../../lib/midnight/src/interfaces/ICallbacks.sol";

interface IMidnightAdapterBoundV1 is IBuyerAssetsBound {
    function morphoMarketV1AdapterV2Factory() external view returns (address);
    function morphoVaultV1AdapterFactory() external view returns (address);
}
