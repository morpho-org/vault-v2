// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association

// This file shows that the IKRCompatibleEnterGate is safe when all its adapters follow some rules in 1) and 2). It
// also proves those rules for a MidnightAdapter whose factory uses the real Midnight. This file also shows that the gate
// does not stop IKR in 3), and that the adapter only admits shareholders of its parent vault in 4).
//
// (The gate can safely add the adapter factory)
// 1) An account that the gate does not normally allow to receive credit can get credit only from an adapter that
// admitted it, and only credit that this adapter held. The steps are:
// 1. The account must be admitted to increase its credit (creditOutsideWhitelistOnlyForAdmittedAccount).
// 2. While the account is admitted, no contract other than the adapter, the gate and Midnight runs, except in a
//    static call (admittedOnlyDuringReduceOnlySaleByAdapter).
// 3. While the account is admitted, the adapter only calls take to sell to this account, without taking on debt
//    (admittedOnlyDuringReduceOnlySaleByAdapter).
// Note that the adapter cannot go into debt, otherwise it could sell to the admitted account credit that it was not whitelisted to hold.
//
// (The gate can safely add the adapter factory)
// 2) An account that can admit others is never admitted. The steps are:
// 1. Only an adapter that a registered factory created can admit (admitRevertCondition in
//    IKRCompatibleEnterGate.spec).
// 2. An adapter never authorizes another account (adapterOnlyAuthorizesItself in NetCreditMidnightAdapter.spec).
// 3. Adapters only admit accounts that authorized another account (admittedAccountAuthorizedAnotherAndHoldsShares).
//
// (The adapter can safely use the gate)
// 3) The gate does not stop IKR: if the adapter has an enter gate factory, its factory returns true to isCreated on the adapter, and the adapter lists a market on the gate, then no call to the gate fails in IKR in this market. The steps are:
// 1. If onBuy adds a market on the gate, the gate allows IKR (allEnteredMarketsAreIKRCompatible).
// 2. A gate that allows IKR continues to allow IKR (ikrGateConditionIsPermanent in IKRCompatibleEnterGate.spec).
// 3. When the gate allows IKR, no call to the gate reverts in deallocate and the gate lets the buyer in
//    (gateDoesNotStopIKR).
//
// (The gate can safely add the adapter factory)
// 4) The adapter admits an account only if, in the same call, its parent vault answers that this account holds shares
// (admittedAccountAuthorizedAnotherAndHoldsShares).

using IKRCompatibleEnterGate as IKRCompatibleEnterGate;
using Midnight as Midnight;

methods {
    function multicall(bytes[]) external => HAVOC_ALL DELETE;

    function factory() external returns (address) envfree;
    function enterGateFactory() external returns (address) envfree;
    function parentVault() external returns (address) envfree;
    function asset() external returns (address) envfree;
    function IKRCompatibleEnterGate.admitted() external returns (address) envfree;
    function IKRCompatibleEnterGate.creditOpen() external returns (bool) envfree;
    function IKRCompatibleEnterGate.admitEnabled() external returns (bool) envfree;

    function _.creditOpen() external => DISPATCHER(false);
    function _.admitEnabled() external => DISPATCHER(false);
    function _.admitterFactory(address) external => DISPATCHER(false);
    function _.admit(address, address) external => DISPATCHER(false);
    function _.unadmit() external => DISPATCHER(false);
    function _.canIncreaseCredit(address account) external with(env e) => cvlCanIncreaseCredit(calledContract, e, account) expect(bool);
    function _.creditIncreaseAllowed(address account) external => cvlSubgateAnswer(account) expect(bool);
    function _.isCreated(address account) external => createdByFactory[calledContract][account] expect(bool);
    function _.balanceOf(address account) external => tokenBalance[calledContract][account] expect(uint256);

    function _.isRatified(Midnight.Offer offer, bytes, address taker) external => cvlIsRatified(offer, taker) expect(bytes32) ALL;
    function _.onBuy(bytes32, Midnight.Market, uint256, uint256, uint256, address, bytes) external => DISPATCHER(false);

    // Required by the Tstore hook.
    function Midnight.liquidationLocked(bytes32, address) external returns (bool) => NONDET;
    function UtilsLib.tExchange(uint256, bytes32, address, bool) internal returns (bool) => NONDET;
    function UtilsLib.tGet(uint256, bytes32, address) internal returns (bool) => NONDET;

    function Midnight.touchMarket(Midnight.Market memory) internal returns (bytes32) => NONDET;
    function Midnight.isHealthy(Midnight.Market memory, bytes32, address) internal returns (bool) => NONDET;
    function Midnight.settlementFee(bytes32, uint256) internal returns (uint256) => NONDET;
    function Midnight.settlementFee(bytes32, uint256) external returns (uint256) => NONDET;
    function Midnight.toMarket(bytes32) external returns (Midnight.Market memory) => NONDET;
    function TickLib.tickToPrice(uint256) internal returns (uint256) => NONDET;
    function UtilsLib.mulDivDown(uint256, uint256, uint256) internal returns (uint256) => NONDET;
    function UtilsLib.mulDivUp(uint256, uint256, uint256) internal returns (uint256) => NONDET;
    function MathLib.mulDivDown(uint256, uint256, uint256) internal returns (uint256) => NONDET;
    function MathLib.mulDivUp(uint256, uint256, uint256) internal returns (uint256) => NONDET;

    function durationAllocations(uint256 length) internal returns (uint256[] memory) => arbitraryAllocations(length);
    function ids(MidnightAdapter.Market memory) internal returns (bytes32[] memory) => arbitraryIds();
    function IdLib.toId(MidnightAdapter.Market memory) internal returns (bytes32) => NONDET;
}

