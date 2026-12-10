// SPDX-License-Identifier: MIT
// Copyright (c) 2025 Morpho Association

// With optimistic_loop and loop_iter 2, longer loops preserve the relevant static-call/store ordering.
// onSell's scanning loop only calls the exempt liquidationLocked, lossFactor and updatePositionView getters, and its rate-update loop makes no external calls.
// onBuy's duration-cap calls occur after the last adapter store, so additional iterations cannot introduce a non-exempt static call between stores.

// Midnight and the enter gate contracts are in the scene only to name the selectors of the ignored static calls. They are not linked, so the calls of the adapter stay unresolved.
using Midnight as Midnight;
using IKRCompatibleEnterGateFactory as IKRCompatibleEnterGateFactory;
using IKRCompatibleEnterGate as IKRCompatibleEnterGate;

methods {
    function multicall(bytes[]) external => HAVOC_ALL DELETE;
}

// True when at least one slot was written.
persistent ghost bool storageChanged;

// True when at least one STATICCALL is executed after a storage change.
persistent ghost bool staticCallAfterStore;

// True when at least one slot is changed after a STATICCALL is executed after a storage change.
persistent ghost bool staticCallUnsafe;

hook ALL_SSTORE(uint _, uint _) {
    storageChanged = true;
    if (staticCallAfterStore) {
        staticCallUnsafe = true;
    }
}

hook ALL_TSTORE(uint _, uint _) {
    storageChanged = true;
    if (staticCallAfterStore) {
        staticCallUnsafe = true;
    }
}

// These seven static calls are assumed to not re-enter the adapter.
// updatePositionView, liquidationLocked and lossFactor: sound because they make no calls.
// why do we need it:
// - onSell reads the three of them between the store of the sold market and the stores of the reduced rates.
// - A self-funded onBuy reads liquidationLocked and updatePositionView between the stores of the bought market and the store of the funding market.
// - forceDeallocate reads updatePositionView between the writes of inForceDeallocate and admitting and the store of the net credit.
// The enter gate factory's isCreated and the enter gate's creditOpen, admitEnabled and admitterFactory: sound because they are assumed to not re-enter.
// Needed because onBuy reads them for a new market between the stores of this market and the reset of the in-progress buy.
hook STATICCALL(uint256 _, address _, uint256 _, uint256 _, uint256 _, uint256 _) uint256 _ {
    if (
        storageChanged
            && selector != sig:Midnight.updatePositionView(Midnight.Market, bytes32, address).selector
            && selector != sig:Midnight.liquidationLocked(bytes32, address).selector
            && selector != sig:Midnight.lossFactor(bytes32).selector
            && selector != sig:IKRCompatibleEnterGateFactory.isCreated(address).selector
            && selector != sig:IKRCompatibleEnterGate.creditOpen().selector
            && selector != sig:IKRCompatibleEnterGate.admitEnabled().selector
            && selector != sig:IKRCompatibleEnterGate.admitterFactory(address).selector
    ) {
        staticCallAfterStore = true;
    }
}

// Check that static calls are either before the first store or after the last store.
rule reentrancyViewSafe(method f, env e, calldataarg data) {
    require(!storageChanged && !staticCallAfterStore && !staticCallUnsafe, "set up the initial ghost state");
    f(e, data);
    assert !staticCallUnsafe;
}
