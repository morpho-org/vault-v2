// SPDX-License-Identifier: MIT
// Copyright (c) 2025 Morpho Association
pragma solidity >=0.5.0;

import {IAdapter} from "../../../interfaces/IAdapter.sol";
import {Market, Offer} from "../../../../lib/midnight/src/interfaces/IMidnight.sol";
import {IBuyCallback, ISellCallback} from "../../../../lib/midnight/src/interfaces/ICallbacks.sol";
import {IRatifier} from "../../../../lib/midnight/src/interfaces/IRatifier.sol";

struct MarketData {
    uint128 netCredit;
    /// @dev WAD-scaled simple interest rate per second earned on the net credit, so net of Midnight fees.
    uint64 netRate;
    uint40 maturity;
    uint8 index;
    /// @dev Allows selling with arbitrary loss on the market, down to minForceSellPrice, also after maturity.
    /// @dev When activated, netRate isn't reduced on losses due to selling this market.
    /// @dev When activated, buying is prevented.
    bool forceSellable;
    bool forceRemoved;
    /// @dev Minimum price of a maker or taker sale while forceSellable, per unit of sold net credit (WAD = face value).
    uint256 minForceSellPrice;
}

/// @dev This interface is used for factorizing IMidnightAdapterStaticTyping and IMidnightAdapter.
/// @dev Consider using the IMidnightAdapter interface instead of this one.
interface IMidnightAdapterBase is IAdapter, IBuyCallback, ISellCallback, IRatifier {
    /* EVENTS */

    event Constructor(
        address indexed parentVault, address indexed midnight, uint256[] durations, address enterGateFactory
    );
    event Submit(bytes4 indexed selector, bytes data, uint256 executableAt);
    event Revoke(address indexed sender, bytes4 indexed selector, bytes data);
    event Accept(bytes4 indexed selector, bytes data);
    event Abdicate(bytes4 indexed selector);
    event IncreaseTimelock(bytes4 indexed selector, uint256 newDuration);
    event DecreaseTimelock(bytes4 indexed selector, uint256 newDuration);
    event SetIsSubRatifier(address indexed sender, address indexed subRatifier, bool newIsSubRatifier);
    event SetSkimRecipient(address indexed newSkimRecipient);
    event IncreaseMinNetBuyRate(uint256 newMinNetBuyRate);
    event DecreaseMinNetBuyRate(uint256 newMinNetBuyRate);
    event IncreaseMaxTtm(uint256 newMaxTtm);
    event DecreaseMaxTtm(address indexed sender, uint256 newMaxTtm);
    event IncreaseMaxMarkets(uint256 newMaxMarkets);
    event DecreaseMaxMarkets(address indexed sender, uint256 newMaxMarkets);
    event IncreaseShortfallAllowance(uint256 newShortfallAllowance);
    event DecreaseShortfallAllowance(uint256 newShortfallAllowance);
    event IncreaseMaxNetSellRate(uint256 newMaxNetSellRate);
    event DecreaseMaxNetSellRate(uint256 newMaxNetSellRate);
    event SetMinForceSellPrice(bytes32 indexed marketId, uint256 newMinForceSellPrice);
    event SetForceSellable(bytes32 indexed marketId);
    event UnsetForceSellable(address indexed sender, bytes32 indexed marketId);
    event SetConsumed(address indexed sender, bytes32 indexed group, uint256 amount);
    event Skim(address indexed token, uint256 assets);
    event Take(address indexed sender);
    event WithdrawToVault(bytes32 indexed marketId, uint256 withdrawnAssets, uint256 newNetCredit);
    event ForceDeallocate(bytes32 indexed marketId, uint256 assets, uint256 newNetCredit);
    event ForceRemove(bytes32 indexed marketId, uint256 netCredit);
    event Buy(
        bytes32 indexed marketId, uint256 buyerAssets, uint256 boughtNetCredit, uint256 newNetCredit, uint256 newNetRate
    );
    event Sell(
        bytes32 indexed marketId,
        uint256 sellerAssets,
        uint256 soldNetCredit,
        uint256 newNetCredit,
        uint256 shortfall,
        uint256 newShortfallAllowance
    );
    event ReduceRate(bytes32 indexed marketId, uint256 newRate);

    /* ERRORS */

    error Abdicated();
    error AutomaticallyTimelocked();
    error DataAlreadyPending();
    error DataNotTimelocked();
    error DataTooLong();
    error DurationAbsoluteCapExceeded();
    error DurationRelativeCapExceeded();
    error DurationZeroAbsoluteCap();
    error TooManyDurations();
    error DurationsNotIncreasing();
    error DurationTooHigh();
    error BuyAtLoss();
    error UnauthorizedBuy();
    error BuyPostMaturity();
    error BuyTtmTooHigh();
    error IncorrectCallbackAddress();
    error IncorrectEnterGate();
    error IncorrectMaker();
    error IncorrectReceiver();
    error InvalidLength();
    error InvalidMaxMarkets();
    error MaxMarketsTooHigh();
    error MaxMarketsTooLow();
    error LoanAssetMismatch();
    error MaxTtmTooHigh();
    error MaxTtmTooLow();
    error MaxNetSellRateTooLow();
    error MaxNetSellRateTooHigh();
    error MinNetBuyRateTooLow();
    error MinNetBuyRateTooHigh();
    error NotAuthorized();
    error NotMidnight();
    error NotSelf();
    error NonEmptyCallbackData();
    error OtherSellInProgress();
    error NetBuyRateTooLow();
    error ShortfallAllowanceExceeded();
    error ShortfallTooHigh();
    error SelfAllocationOnly();
    error SellInProgress();
    error ForceSellPriceTooLow();
    error NetSellRateTooHigh();
    error SubRatifierFailed();
    error TakerHasNoShares();
    error TimelockNotDecreasing();
    error TimelockNotExpired();
    error TimelockNotIncreasing();
    error TooManyMarkets();
    error ForceRemoved();

