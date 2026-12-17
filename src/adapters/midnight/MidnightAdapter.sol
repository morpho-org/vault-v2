// SPDX-License-Identifier: MIT
// Copyright (c) 2025 Morpho Association
pragma solidity 0.8.37;

import {IMidnight, Offer, Market} from "../../../lib/midnight/src/interfaces/IMidnight.sol";
import {IBuyerAssetsBound} from "../../../lib/midnight/src/interfaces/ICallbacks.sol";
import {IRatifier} from "../../../lib/midnight/src/interfaces/IRatifier.sol";
import {IdLib} from "../../../lib/midnight/src/libraries/IdLib.sol";
import {CALLBACK_SUCCESS} from "../../../lib/midnight/src/libraries/ConstantsLib.sol";
import {IERC20} from "../../interfaces/IERC20.sol";
import {SafeERC20Lib} from "../../libraries/SafeERC20Lib.sol";
import {MathLib} from "../../libraries/MathLib.sol";
import {WAD} from "../../libraries/ConstantsLib.sol";
import {IVaultV2} from "../../interfaces/IVaultV2.sol";
import {IMidnightAdapterBase, IMidnightAdapterStaticTyping, MarketData} from "./interfaces/IMidnightAdapter.sol";
import {PackedDurationsLib} from "./libraries/PackedDurationsLib.sol";
import {IIKRCompatibleEnterGate} from "./gates/interfaces/IIKRCompatibleEnterGate.sol";
import {IEnterGateFactory} from "./gates/interfaces/IEnterGateFactory.sol";