ghost mapping(address => bool) whitelistedOnSubGate;

persistent ghost mapping(address => mapping(address => bool)) createdByFactory;

persistent ghost mapping(address => bool) everAdmitterFactory;

// addressZeroCantAuthorize in Midnight Ratification.spec
persistent ghost mapping(address => bool) onlyAuthorizesItself {
    axiom onlyAuthorizesItself[0];
}

persistent ghost mapping(address => bool) wasAdmitted;

persistent ghost address admittedOnGate;

persistent ghost bool otherCodeRanWhileAdmitted;

persistent ghost mapping(address => bool) creditIncreased;

persistent ghost bool unexpectedTakeWhileAdmitted;

persistent ghost bool gateCallRevertedOrReturnedFalse;

persistent ghost bool adapterAddedAMarket;

persistent ghost mapping(address => mapping(address => uint256)) tokenBalance;

hook Sload bool registered IKRCompatibleEnterGate.admitterFactory[KEY address adapterFactory] {
    require everAdmitterFactory[adapterFactory] => registered, "admitterFactoryIsPermanent in IKRCompatibleEnterGate.spec";
    if (registered) everAdmitterFactory[adapterFactory] = true;
}

hook Sload bool authorized Midnight.isAuthorized[KEY address authorizer][KEY address account] {
    require onlyAuthorizesItself[authorizer] && account != authorizer => !authorized, "an account that only authorizes itself has no other account authorized";
}

hook Tstore IKRCompatibleEnterGate.admitted address account {
    admittedOnGate = account;
    if (account != 0) wasAdmitted[account] = true;
}

hook Sstore Midnight.position[KEY bytes32 id][KEY address account].credit uint128 newCredit (uint128 oldCredit) {
    if (newCredit > oldCredit) creditIncreased[account] = true;
}

hook CALL(uint g, address addr, uint value, uint argsOffset, uint argsLength, uint retOffset, uint retLength) uint success {
    if (executingContract == currentContract && addr == IKRCompatibleEnterGate && success == 0) gateCallRevertedOrReturnedFalse = true;
    if (
        addr != currentContract
            && addr != IKRCompatibleEnterGate
            && addr != Midnight
            && admittedOnGate != 0
    ) otherCodeRanWhileAdmitted = true;
}

hook STATICCALL(uint g, address addr, uint argsOffset, uint argsLength, uint retOffset, uint retLength) uint success {
    if (addr == IKRCompatibleEnterGate && success == 0) gateCallRevertedOrReturnedFalse = true;
}

hook Sstore currentContract.marketIds.length uint256 newLength (uint256 oldLength) {
    if (newLength > oldLength) adapterAddedAMarket = true;
}

function cvlIsRatified(Midnight.Offer offer, address taker) returns bytes32 {
    if (
        admittedOnGate != 0
            && !(offer.maker == currentContract
            && !offer.buy
            && offer.reduceOnly
            && taker == admittedOnGate)
    ) {
        unexpectedTakeWhileAdmitted = true;
    }
    bytes32 answer;
    return answer;
}

// Midnight's take asks the enter gate if the credit of the buyer can increase.
function cvlCanIncreaseCredit(address gate, env e, address account) returns bool {
    if (gate != IKRCompatibleEnterGate) {
        bool otherGateAnswer;
        return otherGateAnswer;
    } else {
        bool allowed = IKRCompatibleEnterGate.canIncreaseCredit(e, account);
        if (!allowed) gateCallRevertedOrReturnedFalse = true;
        return allowed;
    }
}

