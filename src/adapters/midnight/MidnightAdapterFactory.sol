// SPDX-License-Identifier: MIT
// Copyright (c) 2025 Morpho Association
pragma solidity 0.8.37;

import {MidnightAdapter} from "./MidnightAdapter.sol";
import {IMidnightAdapterFactory} from "./interfaces/IMidnightAdapterFactory.sol";

contract MidnightAdapterFactory is IMidnightAdapterFactory {
    /* IMMUTABLES */

    address public immutable midnight;

    /* STORAGE */

    mapping(address account => bool) public isCreated;

    /* CONSTRUCTOR */

    constructor(address _midnight) {
        midnight = _midnight;
        emit CreateMidnightAdapterFactory(_midnight);
    }

    /* FUNCTIONS */

    /// @dev The array of capped durations must be of size <= 8, and strictly increasing. Durations must be > 0 and fit on 32 bits.
    /// @dev See the ENTER GATE section in MidnightAdapter for more details on enterGateFactory.
    /// @dev Initial maxMarkets must be between 0 and 250 inclusive. Zero blocks all new markets.
    /// @dev The salt is derived from msg.sender to prevent front-running issues. Bundles (shared msg.sender) must derive preSalt from the initiator too.
    function createMidnightAdapter(
        address parentVault,
        uint256[] calldata durations,
        address enterGateFactory,
        uint256 maxMarkets,
        bytes32 preSalt
    ) external returns (address) {
        bytes32 salt = keccak256(abi.encode(preSalt, msg.sender));
        address _midnightAdapter =
            address(new MidnightAdapter{salt: salt}(parentVault, midnight, durations, enterGateFactory, maxMarkets));
        isCreated[_midnightAdapter] = true;
        emit CreateMidnightAdapter(
            msg.sender, parentVault, durations, preSalt, _midnightAdapter, enterGateFactory, maxMarkets
        );
        return _midnightAdapter;
    }
}