/// VALUATION
/// @dev Approximates held assets by discounting the net credit of each market at a constant simple net rate until maturity.
/// @dev Amortized values of held net credit are rounded down, as in realAssets.
/// @dev Rates are rounded down on buys and sales, which can accrue some interest earlier.
/// @dev On sales with a shortfall, each market's target amortized value is rounded up so that the rate reductions cover the whole shortfall, which can also accrue some interest earlier.
/// @dev Tokens with an expensive smallest unit (e.g. WBTC, cbBTC, 2-decimal stablecoins) are not supported: rounding and 0-asset buys can accrue significant interest too early.
/// @dev Losses are immediately accounted in realAssets() minus a discount applied to the remaining interest to be earned, in proportion to the relative sizes of the loss and the adapter's position in the market hit by the loss.
/// @dev Markets with a zero loss factor use stored net credit; otherwise realAssets reads it from Midnight.
/// @dev realAssets may revert while the adapter is selling.
/// @dev The adapter's netRate values might depend on the order of operations because buys/sells' impact on netRate depends on the net credit.
/// @dev All profits the adapter realizes above the amortized value of a position (e.g., through withdrawing, selling, or force deallocating) work as donations to the vault (see VaultV2.sol).
///
/// ROLES
/// @dev The adapter must have the allocator role in its parent vault to buy.
/// @dev The adapter must have the allocator or sentinel role to sell (except through forceDeallocate) and to call forceRemove on a market with stored net credit.
/// @dev This adapter must not be used as the vault's liquidity adapter: allocate only accepts self-reported changes, so deposits would revert.
/// @dev Sub-ratifiers define which offers are authorized.
/// @dev A sentinel can revoke pending adapter changes, decrease maxTtm and maxMarkets, and unset forceSellable.
/// @dev A sentinel can increase an offer group's consumed amount (including canceling the group), remove but not add sub-ratifiers, and withdraw assets from a market to the vault through deallocate.
///
/// BUYING
/// @dev The callback data of every buy must be either:
/// - abi.encode(adapter, data, boundContract) to select where the liquidity will be deallocated; or
/// - abi.encode(address(0), "", boundContract) to pull the liquidity from the vault's idle funds; or
/// - abi.encode(address(this), abi.encode(fundingMarket), boundContract) to withdraw from a different Midnight market on the adapter.
/// @dev onBuy ignores boundContract.
/// @dev Sub-ratifiers can constrain the funding source of maker buys if needed.
/// @dev Buys on markets with many collaterals may revert due to having to open many slots for the allocations.
/// @dev Takers can call buyerAssetsBound to cap their take by the assets that the funding source can provide. It forwards the call to boundContract, or returns type(uint256).max if boundContract is address(0).
///
/// SELLING
/// @dev A sale has a shortfall when the proceeds are less than the amortized value of the sold net credit.
/// @dev A non-forceSellable shortfall reduces remaining interest proportionally across markets by decreasing their rates until the shortfall is covered, so the adapter's amortized value decreases only by the received assets.
/// @dev Shortfall absorption can increase the amortized value of the sold market and of other markets. This can create additional shortfall to absorb in future sales. Thus splitting takes of adapter sell offers in markets that could absorb a shortfall can consume more shortfallAllowance than not splitting.
/// @dev ForceSellable sales do not reduce rates; they realize shortfalls as instant losses.
/// @dev In forceSellable markets, allocators should call take directly instead of making sell offers below the amortized value. Otherwise, a depositor could pin the vault share price and force sell, unlocking withdraw liquidity at the pre-sale share price.
/// @dev A non-forceSellable sale with a shortfall reverts while another market has a sale in progress, since that market's stored net credit can be stale.
/// @dev Taker sales of few units can revert on the maxNetSellRate check even at an acceptable price: Midnight rounds their proceeds down, while the minimum proceeds are rounded up. For instance, 1 unit cannot be sold by taking below price 1. To remove a market left with such dust, make a sell offer (maker sale proceeds are rounded up), withdraw after maturity, forceDeallocate, or as a last resort set the market forceSellable.
/// @dev Bad debt that is visible in onSell is applied before the shortfall.
/// @dev This includes bad debt realized during the sale (e.g. in the buyer callback), which then overvalues the market by at most the shortfall right after the sale, and by zero at maturity.
///
/// FORCE DEALLOCATE
/// @dev The caller must be the taker, or be authorized by the taker on Midnight.
/// @dev The taker must hold at least 1 share of the parent vault and can then forceDeallocate as much as the penalty allows.
/// @dev The taker must have authorized the adapter on Midnight, since the adapter takes its own sell offer on behalf of the taker.
///
/// ALLOCATOR GUARDRAILS
/// @dev minNetBuyRate, maxNetSellRate, shortfallAllowance and minNetForceSellPrice help the curator set guardrails for allocators.
/// @dev Relaxing minNetBuyRate, maxNetSellRate or shortfallAllowance is timelocked, but these timelocks are not hard guarantees on future interest for depositors.
/// @dev Setting minNetForceSellPrice is curator-only and immediate in either direction.
/// @dev These timelocks are not needed for the adapter to be non-custodial.
/// @dev Sales in forceSellable markets ignore maxNetSellRate and shortfallAllowance, and are bounded by minNetForceSellPrice instead.
/// @dev If minNetBuyRate < maxNetSellRate, allocators can lose / steal the future interest by buying high, selling low but above the amortized value (without any shortfall allowance).
///
/// CAPS
/// @dev Relative caps are relative to the vault's firstTotalAssets (see VaultV2).
/// @dev For each position, its net credit counts toward caps, but only its amortized value counts toward the vault's total assets.
/// @dev When trading between adapters of the same vault, caps can be transiently exceeded and make the trade revert.
///
/// DURATION CAPS
/// @dev Durations can be used to cap the amount of credit above specific TTMs.
/// @dev The caps of a duration are the vault's caps of the id keccak256(abi.encode("this/duration", adapter, duration)).
/// @dev A position counts toward every duration <= its current remaining time to maturity.
/// @dev The vault does not store duration allocations. On each buy, the adapter recomputes the affected allocations with durationAllocations and enforces the caps.
/// @dev The adapter checks these caps against the stored net credit, which is an upper bound of the exposure at each check.
/// @dev Unlike the vault's ids, duration ids do not require a non-zero allocation on deallocation.
/// @dev A duration of 0 can effectively always be used, through adapterId, since it means capping all Midnight markets.
///
/// ENTER GATE
/// @dev During forceDeallocate, the adapter can admit the taker in the market's enter gate, and it clears that admission from its own buyer callback, before Midnight transfers the loan token.
/// @dev With enterGateFactory set, the adapter can only enter gated markets whose gate was created by enterGateFactory and either has creditOpen set to true, or has admission enabled and lists the adapter's factory in admitterFactory.
/// @dev enterGateFactory must either be address(0), in which case the adapter accepts all enter gates, or IKRCompatibleEnterGateFactory, in which case the adapter may only enter gated markets that allow in-kind redemptions.
///
/// TIMELOCKS
/// @dev Before adding the adapter to the vault, its timelocks must be properly set and no unsafe actions may be pending.
/// @dev To preserve the vault's non-custodial guarantees, increaseMaxMarkets, increaseMaxTtm, setForceSellable and forceRemove must be timelocked long enough for depositors to exit.
/// @dev The timelocks work as in VaultV2, except submit caps data at 68 bytes, so the note about revoking submissions with large padding does not apply.
///
/// TOKEN REQUIREMENTS
/// @dev The loan token must satisfy the token requirements of VaultV2 and of Midnight. It must also not re-enter the adapter or the vault on transfer, transferFrom, or approve.
/// @dev Unusable with tokens that revert on such a sequence: approve(..., 0); approve(..., type(uint256).max).
contract MidnightAdapter is IMidnightAdapterStaticTyping {
    using MathLib for uint256;
    using MathLib for uint40;
    using PackedDurationsLib for bytes32;

    /* CONSTANTS */

    uint256 public constant MAX_MAX_MARKETS = 256;
    uint256 public constant MAX_DURATIONS = 8;

    /* IMMUTABLES */

    address public immutable factory;
    address public immutable asset;
    address public immutable parentVault;
    address public immutable midnight;
    address public immutable enterGateFactory;
    bytes32 public immutable adapterId;
    /// @dev Sorted in ascending order.
    bytes32 public immutable packedDurations;
    uint256 public immutable durationsLength;

    /* TRANSIENT STORAGE */

    /// @dev Set to true during forceDeallocate's take, cleared in the buy callback.
    bool public transient inForceDeallocate;
    /// @dev Set to true after admitting the taker of forceDeallocate's take, cleared in the buy callback.
    bool public transient admitting;
    /// @dev Pre-buy net credit and net rate of the market being bought, used by realAssets during onBuy's enter gate checks and interest accrual.
    bytes32 public transient inProgressBuyMarketId;
    uint256 public transient inProgressBuyNetCredit;
    uint64 public transient inProgressBuyNetRate;

    /* TIMELOCKS STORAGE */

    mapping(bytes4 selector => uint256) public timelock;
    mapping(bytes4 selector => bool) public abdicated;
    mapping(bytes data => uint256) public executableAt;

    /* ADAPTER STORAGE */

    address public skimRecipient;
    mapping(address subRatifier => bool) public isSubRatifier;

    bytes32[] public marketIds;
    /// @dev Net credit last reported to the vault's caps.
    mapping(bytes32 marketId => MarketData) public marketData;

    /// @dev Only limits entering new markets, so marketIds.length can exceed it after a decrease. Fillable with dust takes.
    uint256 public maxMarkets;
    uint128 public maxTtm;
    /// @dev Minimum net rate implied by a maker or taker buy, relative to the paid assets (WAD-scaled, per second).
    uint128 public minNetBuyRate;
    /// @dev Maximum net rate implied by a maker or taker sale, relative to the received assets (WAD-scaled, per second).
    /// @dev Sale proceeds are measured after settlement fees, so taker sales at price 1 can fail this check.
    /// @dev Superseded by minNetForceSellPrice for forceSellable markets.
    uint128 public maxNetSellRate;
    /// @dev Total shortfall that sales can still incur. Each sale with a shortfall consumes it.
    /// @dev Rounding target amortized values up and rates down can reduce interest by slightly more than the shortfall consumed.
    /// @dev Superseded by minNetForceSellPrice for forceSellable markets.
    uint128 public shortfallAllowance;

    /* CONSTRUCTOR */

    constructor(address _parentVault, address _midnight, uint256[] memory _durations, address _enterGateFactory) {
        factory = msg.sender;
        asset = IVaultV2(_parentVault).asset();
        parentVault = _parentVault;
        midnight = _midnight;
        enterGateFactory = _enterGateFactory;
        IMidnight(_midnight).setIsAuthorized(address(this), true, address(this));
        adapterId = keccak256(abi.encode("this", address(this)));

        require(_durations.length <= MAX_DURATIONS, TooManyDurations());
        uint256 previousDuration;
        for (uint256 i = 0; i < _durations.length; i++) {
            require(_durations[i] > previousDuration, DurationsNotIncreasing());
            require(_durations[i] <= type(uint32).max, DurationTooHigh());
            previousDuration = _durations[i];
        }
        packedDurations = PackedDurationsLib.pack(_durations);
        durationsLength = _durations.length;
        emit Constructor(_parentVault, _midnight, _durations, _enterGateFactory);
    }

    /* MULTICALL */

    /// @dev Useful for EOAs to batch curator and allocator calls.
    /// @dev Does not return anything, because accounts who would use the return data would be contracts, which can do the multicall themselves.
    function multicall(bytes[] calldata data) external {
        for (uint256 i = 0; i < data.length; i++) {
            (bool success, bytes memory returnData) = address(this).delegatecall(data[i]);
            if (!success) {
                assembly ("memory-safe") {
                    revert(add(32, returnData), mload(returnData))
                }
            }
        }
    }

    /* TIMELOCK FUNCTIONS */

    /// @dev Will revert if the timelock value is type(uint256).max or any value that overflows when added to the block timestamp.
    function submit(bytes calldata data) external {
        require(isCurator(msg.sender), NotAuthorized());
        // 68 bytes = 4-byte selector + two 32-byte arguments for increaseTimelock/decreaseTimelock.
        require(data.length <= 68, DataTooLong());
        require(executableAt[data] == 0, DataAlreadyPending());

        // forge-lint: disable-next-item(unsafe-typecast) we explicitly want only the first bytes4.
        bytes4 selector = bytes4(data);
        // forge-lint: disable-next-item(unsafe-typecast) we explicitly want only the second bytes4.
        uint256 _timelock = selector == IMidnightAdapterBase.decreaseTimelock.selector
            ? timelock[bytes4(data[4:8])]
            : timelock[selector];
        uint256 _executableAt = block.timestamp + _timelock;
        executableAt[data] = _executableAt;
        emit Submit(selector, data, _executableAt);
    }

    function timelocked() internal {
        // forge-lint: disable-next-item(unsafe-typecast) we explicitly want only the first bytes4.
        bytes4 selector = bytes4(msg.data);
        uint256 _executableAt = executableAt[msg.data];
        require(_executableAt != 0, DataNotTimelocked());
        require(block.timestamp >= _executableAt, TimelockNotExpired());
        require(!abdicated[selector], Abdicated());
        executableAt[msg.data] = 0;
        emit Accept(selector, msg.data);
    }

    function revoke(bytes calldata data) external {
        require(isCurator(msg.sender) || isSentinel(msg.sender), NotAuthorized());
        require(executableAt[data] != 0, DataNotTimelocked());
        executableAt[data] = 0;
        // forge-lint: disable-next-item(unsafe-typecast) we explicitly want only the first bytes4.
        bytes4 selector = bytes4(data);
        emit Revoke(msg.sender, selector, data);
    }

    /// @dev This function requires great caution because it can irreversibly disable submit for a selector.
    /// @dev Existing pending operations submitted before increasing a timelock can still be executed at the initial executableAt.
    function increaseTimelock(bytes4 selector, uint256 newDuration) external {
        timelocked();
        require(selector != IMidnightAdapterBase.decreaseTimelock.selector, AutomaticallyTimelocked());
        require(newDuration >= timelock[selector], TimelockNotIncreasing());

        timelock[selector] = newDuration;
        emit IncreaseTimelock(selector, newDuration);
    }

    function decreaseTimelock(bytes4 selector, uint256 newDuration) external {
        timelocked();
        require(selector != IMidnightAdapterBase.decreaseTimelock.selector, AutomaticallyTimelocked());
        require(newDuration <= timelock[selector], TimelockNotDecreasing());

        timelock[selector] = newDuration;
        emit DecreaseTimelock(selector, newDuration);
    }

    /// @dev This function requires great caution because it will irreversibly disable execution of a selector.
    /// @dev Existing pending operations submitted before abdicating can not be executed either.
    function abdicate(bytes4 selector) external {
        timelocked();
        abdicated[selector] = true;
        emit Abdicate(selector);
    }

    /* CURATOR SETTINGS */

    function increaseMaxMarkets(uint256 newMaxMarkets) external {
        timelocked();
        require(newMaxMarkets >= maxMarkets, MaxMarketsNotIncreasing());
        require(newMaxMarkets <= MAX_MAX_MARKETS, InvalidMaxMarkets());
        maxMarkets = newMaxMarkets;
        emit IncreaseMaxMarkets(newMaxMarkets);
    }

    /// @dev May go below the existing market count.
    function decreaseMaxMarkets(uint256 newMaxMarkets) external {
        require(isCurator(msg.sender) || isSentinel(msg.sender), NotAuthorized());
        require(newMaxMarkets <= maxMarkets, MaxMarketsNotDecreasing());
        maxMarkets = newMaxMarkets;
        emit DecreaseMaxMarkets(msg.sender, newMaxMarkets);
    }

    function increaseMaxTtm(uint256 newMaxTtm) external {
        timelocked();
        require(newMaxTtm >= maxTtm, MaxTtmTooLow());
        maxTtm = newMaxTtm.toUint128();
        emit IncreaseMaxTtm(newMaxTtm);
    }

    function decreaseMaxTtm(uint256 newMaxTtm) external {
        require(isCurator(msg.sender) || isSentinel(msg.sender), NotAuthorized());
        require(newMaxTtm <= maxTtm, MaxTtmTooHigh());
        maxTtm = newMaxTtm.toUint128();
        emit DecreaseMaxTtm(msg.sender, newMaxTtm);
    }

    /// @dev When submitting setForceSellable, it's recommended to put the cap of at least one of the market's ids (e.g. the caps of the id of a broken collateral) to zero, to avoid buys in the market before it becomes force sellable or after unsetForceSellable.
    /// @dev It is also recommended to set minNetForceSellPrice before setForceSellable becomes executable: anyone can then execute it, and minNetForceSellPrice is 0 until set.
    function setForceSellable(bytes32 marketId) external {
        timelocked();
        marketData[marketId].forceSellable = true;
        emit SetForceSellable(marketId);
    }

    /// @dev Sentinels can call this but it does not strictly decrease risk as it may allow buying into it.
    function unsetForceSellable(bytes32 marketId) external {
        require(isCurator(msg.sender) || isSentinel(msg.sender), NotAuthorized());
        marketData[marketId].forceSellable = false;
        emit UnsetForceSellable(msg.sender, marketId);
    }

    function setSkimRecipient(address newSkimRecipient) external {
        timelocked();
        skimRecipient = newSkimRecipient;
        emit SetSkimRecipient(newSkimRecipient);
    }

    function increaseMinNetBuyRate(uint256 newMinNetBuyRate) external {
        require(isCurator(msg.sender), NotAuthorized());
        require(newMinNetBuyRate >= minNetBuyRate, MinNetBuyRateTooLow());
        minNetBuyRate = newMinNetBuyRate.toUint128();
        emit IncreaseMinNetBuyRate(newMinNetBuyRate);
    }

    function decreaseMinNetBuyRate(uint256 newMinNetBuyRate) external {
        timelocked();
        require(newMinNetBuyRate <= minNetBuyRate, MinNetBuyRateTooHigh());
        minNetBuyRate = newMinNetBuyRate.toUint128();
        emit DecreaseMinNetBuyRate(newMinNetBuyRate);
    }

    function increaseShortfallAllowance(uint256 allowanceIncrease) external {
        timelocked();
        uint128 newShortfallAllowance = (shortfallAllowance + allowanceIncrease).toUint128();
        shortfallAllowance = newShortfallAllowance;
        emit IncreaseShortfallAllowance(newShortfallAllowance);
    }

    /// @dev Floors at zero so that a sale consuming allowance cannot cause a decrease to revert.
    function decreaseShortfallAllowance(uint256 allowanceDecrease) external {
        require(isCurator(msg.sender), NotAuthorized());
        uint128 newShortfallAllowance = uint256(shortfallAllowance).zeroFloorSub(allowanceDecrease).toUint128();
        shortfallAllowance = newShortfallAllowance;
        emit DecreaseShortfallAllowance(newShortfallAllowance);
    }

    function increaseMaxNetSellRate(uint256 newMaxNetSellRate) external {
        timelocked();
        require(newMaxNetSellRate >= maxNetSellRate, MaxNetSellRateTooLow());
        maxNetSellRate = newMaxNetSellRate.toUint128();
        emit IncreaseMaxNetSellRate(newMaxNetSellRate);
    }

    function decreaseMaxNetSellRate(uint256 newMaxNetSellRate) external {
        require(isCurator(msg.sender), NotAuthorized());
        require(newMaxNetSellRate <= maxNetSellRate, MaxNetSellRateTooHigh());
        maxNetSellRate = newMaxNetSellRate.toUint128();
        emit DecreaseMaxNetSellRate(newMaxNetSellRate);
    }

    function setMinNetForceSellPrice(bytes32 marketId, uint256 newMinNetForceSellPrice) external {
        require(isCurator(msg.sender), NotAuthorized());
        marketData[marketId].minNetForceSellPrice = newMinNetForceSellPrice;
        emit SetMinNetForceSellPrice(marketId, newMinNetForceSellPrice);
    }

    /* ALLOCATOR FUNCTIONS */

    function setConsumed(bytes32 group, uint128 amount) external {
        require(isAllocator(msg.sender) || isSentinel(msg.sender), NotAuthorized());
        IMidnight(midnight).setConsumed(group, amount, address(this));
        emit SetConsumed(msg.sender, group, amount);
    }

    function setIsSubRatifier(address subRatifier, bool newIsSubRatifier) external {
        require(isAllocator(msg.sender) || (!newIsSubRatifier && isSentinel(msg.sender)), NotAuthorized());
        isSubRatifier[subRatifier] = newIsSubRatifier;
        emit SetIsSubRatifier(msg.sender, subRatifier, newIsSubRatifier);
    }

    /* OPERATIONS */

    /// @dev Returns buyerAssets and sellerAssets.
    function take(Offer memory offer, bytes calldata ratifierData, uint256 units, bytes calldata takerCallbackData)
        external
        returns (uint256 buyerAssets, uint256 sellerAssets)
    {
        require(isAllocator(msg.sender), NotAuthorized());
        require(offer.market.loanToken == asset, LoanAssetMismatch());
        require(!liquidationLocked(IdLib.toId(offer.market)), SellInProgress());
        emit Take(msg.sender);
        return IMidnight(midnight)
            .take(
                offer,
                ratifierData,
                units,
                address(this),
                offer.buy ? address(this) : address(0),
                address(this),
                takerCallbackData
            );
    }

    /// @dev Irreversibly removes a market without moving its Midnight credit.
    /// @dev Buys, withdrawals, sales and force deallocations of the market then revert.
    /// @dev When submitting forceRemove, it's recommended to put the cap of at least one of the market's ids (e.g. the caps of the id of a broken collateral) to zero, to avoid allocators buying in the market just before it is force removed.
    function forceRemove(bytes32 marketId) external {
        timelocked();
        MarketData storage _marketData = marketData[marketId];
        uint256 oldNetCredit = _marketData.netCredit;
        _marketData.netCredit = 0;
        _marketData.forceRemoved = true;
        emit ForceRemove(marketId, oldNetCredit);
        if (oldNetCredit > 0) {
            removeMarket(marketId);
            Market memory market = IMidnight(midnight).toMarket(marketId);
            // forge-lint: disable-next-item(unsafe-typecast) net credit fits in uint128.
            IVaultV2(parentVault).deallocate(address(this), abi.encode(ids(market), -int256(oldNetCredit)), 0);
        }
    }

    /// @dev Skims the adapter's balance of `token` and sends it to `skimRecipient`.
    /// @dev This is useful to handle rewards that the adapter has earned.
    function skim(address token) external {
        require(msg.sender == skimRecipient, NotAuthorized());
        uint256 balance = IERC20(token).balanceOf(address(this));
        SafeERC20Lib.safeTransfer(token, skimRecipient, balance);
        emit Skim(token, balance);
    }

    /* VAULT INTERFACE */

    /// @dev Called by this adapter from a buy callback to update the vault's allocations.
    /// @dev Returns the bought market's ids and the change in the adapter's net credit in this market.
    function allocate(bytes memory data, uint256, bytes4, address sender)
        external
        view
        returns (bytes32[] memory, int256)
    {
        require(msg.sender == parentVault, NotAuthorized());
        require(sender == address(this), SelfAllocationOnly());
        returnExactBytes(data);
    }

    /// @dev Called by anyone through forceDeallocate. The adapter sells `assets` units of credit of the given market to the given taker for `assets` plus the settlement fee, paid by the sender.
    /// @dev The sender might not get the price they expected if the settlement fee or the continuous fee was just changed. A smart-contract can be used to perform atomic price checks.
    /// @dev If the market's enter gate comes from enterGateFactory and creditOpen is false, the adapter temporarily admits the taker in it during this sale.
    /// @dev Called by an allocator or sentinel through deallocate: withdraws `assets` from the given market (`abi.encode(market)`) to the vault.
    /// @dev Called by this adapter through the vault from a sell callback, a self-funded buy callback, or forceRemove: `data` is already ABI-encoded `(bytes32[] ids, int256 change)`.
    /// @dev Returns the market's ids and the change in the adapter's net credit in this market.
    function deallocate(bytes calldata data, uint256 assets, bytes4 selector, address sender)
        external
        returns (bytes32[] memory, int256)
    {
        require(msg.sender == parentVault, NotAuthorized());
        SafeERC20Lib.forceApproveMax(asset, parentVault);
        if (selector == IVaultV2.forceDeallocate.selector) {
            (Market memory market, address taker) = abi.decode(data, (Market, address));
            require(taker == sender || IMidnight(midnight).isAuthorized(taker, sender), NotAuthorized());
            require(IVaultV2(parentVault).balanceOf(taker) > 0, TakerHasNoShares());
            require(market.loanToken == asset, LoanAssetMismatch());
            bytes32 marketId = IdLib.toId(market);
            require(!liquidationLocked(marketId), SellInProgress());
            MarketData storage _marketData = marketData[marketId];
            require(!_marketData.forceRemoved, ForceRemoved());
            Offer memory offer = Offer({
                market: market,
                buy: false,
                maker: address(this),
                start: 0,
                expiry: type(uint256).max,
                tick: 0,
                group: bytes32(0),
                callback: address(0),
                callbackData: hex"",
                receiverIfMakerIsSeller: address(this),
                ratifier: address(this),
                reduceOnly: true,
                maxUnits: 0,
                maxAssets: type(uint128).max,
                continuousFeeCap: type(uint256).max
            });
            uint256 settlementFeeAssets = assets.mulDivUp(
                IMidnight(midnight).settlementFee(marketId, market.maturity.zeroFloorSub(block.timestamp)), WAD
            );
            SafeERC20Lib.safeTransferFrom(asset, sender, address(this), assets + settlementFeeAssets);
            if (
                market.enterGate != address(0) && enterGateFactory != address(0)
                    && IEnterGateFactory(enterGateFactory).isCreated(market.enterGate)
                    && !IIKRCompatibleEnterGate(market.enterGate).creditOpen()
            ) {
                // forge-lint: disable-next-item(reentrancy-no-eth) admit must not reenter.
                IIKRCompatibleEnterGate(market.enterGate).admit(taker, factory);
                admitting = true;
            }
            inForceDeallocate = true;
            // Skip onSell since we are already in a deallocate call.
            // Use onBuy to unadmit the buyer before Midnight transfers the loan token.
            // forge-lint: disable-next-item(reentrancy-no-eth) during forceDeallocate, onBuy clears transient state, calls unadmit if the taker was admitted, and refreshes the Midnight allowance.
            IMidnight(midnight).take(offer, hex"", assets, taker, address(0), address(this), hex"");

            uint128 newNetCredit = currentNetCredit(marketId);
            uint256 oldNetCredit = _marketData.netCredit;
            _marketData.netCredit = newNetCredit;
            if (newNetCredit == 0 && oldNetCredit > 0) removeMarket(marketId);
            emit ForceDeallocate(marketId, assets, newNetCredit);
            // forge-lint: disable-next-item(unsafe-typecast) both net credit values fit in uint128.
            return (ids(market), int256(uint256(newNetCredit)) - int256(oldNetCredit));
        } else if (sender != address(this)) {
            return withdrawToVault(abi.decode(data, (Market)), assets);
        } else {
            returnExactBytes(data);
        }
    }

    /* MIDNIGHT CALLBACKS */

    /// @dev Returns the result of the sub-ratifier selected in ratifierData, except while the adapter takes its own offer through forceDeallocate.
    function isRatified(Offer memory offer, bytes calldata ratifierData, address taker)
        external
        view
        returns (bytes32)
    {
        if (inForceDeallocate) return CALLBACK_SUCCESS;
        require(!liquidationLocked(IdLib.toId(offer.market)), SellInProgress());
        // Gates, RCF threshold, collaterals and durations will be checked in onBuy.
        require(offer.market.midnight == midnight, NotMidnight());
        require(offer.market.loanToken == asset, LoanAssetMismatch());
        require(offer.maker == address(this), IncorrectMaker());
        require(offer.callback == address(this), IncorrectCallbackAddress());
        // For buy offers, Midnight enforces receiverIfMakerIsSeller == address(0).
        require(offer.buy || offer.receiverIfMakerIsSeller == address(this), IncorrectReceiver());
        require(offer.buy || offer.reduceOnly, SellNotReduceOnly());

        (address subRatifier, bytes memory subRatifierData) = abi.decode(ratifierData, (address, bytes));
        require(isSubRatifier[subRatifier], SubRatifierNotSet());
        return IRatifier(subRatifier).isRatified(offer, subRatifierData, taker);
    }

    /// @dev Can revert on extremely high rates.
    function onBuy(
        bytes32 id,
        Market memory market,
        uint256 buyerAssets,
        uint256 units,
        uint256 pendingFeeIncrease,
        address buyer,
        bytes calldata data
    ) external returns (bytes32) {
        require(msg.sender == midnight, NotMidnight());
        if (inForceDeallocate) {
            // Clear the ratifier bypass and the admission before Midnight transfers the loan token.
            inForceDeallocate = false;
            if (admitting) {
                admitting = false;
                IIKRCompatibleEnterGate(market.enterGate).unadmit();
            }
        } else {
            require(buyer == address(this), NotSelf());
            require(block.timestamp < market.maturity, BuyPostMaturity());
            uint256 ttm = market.maturity - block.timestamp;
            require(ttm <= maxTtm, BuyTtmTooHigh());
            MarketData storage _marketData = marketData[id];
            require(!_marketData.forceRemoved, ForceRemoved());
            require(!_marketData.forceSellable, UnauthorizedBuy());
            uint256 boughtNetCredit = units - pendingFeeIncrease;
            require(boughtNetCredit >= buyerAssets, BuyAtLoss());
            require((boughtNetCredit - buyerAssets) * WAD >= minNetBuyRate * ttm * buyerAssets, NetBuyRateTooLow());

            uint128 newNetCredit = currentNetCredit(id);
            uint256 oldNetCredit = _marketData.netCredit;
            uint64 oldNetRate = _marketData.netRate;
            _marketData.netCredit = newNetCredit;
            if (newNetCredit > 0) {
                uint256 amortizedValue =
                    (newNetCredit - boughtNetCredit).mulDivDown(WAD, WAD + oldNetRate * ttm) + buyerAssets;
                // Can revert if pre-buy amortized credit and buyerAssets are both 0.
                _marketData.netRate = (newNetCredit - amortizedValue).mulDivDown(WAD, amortizedValue * ttm).toUint64();
                if (oldNetCredit == 0) {
                    require(marketIds.length < maxMarkets, TooManyMarkets());
                    _marketData.maturity = market.maturity.toUint40();
                    // forge-lint: disable-next-item(unsafe-typecast) marketIds.length < maxMarkets <= MAX_MAX_MARKETS == 256.
                    _marketData.index = uint8(marketIds.length);
                    marketIds.push(id);
                }
            } else if (oldNetCredit > 0) {
                removeMarket(id);
            }

            emit Buy(id, buyerAssets, boughtNetCredit, _marketData.netCredit, _marketData.netRate);

            (inProgressBuyMarketId, inProgressBuyNetCredit, inProgressBuyNetRate) =
            (id, newNetCredit - boughtNetCredit, oldNetRate);

            if (newNetCredit > 0 && oldNetCredit == 0) {
                require(
                    market.enterGate == address(0) || enterGateFactory == address(0)
                        || (IEnterGateFactory(enterGateFactory).isCreated(market.enterGate)
                            && (IIKRCompatibleEnterGate(market.enterGate).creditOpen()
                                || (IIKRCompatibleEnterGate(market.enterGate).admitEnabled()
                                    && IIKRCompatibleEnterGate(market.enterGate).admitterFactory(factory)))),
                    IncorrectEnterGate()
                );
            }

            // forge-lint: disable-next-item(reentrancy-no-eth) accrueInterest only calls view functions of adapters.
            IVaultV2(parentVault).accrueInterest();
            (inProgressBuyMarketId, inProgressBuyNetCredit, inProgressBuyNetRate) = (bytes32(0), 0, 0);

            // The last argument is used in buyerAssetsBound.
            (address fundingAdapter, bytes memory fundingData,) = abi.decode(data, (address, bytes, address));
            if (fundingAdapter == address(this)) {
                Market memory fundingMarket = abi.decode(fundingData, (Market));
                require(IdLib.toId(fundingMarket) != id, SameMarketFunding());
                (bytes32[] memory _ids, int256 change) = withdrawToVault(fundingMarket, buyerAssets);
                IVaultV2(parentVault).deallocate(address(this), abi.encode(_ids, change), buyerAssets);
            } else if (fundingAdapter != address(0)) {
                IVaultV2(parentVault).deallocate(fundingAdapter, fundingData, buyerAssets);
            }

            // Only durations up to the bought market's time to maturity can have their allocation increased.
            uint256 affectedDurationCount;
            while (affectedDurationCount < durationsLength && packedDurations.get(affectedDurationCount) <= ttm) {
                affectedDurationCount++;
            }
            uint256[] memory allocations = durationAllocations(affectedDurationCount);
            uint256 totalAssets = IVaultV2(parentVault).firstTotalAssets();
            for (uint256 i; i < affectedDurationCount; i++) {
                bytes32 durationId = keccak256(abi.encode("this/duration", address(this), packedDurations.get(i)));
                uint256 absoluteCap = IVaultV2(parentVault).absoluteCap(durationId);
                require(absoluteCap > 0, DurationZeroAbsoluteCap());
                require(allocations[i] <= absoluteCap, DurationAbsoluteCapExceeded());
                uint256 relativeCap = IVaultV2(parentVault).relativeCap(durationId);
                require(
                    relativeCap == WAD || allocations[i] <= totalAssets.mulDivDown(relativeCap, WAD),
                    DurationRelativeCapExceeded()
                );
            }

            // forge-lint: disable-next-item(unsafe-typecast) both net credit values fit in uint128.
            IVaultV2(parentVault)
                .allocate(
                    address(this),
                    abi.encode(ids(market), int256(uint256(newNetCredit)) - int256(oldNetCredit)),
                    buyerAssets
                );
        }
        SafeERC20Lib.forceApproveMax(asset, midnight);
        return CALLBACK_SUCCESS;
    }

    function onSell(
        bytes32 id,
        Market memory market,
        uint256 sellerAssets,
        uint256 units,
        uint256 pendingFeeDecrease,
        address seller,
        address,
        bytes calldata data
    ) external returns (bytes32) {
        require(msg.sender == midnight, NotMidnight());
        require(seller == address(this), NotSelf());
        require(data.length == 0, NonEmptyCallbackData());
        MarketData storage _marketData = marketData[id];
        require(!_marketData.forceRemoved, ForceRemoved());

        uint128 newNetCredit = currentNetCredit(id);
        uint256 soldNetCredit = units - pendingFeeDecrease;
        uint256 oldNetCredit = _marketData.netCredit;
        _marketData.netCredit = newNetCredit;
        uint256 absorbedShortfall;
        if (_marketData.forceSellable) {
            require(
                sellerAssets >= soldNetCredit.mulDivUp(_marketData.minNetForceSellPrice, WAD), ForceSellNetPriceTooLow()
            );
        } else {
            uint256 ttm = market.maturity.zeroFloorSub(block.timestamp);
            require(sellerAssets >= soldNetCredit.mulDivUp(WAD, WAD + maxNetSellRate * ttm), NetSellRateTooHigh());
            uint256 soldAmortizedValue = (newNetCredit + soldNetCredit).mulDivDown(WAD, WAD + _marketData.netRate * ttm)
                - uint256(newNetCredit).mulDivDown(WAD, WAD + _marketData.netRate * ttm);
            absorbedShortfall = soldAmortizedValue.zeroFloorSub(sellerAssets);
            if (absorbedShortfall > 0) {
                require(absorbedShortfall <= shortfallAllowance, ShortfallAllowanceExceeded());
                shortfallAllowance -= absorbedShortfall.toUint128();
                uint256 length = marketIds.length;
                uint256[] memory netCredits = new uint256[](length);
                uint256[] memory amortizedValues = new uint256[](length);
                uint256 totalInterest;
                for (uint256 i; i < length; i++) {
                    bytes32 otherMarketId = marketIdAt(i);
                    MarketData storage otherMarketData = marketData[otherMarketId];
                    require(otherMarketId == id || !liquidationLocked(otherMarketId), OtherSellInProgress());
                    uint256 netCredit = IMidnight(midnight).lossFactor(otherMarketId) == 0
                        ? otherMarketData.netCredit
                        : currentNetCredit(otherMarketId);
                    uint256 amortizedValue = netCredit.mulDivDown(
                        WAD, WAD + otherMarketData.netRate * otherMarketData.maturity.zeroFloorSub(block.timestamp)
                    );
                    netCredits[i] = netCredit;
                    amortizedValues[i] = amortizedValue;
                    totalInterest += netCredit - amortizedValue;
                }
                require(absorbedShortfall <= totalInterest, ShortfallTooHigh());
                uint256 realizedShortfall;
                for (uint256 i; i < length; i++) {
                    uint256 netCredit = netCredits[i];
                    uint256 amortizedValue = amortizedValues[i];
                    if (netCredit == amortizedValue) continue;
                    uint256 targetAmortizedValue =
                        amortizedValue + absorbedShortfall.mulDivUp(netCredit - amortizedValue, totalInterest);
                    bytes32 otherMarketId = marketIdAt(i);
                    MarketData storage otherMarketData = marketData[otherMarketId];
                    uint256 otherTtm = otherMarketData.maturity.zeroFloorSub(block.timestamp);
                    uint64 newRate =
                        (netCredit - targetAmortizedValue).mulDivDown(WAD, targetAmortizedValue * otherTtm).toUint64();
                    otherMarketData.netRate = newRate;
                    emit ReduceRate(otherMarketId, newRate);
                    realizedShortfall += netCredit.mulDivDown(WAD, WAD + newRate * otherTtm) - amortizedValue;
                    // Stop once the shortfall is realized, leaving the rates of the remaining markets unchanged.
                    // The market where the loop stops still takes its full proportional share, so it can absorb more than the remaining shortfall.
                    if (realizedShortfall >= absorbedShortfall) break;
                }
            }
        }

        if (newNetCredit == 0 && oldNetCredit > 0) removeMarket(id);
        emit Sell(id, sellerAssets, soldNetCredit, newNetCredit, absorbedShortfall, shortfallAllowance);
        // forge-lint: disable-next-item(unsafe-typecast) both net credit values fit in uint128.
        IVaultV2(parentVault)
            .deallocate(
                address(this),
                abi.encode(ids(market), int256(uint256(newNetCredit)) - int256(oldNetCredit)),
                sellerAssets
            );
        return CALLBACK_SUCCESS;
    }

    /* INTERNAL FUNCTIONS */

    function isCurator(address account) internal view returns (bool) {
        return account == IVaultV2(parentVault).curator();
    }

    function isSentinel(address account) internal view returns (bool) {
        return IVaultV2(parentVault).isSentinel(account);
    }

    function isAllocator(address account) internal view returns (bool) {
        return IVaultV2(parentVault).isAllocator(account);
    }

    /// @dev Withdraws `withdrawnAssets` credit from `market` to this adapter, updates stored market state, and returns the market's ids and net credit change for the vault to pull `withdrawnAssets`.
    /// @dev Can be called with `withdrawnAssets == 0` to synchronize `marketData` after a loss.
    function withdrawToVault(Market memory market, uint256 withdrawnAssets)
        internal
        returns (bytes32[] memory, int256)
    {
        require(market.loanToken == asset, LoanAssetMismatch());
        bytes32 marketId = IdLib.toId(market);
        require(!liquidationLocked(marketId), SellInProgress());
        MarketData storage _marketData = marketData[marketId];
        require(!_marketData.forceRemoved, ForceRemoved());

        // forge-lint: disable-next-item(reentrancy-no-eth) withdraw does not reenter.
        IMidnight(midnight).withdraw(market, withdrawnAssets, address(this), address(this));

        uint128 newNetCredit = currentNetCredit(marketId);
        uint256 oldNetCredit = _marketData.netCredit;
        _marketData.netCredit = newNetCredit;
        if (newNetCredit == 0 && oldNetCredit > 0) removeMarket(marketId);
        emit WithdrawToVault(marketId, withdrawnAssets, newNetCredit);
        // forge-lint: disable-next-item(unsafe-typecast) both net credit values fit in uint128.
        return (ids(market), int256(uint256(newNetCredit)) - int256(oldNetCredit));
    }

    /// @dev Ends the external call, returning data without ABI encoding.
    function returnExactBytes(bytes memory data) internal pure {
        assembly ("memory-safe") {
            return(add(data, 32), mload(data))
        }
    }

    /// @dev Returns the adapter's net credit position in marketId.
    /// @dev It does not change with time, so any market struct with maturity 0 will work.
    function currentNetCredit(bytes32 marketId) internal view returns (uint128) {
        Market memory dummyMarket;
        (uint128 credit, uint128 pendingFee,) =
            IMidnight(midnight).updatePositionView(dummyMarket, marketId, address(this));
        return credit - pendingFee;
    }

    /// @dev Returns whether the adapter is the seller of a take in progress in marketId.
    function liquidationLocked(bytes32 marketId) internal view returns (bool) {
        return IMidnight(midnight).liquidationLocked(marketId, address(this));
    }

    /// @dev Returns marketIds[i] without the bounds check. Assumes i < marketIds.length.
    function marketIdAt(uint256 i) internal view returns (bytes32 marketId) {
        assembly ("memory-safe") {
            mstore(0, marketIds.slot)
            marketId := sload(add(keccak256(0, 32), i))
        }
    }

    function removeMarket(bytes32 marketId) internal {
        MarketData storage _marketData = marketData[marketId];
        bytes32 lastMarketId = marketIds[marketIds.length - 1];
        marketIds[_marketData.index] = lastMarketId;
        marketData[lastMarketId].index = _marketData.index;
        marketIds.pop();
        _marketData.netRate = 0;
        _marketData.maturity = 0;
        _marketData.index = 0;
    }

    /* VIEWS */

    /// @dev Returns the number of markets with a non-zero stored net credit.
    function marketIdsLength() external view returns (uint256) {
        return marketIds.length;
    }

    /// @dev Returns the ids that the vault caps for the market: the adapter, the family (collateral params, RCF threshold, liquidator gate and enter gate), and each collateral token.
    /// @dev The family id ignores maturity and market.midnight, so markets differing only by maturity or Midnight instance can share caps.
    /// @dev Regardless of id caps, adapters that use IKRCompatibleEnterGateFactory as enterGateFactory will only enter ungated markets or markets with gates that allow in-kind redemptions.
    function ids(Market memory market) public view returns (bytes32[] memory) {
        bytes32[] memory idsArray = new bytes32[](2 + market.collateralParams.length);

        uint256 j;
        idsArray[j++] = adapterId;
        idsArray[j++] = keccak256(
            abi.encode(
                "collateralParams/rcfThreshold/liquidatorGate/enterGate",
                market.collateralParams,
                market.rcfThreshold,
                market.liquidatorGate,
                market.enterGate
            )
        );
        for (uint256 i = 0; i < market.collateralParams.length; i++) {
            idsArray[j++] = keccak256(abi.encode("collateralToken", market.collateralParams[i].token));
        }

        return idsArray;
    }

    /// @dev Returns the durations that can be capped.
    function durations() external view returns (uint256[] memory) {
        return packedDurations.unpack(durationsLength);
    }

    /// @dev Returns, for the first length durations, the stored net credit of markets with at least that duration left to maturity.
    function durationAllocations(uint256 length) public view returns (uint256[] memory) {
        require(length <= durationsLength, InvalidLength());
        uint256[] memory allocations = new uint256[](length);
        if (length == 0) return allocations;
        for (uint256 i; i < marketIds.length; i++) {
            MarketData storage _marketData = marketData[marketIdAt(i)];
            uint256 ttm = _marketData.maturity.zeroFloorSub(block.timestamp);
            uint256 bucket;
            for (; bucket < length; bucket++) {
                if (packedDurations.get(bucket) > ttm) break;
            }
            if (bucket > 0) allocations[bucket - 1] += _marketData.netCredit;
        }
        for (uint256 j = length - 1; j > 0; j--) {
            allocations[j - 1] += allocations[j];
        }
        return allocations;
    }

    /// @dev Returns the sum over markets of the net credit discounted at the market's rate until maturity.
    function realAssets() external view returns (uint256) {
        uint256 assets;
        for (uint256 i = 0; i < marketIds.length; i++) {
            bytes32 marketId = marketIdAt(i);
            MarketData storage _marketData = marketData[marketId];
            uint128 storedNetCredit = _marketData.netCredit;
            uint64 netRate;
            uint40 maturity = _marketData.maturity;
            uint256 netCredit;
            if (marketId == inProgressBuyMarketId) {
                (netCredit, netRate) = (inProgressBuyNetCredit, inProgressBuyNetRate);
            } else if (IMidnight(midnight).lossFactor(marketId) == 0) {
                netCredit = storedNetCredit;
                netRate = _marketData.netRate;
            } else {
                require(!liquidationLocked(marketId), OtherSellInProgress());
                netCredit = currentNetCredit(marketId);
                netRate = _marketData.netRate;
            }
            // Cannot overflow: numerator (uint128 * WAD) and denominator (WAD + uint64 * uint40) are << 2^256.
            // Each iteration adds at most netCredit (uint128) and there are at most MAX_MAX_MARKETS additions, so assets does not overflow either.
            unchecked {
                assets += netCredit * WAD / (WAD + netRate * maturity.zeroFloorSub(block.timestamp));
            }
        }
        return assets;
    }

    /// @dev Max buyerAssets amount that the funding source can handle.
    /// @dev Takers receive the amount to take per offer from the routing layer. But the routing layer is asynchronous/offchain, and might not be up to date on the chain's latest state. To counter this, takers can query atomically this function to cap their take.
    /// @dev Forwards the call to the bound contract encoded as the third argument of data, with this adapter as buyer.
    /// @dev Returns type(uint256).max if the bound contract is address(0).
    /// @dev Reverts if data is not well formed.
    function buyerAssetsBound(bytes32 id, Market memory market, address, bytes calldata data)
        external
        view
        returns (uint256)
    {
        (,, address boundContract) = abi.decode(data, (address, bytes, address));
        return boundContract == address(0)
            ? type(uint256).max
            : IBuyerAssetsBound(boundContract).buyerAssetsBound(id, market, address(this), data);
    }
}