    /* FUNCTIONS */

    function factory() external view returns (address);
    function asset() external view returns (address);
    function marketIds(uint256) external view returns (bytes32);
    function marketIdsLength() external view returns (uint256);
    /// @dev Starts at zero, blocking all new markets until a timelocked increase. The existing count may exceed it after a decrease.
    function maxMarkets() external view returns (uint256);
    function MAX_MARKETS_LIMIT() external view returns (uint256);
    function MAX_DURATIONS() external view returns (uint256);
    function midnight() external view returns (address);
    function enterGateFactory() external view returns (address);
    function adapterId() external view returns (bytes32);
    function packedDurations() external view returns (bytes32);
    function maxTtm() external view returns (uint128);
    function skimRecipient() external view returns (address);
    function minNetBuyRate() external view returns (uint128);
    function shortfallAllowance() external view returns (uint128);
    function inProgressBuyMarketId() external view returns (bytes32);
    function inProgressBuyNetCredit() external view returns (uint256);
    function inProgressBuyNetRate() external view returns (uint64);
    function admitting() external view returns (bool);
    function maxNetSellRate() external view returns (uint128);
    function timelock(bytes4 selector) external view returns (uint256);
    function abdicated(bytes4 selector) external view returns (bool);
    function executableAt(bytes memory data) external view returns (uint256);
    function multicall(bytes[] calldata data) external;
    function submit(bytes calldata data) external;
    function revoke(bytes calldata data) external;
    function increaseTimelock(bytes4 selector, uint256 newDuration) external;
    function decreaseTimelock(bytes4 selector, uint256 newDuration) external;
    function abdicate(bytes4 selector) external;
    function increaseMinNetBuyRate(uint256 newMinNetBuyRate) external;
    function decreaseMinNetBuyRate(uint256 newMinNetBuyRate) external;
    function increaseMaxTtm(uint256 newMaxTtm) external;
    function decreaseMaxTtm(uint256 newMaxTtm) external;
    /// @dev Timelocked increase, up to 250 inclusive.
    function increaseMaxMarkets(uint256 newMaxMarkets) external;
    /// @dev Curator or sentinel, immediate. May go below the existing market count, including to zero.
    function decreaseMaxMarkets(uint256 newMaxMarkets) external;
    function increaseShortfallAllowance(uint256 allowanceIncrease) external;
    function decreaseShortfallAllowance(uint256 allowanceDecrease) external;
    function increaseMaxNetSellRate(uint256 newMaxNetSellRate) external;
    function decreaseMaxNetSellRate(uint256 newMaxNetSellRate) external;
    /// @dev Curator-only and immediate in either direction.
    function setMinForceSellPrice(bytes32 marketId, uint256 newMinForceSellPrice) external;
    function setForceSellable(bytes32 marketId) external;
    function unsetForceSellable(bytes32 marketId) external;
    function isSubRatifier(address subRatifier) external view returns (bool);
    function setIsSubRatifier(address subRatifier, bool newIsSubRatifier) external;
    function setSkimRecipient(address newSkimRecipient) external;
    function skim(address token) external;
    function durations() external view returns (uint256[] memory);
    function durationsLength() external view returns (uint256);
    function durationAllocations(uint256 length) external view returns (uint256[] memory);
    function forceRemove(bytes32 marketId) external;
    function take(Offer memory offer, bytes calldata ratifierData, uint256 units, bytes calldata takerCallbackData)
        external
        returns (uint256 buyerAssets, uint256 sellerAssets);
    function setConsumed(bytes32 group, uint128 amount) external;
    function ids(Market memory market) external view returns (bytes32[] memory);
    function parentVault() external view returns (address);
}

/// @dev This interface is inherited by MidnightAdapter so that function signatures are checked by the compiler.
/// @dev Consider using the IMidnightAdapter interface instead of this one.
interface IMidnightAdapterStaticTyping is IMidnightAdapterBase {
    function marketData(bytes32 marketId)
        external
        view
        returns (
            uint128 netCredit,
            uint64 netRate,
            uint40 maturity,
            uint8 index,
            bool forceSellable,
            bool forceRemoved,
            uint256 minForceSellPrice
        );
}

/// @dev Use this interface for MidnightAdapter to have access to all the functions with the appropriate function signatures.
interface IMidnightAdapter is IMidnightAdapterBase {
    function marketData(bytes32 marketId) external view returns (MarketData memory);
}
