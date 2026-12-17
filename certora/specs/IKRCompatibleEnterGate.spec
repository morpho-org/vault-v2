// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association

methods {
    function creditOpen() external returns (bool) envfree;
    function admitEnabled() external returns (bool) envfree;
    function admitterFactory(address) external returns (bool) envfree;

    // Registered adapter factories are assumed to return a constant, non-reverting value for isCreated.
    function _.isCreated(address adapter) external => isCreatedGhost[calledContract][adapter] expect(bool);
}

persistent ghost mapping(address => mapping(address => bool)) isCreatedGhost;

// Check that admit reverts if and only if admission is disabled, the factory is not registered, or the caller was not created by the factory.
rule admitRevertCondition(env e, address user, address adapterFactory) {
    require e.msg.value == 0, "admit is not payable";
    bool allowed = admitEnabled() && admitterFactory(adapterFactory) && isCreatedGhost[adapterFactory][e.msg.sender];

    admit@withrevert(e, user, adapterFactory);

    assert lastReverted <=> !allowed;
}

// Check that a registered factory stays registered.
rule admitterFactoryIsPermanent(env e, method f, calldataarg args, address adapterFactory) {
    require admitterFactory(adapterFactory), "the factory is initially registered";

    f(e, args);

    assert admitterFactory(adapterFactory);
}

// Check that once creditOpen or (admitEnabled && admitterFactory) holds, no call can make it false.
rule ikrGateConditionIsPermanent(env e, method f, calldataarg args, address adapterFactory) {
    require creditOpen() || (admitEnabled() && admitterFactory(adapterFactory)), "IKR condition initially holds";

    f(e, args);

    assert creditOpen() || (admitEnabled() && admitterFactory(adapterFactory));
}