// The subgate can revert each time it is called.
function cvlSubgateAnswer(address account) returns bool {
    bool reverts;
    if (reverts) revert();
    return whitelistedOnSubGate[account];
}

function arbitraryIds() returns bytes32[] {
    bytes32[] idsArray;
    return idsArray;
}

function arbitraryAllocations(uint256 length) returns uint256[] {
    uint256[] allocations;
    require allocations.length == length, "durationAllocations returns length allocations";
    return allocations;
}

// An account not otherwise allowed to get credit must have been admitted.
rule creditOutsideWhitelistOnlyForAdmittedAccount(env e, Midnight.Offer offer, bytes ratifierData, uint256 units, address taker, address receiverIfTakerIsSeller, address takerCallback, bytes takerCallbackData, address account) {
    address admittedAccount = IKRCompatibleEnterGate.admitted();
    require offer.market.enterGate == IKRCompatibleEnterGate, "the market is on the gate";
    require !IKRCompatibleEnterGate.creditOpen(), "credit is not open";
    require !whitelistedOnSubGate[account], "account is outside the whitelist";
    require !creditIncreased[account], "setup ghost state";

    Midnight.take(e, offer, ratifierData, units, taker, receiverIfTakerIsSeller, takerCallback, takerCallbackData);

    assert creditIncreased[account] => account != 0 && account == admittedAccount;
}

rule admittedOnlyDuringReduceOnlySaleByAdapter(env e, method f, calldataarg args) {
    require IKRCompatibleEnterGate.admitted() == 0, "no account is admitted when a call to the adapter starts";
    require admittedOnGate == 0, "setup ghost state";
    require !otherCodeRanWhileAdmitted, "setup ghost state";
    require !unexpectedTakeWhileAdmitted, "setup ghost state";

    f(e, args);

    // For otherCodeRanWhileAdmitted, a strong invariant could not easily be used because DISPATCHER(false) does not check strong invariants when it havocs.
    assert !otherCodeRanWhileAdmitted;
    assert admittedOnGate == 0;

    assert !unexpectedTakeWhileAdmitted;
}

// The rule only shows that an account that doesn't authorize others on a Midnight instance cannot be admitted by an adapter that uses the same instance. Since adapters do not authorize others on any Midnight instance, they cannot be admitted by any adapter.
rule admittedAccountAuthorizedAnotherAndHoldsShares(env e, method f, calldataarg args, address account) {
    require !wasAdmitted[account], "setup ghost state";

    f(e, args);

    assert wasAdmitted[account] => !onlyAuthorizesItself[account];
    assert wasAdmitted[account] => tokenBalance[parentVault()][account] != 0;
}

rule allEnteredMarketsAreIKRCompatible(env e, bytes32 id, MidnightAdapter.Market market, uint256 buyerAssets, uint256 units, uint256 pendingFeeIncrease, address buyer, bytes data) {
    require market.enterGate == IKRCompatibleEnterGate, "the market is on the gate";
    require enterGateFactory() != 0, "the adapter has an enter gate factory";
    require !adapterAddedAMarket, "setup ghost state";

    onBuy(e, id, market, buyerAssets, units, pendingFeeIncrease, buyer, data);

    assert adapterAddedAMarket => createdByFactory[enterGateFactory()][IKRCompatibleEnterGate];
    assert adapterAddedAMarket => IKRCompatibleEnterGate.creditOpen() || (IKRCompatibleEnterGate.admitEnabled() && everAdmitterFactory[factory()]);
}

// We do not consider debt increase checks as none is made by the contracts here.
// The gate is assumed to have no other role in the sale.
rule gateDoesNotStopIKR(env e, calldataarg args) {
    bool adaptersCanAdmit = IKRCompatibleEnterGate.admitEnabled() && everAdmitterFactory[factory()];
    require enterGateFactory() != 0, "the adapter has an enter gate factory";
    require createdByFactory[enterGateFactory()][IKRCompatibleEnterGate], "the enter gate factory created the gate";
    require IKRCompatibleEnterGate.creditOpen() || adaptersCanAdmit, "the gate is open for credit or should be able to let adapters admit";
    require createdByFactory[factory()][currentContract], "the factory of the adapter created the adapter";
    require asset() != IKRCompatibleEnterGate, "the gate is not the asset, avoids misidentifying a failed ERC20 call to the gate as a gate revert";
    require !gateCallRevertedOrReturnedFalse, "setup ghost state";

    deallocate@withrevert(e, args);

    assert !gateCallRevertedOrReturnedFalse;
}
