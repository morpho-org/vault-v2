// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association

methods {
    function canAdmit(address, address) external returns (bool) envfree;

    // Registered adapter factories are assumed to return a constant, non-reverting value for isCreated.
    function _.isCreated(address adapter) external => isCreatedGhost[calledContract][adapter] expect(bool);
}

persistent ghost mapping(address => mapping(address => bool)) isCreatedGhost;

// Check that admit reverts if and only if canAdmit is false for the caller and factory.
rule admitRevertCondition(env e, address user, address adapterFactory) {
    require e.msg.value == 0, "admit is not payable";
    bool allowed = canAdmit(e.msg.sender, adapterFactory);

    admit@withrevert(e, user, adapterFactory);

    assert lastReverted <=> !allowed;
}

// Check that once canAdmit returns true, no call can make it return false.
rule canAdmitIsPermanent(env e, method f, calldataarg args, address adapter, address adapterFactory) {
    require canAdmit(adapter, adapterFactory), "canAdmit initially holds";

    f(e, args);

    assert canAdmit(adapter, adapterFactory);
}
