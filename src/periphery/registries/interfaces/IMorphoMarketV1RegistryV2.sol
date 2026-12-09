// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity >=0.8.0;

import {IAdapterRegistry} from "../../../interfaces/IAdapterRegistry.sol";

interface IMorphoMarketV1RegistryV2 is IAdapterRegistry {
    function morphoMarketV1AdapterV2Factory() external view returns (address);
}
