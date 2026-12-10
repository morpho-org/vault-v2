// SPDX-License-Identifier: MIT
// Copyright (c) 2025 Morpho Association
pragma solidity ^0.8.0;

import "../lib/forge-std/src/Test.sol";
import {Vm} from "../lib/forge-std/src/Vm.sol";
import {MidnightAdapterFactory} from "../src/adapters/midnight/MidnightAdapterFactory.sol";
import {MidnightAdapter} from "../src/adapters/midnight/MidnightAdapter.sol";
import {ERC20Mock} from "./mocks/ERC20Mock.sol";
import {newTokenOfType} from "./mocks/TokenMocks.sol";
import {SafeERC20Lib} from "../src/libraries/SafeERC20Lib.sol";
import {OracleMock} from "../lib/morpho-blue/test/mocks/OracleMock.sol";
import {VaultV2Mock} from "./mocks/VaultV2Mock.sol";
import {AdapterMock} from "./mocks/AdapterMock.sol";
import {IERC20} from "../src/interfaces/IERC20.sol";
import {ERC4626Mock} from "./mocks/ERC4626Mock.sol";
import {ERC4626} from "../lib/metamorpho/lib/openzeppelin-contracts/contracts/token/ERC20/extensions/ERC4626.sol";
import {IAdapter} from "../src/interfaces/IAdapter.sol";
import {IMorphoVaultV1AdapterFactory} from "../src/adapters/interfaces/IMorphoVaultV1AdapterFactory.sol";
import {IBuyerAssetsBound} from "../lib/midnight/src/interfaces/ICallbacks.sol";
import {
    IMidnightAdapterBoundV1
} from "../src/adapters/midnight/buyerAssetsBounds/interfaces/IMidnightAdapterBoundV1.sol";
import {
    IMidnightAdapter,
    IMidnightAdapterBase,
    MarketData
} from "../src/adapters/midnight/interfaces/IMidnightAdapter.sol";
import {
    IMidnightAdapterPriceRatifierV1
} from "../src/adapters/midnight/ratifiers/interfaces/IMidnightAdapterPriceRatifierV1.sol";
import {IVaultV2} from "../src/interfaces/IVaultV2.sol";
import {IVaultV2Factory} from "../src/interfaces/IVaultV2Factory.sol";
import {ISendSharesGate} from "../src/interfaces/IGate.sol";
import {ErrorsLib} from "../src/libraries/ErrorsLib.sol";
import {IMidnightAdapterFactory} from "../src/adapters/midnight/interfaces/IMidnightAdapterFactory.sol";
import {MathLib} from "../src/libraries/MathLib.sol";
import {WAD} from "../src/libraries/ConstantsLib.sol";
import {IMidnight, Offer, Market, CollateralParams} from "../lib/midnight/src/interfaces/IMidnight.sol";
import {HashLib} from "../lib/midnight/src/ratifiers/libraries/HashLib.sol";
import {TickLib, MAX_TICK} from "../lib/midnight/src/libraries/TickLib.sol";
import {IdLib} from "../lib/midnight/src/libraries/IdLib.sol";
import {stdStorage, StdStorage} from "../lib/forge-std/src/Test.sol";
import {ORACLE_PRICE_SCALE} from "../lib/morpho-blue/src/libraries/ConstantsLib.sol";
import {
    CALLBACK_SUCCESS,
    DEFAULT_TICK_SPACING,
    MAX_CONTINUOUS_FEE,
    MAX_SETTLEMENT_FEE_0_DAYS,
    CBP
} from "../lib/midnight/src/libraries/ConstantsLib.sol";
import {TakeAmountsLib} from "../lib/midnight/src/periphery/libraries/TakeAmountsLib.sol";
import {IKRCompatibleEnterGate} from "../src/adapters/midnight/gates/IKRCompatibleEnterGate.sol";
import {IKRCompatibleEnterGateFactory} from "../src/adapters/midnight/gates/IKRCompatibleEnterGateFactory.sol";
import {IIKRCompatibleEnterGate} from "../src/adapters/midnight/gates/interfaces/IIKRCompatibleEnterGate.sol";
import {IWhitelistReceiveSharesGate} from "../src/periphery/gates/interfaces/IWhitelistReceiveSharesGate.sol";
import {EnterGateMock} from "./mocks/EnterGateMock.sol";
import {IWhitelistEnterSubGate} from "../src/adapters/midnight/gates/interfaces/IWhitelistEnterSubGate.sol";
import {IEnterSubGate} from "../src/adapters/midnight/gates/interfaces/IEnterSubGate.sol";

contract ExtraAssetsAdapter is IAdapter {
    uint256 public realAssets;

    function setRealAssets(uint256 newRealAssets) external {
        realAssets = newRealAssets;
    }

    function allocate(bytes memory, uint256, bytes4, address) external pure returns (bytes32[] memory, int256) {
        return (new bytes32[](0), 0);
    }

    function deallocate(bytes memory, uint256, bytes4, address) external pure returns (bytes32[] memory, int256) {
        return (new bytes32[](0), 0);
    }
}

contract NestedWithdrawAdapter is IAdapter {
    VaultV2Mock internal immutable vault;
    IAdapter internal immutable targetAdapter;
    Market internal market;
    uint256 internal immutable nestedAssets;

    constructor(VaultV2Mock vault_, IAdapter targetAdapter_, Market memory market_, uint256 nestedAssets_) {
        vault = vault_;
        targetAdapter = targetAdapter_;
        market = market_;
        nestedAssets = nestedAssets_;
        SafeERC20Lib.safeApprove(address(vault_.asset()), address(vault_), type(uint256).max);
    }

    function allocate(bytes memory, uint256, bytes4, address) external pure returns (bytes32[] memory, int256) {
        return (new bytes32[](0), 0);
    }

    function deallocate(bytes memory, uint256, bytes4, address) external returns (bytes32[] memory, int256) {
        require(msg.sender == address(vault));
        vault.deallocate(address(targetAdapter), abi.encode(market), nestedAssets);
        return (new bytes32[](0), 0);
    }

    function realAssets() external pure returns (uint256) {
        return 0;
    }
}

/// @notice Returns a value other than CALLBACK_SUCCESS.
contract GarbageSubRatifier {
    function isRatified(Offer memory, bytes memory, address) external pure returns (bytes32) {
        return bytes32(uint256(1));
    }
}

contract SaleCallback {
    struct Action {
        address target;
        bytes data;
        bytes4 expectedRevert;
    }

    address internal immutable midnight;
    Action[] internal actions;

    constructor(address midnight_, address token, address vault) {
        midnight = midnight_;
        SafeERC20Lib.safeApprove(token, midnight_, type(uint256).max);
        SafeERC20Lib.safeApprove(token, vault, type(uint256).max);
        IMidnight(midnight_).setIsAuthorized(msg.sender, true, address(this));
    }

    function push(address target, bytes memory data, bytes4 expectedRevert) external {
        actions.push(Action(target, data, expectedRevert));
    }

    function onBuy(bytes32, Market memory, uint256, uint256, uint256, address, bytes memory)
        external
        returns (bytes32)
    {
        require(msg.sender == midnight);
        for (uint256 i; i < actions.length; i++) {
            Action storage action = actions[i];
            (bool success, bytes memory result) = action.target.call(action.data);
            if (action.expectedRevert == bytes4(0)) {
                if (!success) {
                    assembly ("memory-safe") {
                        revert(add(result, 32), mload(result))
                    }
                }
            } else {
                require(!success, "expected callback action to revert");
                require(result.length >= 4 && bytes4(result) == action.expectedRevert, "wrong callback revert");
            }
        }
        return CALLBACK_SUCCESS;
    }
}

/// @notice Loan token with a transferFrom hook. Once armed, its first transferFrom tries to buy credit in another market for a given buyer.
contract HookedToken is ERC20Mock {
    IMidnight internal immutable midnight;
    bytes internal attackData;
    bool public attackAttempted;
    bytes4 public attackRevert;

    constructor(address midnight_, address token) ERC20Mock(18) {
        midnight = IMidnight(midnight_);
        SafeERC20Lib.safeApprove(token, midnight_, type(uint256).max);
    }

    function setAttack(bytes memory data) external {
        attackData = data;
    }

    function transferFrom(address from, address to, uint256 value) public override returns (bool) {
        if (attackData.length > 0 && !attackAttempted) {
            attackAttempted = true;
            (Offer memory sellOffer, uint256 units, address buyer) = abi.decode(attackData, (Offer, uint256, address));
            try midnight.take(sellOffer, "", units, buyer, address(0), address(0), "") {}
            catch (bytes memory reason) {
                attackRevert = bytes4(reason);
            }
        }
        return super.transferFrom(from, to, value);
    }
}

contract ExtraDataBoundMock is IBuyerAssetsBound {
    error WrongBuyer(address buyer);

    function buyerAssetsBound(bytes32, Market calldata, address buyer, bytes calldata data)
        external
        pure
        returns (uint256)
    {
        (,,, bytes memory extraData) = abi.decode(data, (address, address, bytes, bytes));
        (address expectedBuyer, uint256 cap) = abi.decode(extraData, (address, uint256));
        require(buyer == expectedBuyer, WrongBuyer(buyer));
        return cap;
    }
}

contract MidnightAdapterTest is Test {
    using stdStorage for StdStorage;
    using MathLib for uint256;

    IMidnight internal midnight;
    IMidnightAdapterFactory internal factory;
    IMidnightAdapter internal adapter;
    IMorphoVaultV1AdapterFactory internal vaultV1AdapterFactory;
    IMidnightAdapterBoundV1 internal boundV1;
    IMidnightAdapterPriceRatifierV1 internal priceRatifier;
    VaultV2Mock internal parentVault;
    IVaultV2 internal realVault;
    IERC20 internal loanToken;
    IERC20 internal rewardToken;
    uint256 internal loanTokenType;
    address internal owner;
    address internal curator;
    address internal signerAllocator;
    address internal taker;
    address internal recipient;
    address internal tradingFeeRecipient = makeAddr("tradingFeeRecipient");
    CollateralParams[] internal storedCollaterals;
    CollateralParams[] internal storedSingleCollateral;
    ExtraAssetsAdapter internal extraAssetsAdapter;

    Offer storedOffer;

    uint256 internal constant MIN_TEST_ASSETS = 10;
    uint256 internal constant MAX_TEST_ASSETS = 1e24;

    uint256[] internal allDurations = [1 days, 7 days, 30 days, 90 days, 180 days];
    uint256 internal discountTick = TickLib.priceToTick(0.95e18, DEFAULT_TICK_SPACING);

    function setUp() public virtual {
        vm.setEvmVersion("osaka");
        owner = makeAddr("owner");
        curator = makeAddr("curator");
        signerAllocator = makeAddr("signerAllocator");

        recipient = makeAddr("recipient");
        taker = makeAddr("taker");

        // Deployed from the artifact so the test unit does not compile Midnight (see foundry.toml).
        midnight = IMidnight(deployCode("Midnight.sol:Midnight"));
        midnight.enableLltv(1e18);
        midnight.enableLiquidationCursor(0.25e18);
        midnight.setFeeSetter(address(this));

        loanTokenType = vm.envOr("TOKEN_TYPE", uint256(0));
        loanToken = newTokenOfType(loanTokenType, 18);
        rewardToken = IERC20(address(new ERC20Mock(18)));

        parentVault = new VaultV2Mock(address(loanToken), owner, curator, signerAllocator, address(0));

        factory = new MidnightAdapterFactory(address(midnight));
        adapter =
            IMidnightAdapter(factory.createMidnightAdapter(address(parentVault), allDurations, address(0), bytes32(0)));
        address blueAdapterFactory = deployCode(
            "out/MorphoMarketV1AdapterV2Factory.sol/MorphoMarketV1AdapterV2Factory.json",
            abi.encode(address(0), address(0))
        );
        vaultV1AdapterFactory =
            IMorphoVaultV1AdapterFactory(deployCode("MorphoVaultV1AdapterFactory.sol:MorphoVaultV1AdapterFactory"));
        boundV1 = IMidnightAdapterBoundV1(
            deployCode(
                "MidnightAdapterBoundV1.sol:MidnightAdapterBoundV1",
                abi.encode(blueAdapterFactory, address(vaultV1AdapterFactory))
            )
        );
        disableDurationCaps(adapter);
        setUpMaxTtm(type(uint32).max);
        setUpMaxMarkets(adapter, adapter.MAX_MAX_MARKETS());
        // Sales below face value are blocked by default. Tests of the limit itself set it back.
        setMaxNetSellRate(type(uint64).max);
        // Sales with a shortfall are blocked by default. Tests of the limit itself set it back.
        setShortfallAllowance(type(uint128).max);

        priceRatifier = IMidnightAdapterPriceRatifierV1(
            deployCode("MidnightAdapterPriceRatifierV1.sol:MidnightAdapterPriceRatifierV1")
        );
        addSubRatifier(adapter, address(priceRatifier));

        address collToken0 = address(new ERC20Mock(18));
        address collToken1 = address(new ERC20Mock(18));
        address oracle0 = address(new OracleMock());
        address oracle1 = address(new OracleMock());

        // Ensure collateral tokens are sorted ascending by address
        if (collToken0 > collToken1) {
            (collToken0, collToken1) = (collToken1, collToken0);
            (oracle0, oracle1) = (oracle1, oracle0);
        }

        storedCollaterals.push(
            CollateralParams({token: collToken0, lltv: 1e18, liquidationCursor: 0.25e18, oracle: oracle0})
        );
        storedCollaterals.push(
            CollateralParams({token: collToken1, lltv: 1e18, liquidationCursor: 0.25e18, oracle: oracle1})
        );

        OracleMock(storedCollaterals[0].oracle).setPrice(ORACLE_PRICE_SCALE);
        OracleMock(storedCollaterals[1].oracle).setPrice(ORACLE_PRICE_SCALE);

        storedSingleCollateral.push(storedCollaterals[0]);

        uint256 maturity = vm.getBlockTimestamp() + 200;
        storedOffer = Offer({
            market: Market({
                chainId: block.chainid,
                midnight: address(midnight),
                loanToken: address(loanToken),
                collateralParams: storedCollaterals,
                maturity: maturity,
                rcfThreshold: 0,
                enterGate: address(0),
                liquidatorGate: address(0)
            }),
            buy: true,
            maker: address(adapter),
            start: vm.getBlockTimestamp(),
            expiry: maturity,
            tick: MAX_TICK,
            group: bytes32(0),
            callback: address(adapter),
            callbackData: abi.encode(address(0), address(0), bytes("")),
            receiverIfMakerIsSeller: address(0),
            ratifier: address(adapter),
            reduceOnly: false,
            maxUnits: 0,
            maxAssets: 0,
            continuousFeeCap: type(uint256).max
        });

        deal(address(loanToken), address(parentVault), 1_000_000e18);

        vm.startPrank(taker);
        IERC20(storedCollaterals[0].token).approve(address(midnight), type(uint256).max);
        IERC20(storedCollaterals[1].token).approve(address(midnight), type(uint256).max);
        deal(storedCollaterals[0].token, taker, 1_000e18);
        deal(storedCollaterals[1].token, taker, 1_000e18);
        SafeERC20Lib.safeApprove(address(loanToken), address(midnight), type(uint256).max);
        midnight.setIsAuthorized(address(this), true, taker);
        vm.stopPrank();

        IERC20(storedCollaterals[0].token).approve(address(midnight), type(uint256).max);
        IERC20(storedCollaterals[1].token).approve(address(midnight), type(uint256).max);
        deal(storedCollaterals[0].token, address(this), 1_000_000e18);
        deal(storedCollaterals[1].token, address(this), 1_000_000e18);

        // The test contract is the forceDeallocate caller: the adapter takes on its behalf and pulls the payment from it.
        midnight.setIsAuthorized(address(adapter), true, address(this));
        SafeERC20Lib.safeApprove(address(loanToken), address(adapter), type(uint256).max);
        parentVault.setBalanceOf(address(this), 1);

        extraAssetsAdapter = new ExtraAssetsAdapter();
        address[] memory _adapters = new address[](2);
        _adapters[0] = address(adapter);
        _adapters[1] = address(extraAssetsAdapter);
        parentVault.setAdapters(_adapters);
        parentVault.setAdaptersLength(2);
    }

    /* EMPTY ADAPTER */

    function testEmptyAdapter() public {
        assertEq(adapter.realAssets(), 0, "realAssets");
        assertEq(adapter.marketIdsLength(), 0, "marketIdsLength");
        assertEq(adapter.maxMarkets(), 256, "maxMarkets");
        assertEq(adapter.MAX_DURATIONS(), 8, "MAX_DURATIONS");
        skip(100);
        assertEq(adapter.realAssets(), 0, "realAssets after time passes");
    }

    /* GETTERS */

    function testGetEmptyData(bytes32 marketId) public view {
        MarketData memory marketData = adapter.marketData(marketId);
        assertEq(marketData.netCredit, 0, "market netCredit");
        assertEq(marketData.netRate, 0, "rate");
        assertEq(marketData.maturity, 0, "maturity");
        assertEq(marketData.index, 0, "index");
        assertEq(midnight.lossFactor(marketId), 0, "no bad debt");
        assertFalse(marketData.forceSellable, "forceSellable");
        assertFalse(marketData.forceRemoved, "forceRemoved");
    }

    function testGetMarketData() public {
        Offer memory first = buy(1 days, 1e18);
        uint256 balanceBefore = loanToken.balanceOf(address(parentVault));
        Offer memory second = buy(7 days, 1e18, discountTick);
        uint256 paidAssets = balanceBefore - loanToken.balanceOf(address(parentVault));

        MarketData memory marketData = adapter.marketData(_marketId(second.market));
        assertEq(marketData.netCredit, second.maxUnits, "netCredit");
        assertEq(marketData.netRate, (second.maxUnits - paidAssets) * 1e18 / (paidAssets * 7 days), "rate");
        assertEq(marketData.maturity, second.market.maturity, "maturity");
        assertEq(marketData.index, 1, "index");

        sell(first.market, 1e18);
        assertEq(adapter.marketData(_marketId(second.market)).index, 0, "updated index");
    }

    /* TIMELOCKS */

    function testSubmit(address caller) public {
        vm.assume(caller != curator);
        bytes memory data = abi.encodeCall(IMidnightAdapterBase.setSkimRecipient, (recipient));

        vm.prank(caller);
        vm.expectRevert(IMidnightAdapterBase.NotAuthorized.selector);
        adapter.submit(data);

        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.Submit(IMidnightAdapterBase.setSkimRecipient.selector, data, block.timestamp);
        vm.prank(curator);
        adapter.submit(data);
        assertEq(adapter.executableAt(data), block.timestamp, "executableAt");

        vm.prank(curator);
        vm.expectRevert(IMidnightAdapterBase.DataAlreadyPending.selector);
        adapter.submit(data);
    }

    function testSubmitDataTooLong(bytes memory padding) public {
        vm.assume(padding.length > 0);
        bytes memory data =
            bytes.concat(abi.encodeCall(IMidnightAdapterBase.increaseTimelock, (bytes4(0), 1 days)), padding);

        vm.prank(curator);
        vm.expectRevert(IMidnightAdapterBase.DataTooLong.selector);
        adapter.submit(data);
    }

    function testSubmitMaxDataLength() public {
        bytes memory data = abi.encodeCall(IMidnightAdapterBase.increaseTimelock, (bytes4(0), 1 days));
        assertEq(data.length, 68, "length");

        vm.prank(curator);
        adapter.submit(data);
        assertEq(adapter.executableAt(data), block.timestamp, "executableAt");
    }

    function testRevoke(address caller) public {
        address sentinel = makeAddr("timelockSentinel");
        stdstore.target(address(parentVault)).sig("isSentinel(address)").with_key(sentinel).checked_write(true);
        vm.assume(caller != curator && !parentVault.isSentinel(caller));
        bytes memory data = abi.encodeCall(IMidnightAdapterBase.setSkimRecipient, (recipient));

        vm.prank(sentinel);
        vm.expectRevert(IMidnightAdapterBase.DataNotTimelocked.selector);
        adapter.revoke(data);

        vm.prank(curator);
        adapter.submit(data);

        vm.prank(caller);
        vm.expectRevert(IMidnightAdapterBase.NotAuthorized.selector);
        adapter.revoke(data);

        uint256 snapshot = vm.snapshotState();
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.Revoke(curator, IMidnightAdapterBase.setSkimRecipient.selector, data);
        vm.prank(curator);
        adapter.revoke(data);
        assertEq(adapter.executableAt(data), 0, "revoked by curator");

        vm.revertToStateAndDelete(snapshot);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.Revoke(sentinel, IMidnightAdapterBase.setSkimRecipient.selector, data);
        vm.prank(sentinel);
        adapter.revoke(data);
        assertEq(adapter.executableAt(data), 0, "revoked by sentinel");
    }

    function testIncreaseAndDecreaseTimelock(uint256 oldDuration, uint256 newDuration) public {
        oldDuration = bound(oldDuration, 1, 3650 days);
        newDuration = bound(newDuration, 0, oldDuration);
        bytes4 selector = IMidnightAdapterBase.setSkimRecipient.selector;

        bytes memory increaseData = abi.encodeCall(IMidnightAdapterBase.increaseTimelock, (selector, oldDuration));
        vm.prank(curator);
        adapter.submit(increaseData);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.Accept(IMidnightAdapterBase.increaseTimelock.selector, increaseData);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.IncreaseTimelock(selector, oldDuration);
        adapter.increaseTimelock(selector, oldDuration);
        assertEq(adapter.timelock(selector), oldDuration, "increased timelock");

        bytes memory invalidIncreaseData =
            abi.encodeCall(IMidnightAdapterBase.increaseTimelock, (selector, oldDuration - 1));
        vm.prank(curator);
        adapter.submit(invalidIncreaseData);
        vm.expectRevert(IMidnightAdapterBase.TimelockNotIncreasing.selector);
        adapter.increaseTimelock(selector, oldDuration - 1);

        bytes memory invalidDecreaseData =
            abi.encodeCall(IMidnightAdapterBase.decreaseTimelock, (selector, oldDuration + 1));
        vm.prank(curator);
        adapter.submit(invalidDecreaseData);
        assertEq(adapter.executableAt(invalidDecreaseData), block.timestamp + oldDuration, "invalid decrease delay");
        skip(oldDuration);
        vm.expectRevert(IMidnightAdapterBase.TimelockNotDecreasing.selector);
        adapter.decreaseTimelock(selector, oldDuration + 1);

        bytes memory decreaseData = abi.encodeCall(IMidnightAdapterBase.decreaseTimelock, (selector, newDuration));
        vm.prank(curator);
        adapter.submit(decreaseData);
        assertEq(adapter.executableAt(decreaseData), vm.getBlockTimestamp() + oldDuration, "decrease delay");
        skip(oldDuration);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.Accept(IMidnightAdapterBase.decreaseTimelock.selector, decreaseData);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.DecreaseTimelock(selector, newDuration);
        adapter.decreaseTimelock(selector, newDuration);
        assertEq(adapter.timelock(selector), newDuration, "decreased timelock");
    }

    function testCannotSetDecreaseTimelock() public {
        bytes4 selector = IMidnightAdapterBase.decreaseTimelock.selector;
        bytes memory increaseData = abi.encodeCall(IMidnightAdapterBase.increaseTimelock, (selector, 1 days));
        vm.prank(curator);
        adapter.submit(increaseData);
        vm.expectRevert(IMidnightAdapterBase.AutomaticallyTimelocked.selector);
        adapter.increaseTimelock(selector, 1 days);

        bytes memory decreaseData = abi.encodeCall(IMidnightAdapterBase.decreaseTimelock, (selector, 0));
        vm.prank(curator);
        adapter.submit(decreaseData);
        vm.expectRevert(IMidnightAdapterBase.AutomaticallyTimelocked.selector);
        adapter.decreaseTimelock(selector, 0);

        assertEq(adapter.timelock(selector), 0, "decreaseTimelock timelock");
    }

    function testTimelockedCall(uint256 duration) public {
        duration = bound(duration, 1, 3650 days);
        submitTimelock(IMidnightAdapterBase.setSkimRecipient.selector, duration);

        bytes memory data = abi.encodeCall(IMidnightAdapterBase.setSkimRecipient, (recipient));
        vm.prank(curator);
        adapter.submit(data);

        skip(duration - 1);
        vm.expectRevert(IMidnightAdapterBase.TimelockNotExpired.selector);
        adapter.setSkimRecipient(recipient);

        skip(1);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.Accept(IMidnightAdapterBase.setSkimRecipient.selector, data);
        adapter.setSkimRecipient(recipient);
        assertEq(adapter.skimRecipient(), recipient, "skimRecipient");
        assertEq(adapter.executableAt(data), 0, "executableAt");

        vm.expectRevert(IMidnightAdapterBase.DataNotTimelocked.selector);
        adapter.setSkimRecipient(recipient);
    }

    function testAbdicate() public {
        bytes4 selector = IMidnightAdapterBase.setSkimRecipient.selector;
        vm.expectRevert(IMidnightAdapterBase.DataNotTimelocked.selector);
        adapter.abdicate(selector);

        bytes memory abdicateData = abi.encodeCall(IMidnightAdapterBase.abdicate, (selector));
        vm.prank(curator);
        adapter.submit(abdicateData);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.Accept(IMidnightAdapterBase.abdicate.selector, abdicateData);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.Abdicate(selector);
        adapter.abdicate(selector);
        assertTrue(adapter.abdicated(selector), "abdicated");

        bytes memory data = abi.encodeCall(IMidnightAdapterBase.setSkimRecipient, (recipient));
        vm.prank(curator);
        adapter.submit(data);
        vm.expectRevert(IMidnightAdapterBase.Abdicated.selector);
        adapter.setSkimRecipient(recipient);
    }

    function testMinNetBuyRateDirections(uint128 low, uint128 high) public {
        if (low > high) (low, high) = (high, low);
        setMinNetBuyRate(low);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.IncreaseMinNetBuyRate(high);
        vm.prank(curator);
        adapter.increaseMinNetBuyRate(high);
        assertEq(adapter.minNetBuyRate(), high);
        vm.prank(curator);
        adapter.increaseMinNetBuyRate(high);
        bytes memory data = abi.encodeCall(IMidnightAdapterBase.decreaseMinNetBuyRate, (low));
        vm.expectRevert(IMidnightAdapterBase.DataNotTimelocked.selector);
        vm.prank(curator);
        adapter.decreaseMinNetBuyRate(low);
        submitTimelock(IMidnightAdapterBase.decreaseMinNetBuyRate.selector, 1 days);
        vm.prank(curator);
        adapter.submit(data);
        vm.expectRevert(IMidnightAdapterBase.TimelockNotExpired.selector);
        adapter.decreaseMinNetBuyRate(low);
        skip(1 days);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.Accept(IMidnightAdapterBase.decreaseMinNetBuyRate.selector, data);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.DecreaseMinNetBuyRate(low);
        adapter.decreaseMinNetBuyRate(low);
        assertEq(adapter.minNetBuyRate(), low);
    }

    function testMinNetBuyRateMonotonic() public {
        setMinNetBuyRate(1);
        vm.prank(curator);
        adapter.submit(abi.encodeCall(IMidnightAdapterBase.decreaseMinNetBuyRate, (2)));
        vm.expectRevert(IMidnightAdapterBase.MinNetBuyRateTooHigh.selector);
        adapter.decreaseMinNetBuyRate(2);
        vm.expectRevert(IMidnightAdapterBase.MinNetBuyRateTooLow.selector);
        vm.prank(curator);
        adapter.increaseMinNetBuyRate(0);
    }

    function testMinNetBuyRateNotAuthorized(address caller, bool sentinel) public {
        vm.assume(caller != curator);
        if (sentinel) {
            stdstore.target(address(parentVault)).sig("isSentinel(address)").with_key(caller).checked_write(true);
        }
        setMinNetBuyRate(1);
        vm.expectRevert(IMidnightAdapterBase.NotAuthorized.selector);
        vm.prank(caller);
        adapter.increaseMinNetBuyRate(2);
        vm.expectRevert(IMidnightAdapterBase.NotAuthorized.selector);
        vm.prank(caller);
        adapter.increaseMinNetBuyRate(1);
        vm.expectRevert(IMidnightAdapterBase.DataNotTimelocked.selector);
        vm.prank(caller);
        adapter.decreaseMinNetBuyRate(0);
        vm.expectRevert(IMidnightAdapterBase.NotAuthorized.selector);
        vm.prank(caller);
        adapter.submit(abi.encodeCall(IMidnightAdapterBase.decreaseMinNetBuyRate, (1)));
    }

    function testMinNetBuyRateOverflow() public {
        vm.expectRevert(ErrorsLib.CastOverflow.selector);
        vm.prank(curator);
        adapter.increaseMinNetBuyRate(uint256(type(uint128).max) + 1);
    }

    function testShortfallAllowanceDirections(uint128 low, uint128 high) public {
        if (low > high) (low, high) = (high, low);
        uint256 delta = high - low;
        setShortfallAllowance(high);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.DecreaseShortfallAllowance(low);
        vm.prank(curator);
        adapter.decreaseShortfallAllowance(delta);
        assertEq(adapter.shortfallAllowance(), low);
        vm.prank(curator);
        adapter.decreaseShortfallAllowance(0);
        bytes memory data = abi.encodeCall(IMidnightAdapterBase.increaseShortfallAllowance, (delta));
        vm.expectRevert(IMidnightAdapterBase.DataNotTimelocked.selector);
        vm.prank(curator);
        adapter.increaseShortfallAllowance(delta);
        submitTimelock(IMidnightAdapterBase.increaseShortfallAllowance.selector, 1 days);
        vm.prank(curator);
        adapter.submit(data);
        vm.expectRevert(IMidnightAdapterBase.TimelockNotExpired.selector);
        adapter.increaseShortfallAllowance(delta);
        skip(1 days);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.Accept(IMidnightAdapterBase.increaseShortfallAllowance.selector, data);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.IncreaseShortfallAllowance(high);
        adapter.increaseShortfallAllowance(delta);
        assertEq(adapter.shortfallAllowance(), high);
    }

    function testDecreaseShortfallAllowanceFloorsAtZero() public {
        setShortfallAllowance(1);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.DecreaseShortfallAllowance(0);
        vm.prank(curator);
        adapter.decreaseShortfallAllowance(2);
        assertEq(adapter.shortfallAllowance(), 0);
    }

    function testShortfallAllowanceNotAuthorized(address caller, bool sentinel) public {
        vm.assume(caller != curator);
        if (sentinel) {
            stdstore.target(address(parentVault)).sig("isSentinel(address)").with_key(caller).checked_write(true);
        }
        setShortfallAllowance(1);
        vm.expectRevert(IMidnightAdapterBase.NotAuthorized.selector);
        vm.prank(caller);
        adapter.decreaseShortfallAllowance(0);
        vm.expectRevert(IMidnightAdapterBase.NotAuthorized.selector);
        vm.prank(caller);
        adapter.decreaseShortfallAllowance(1);
        vm.expectRevert(IMidnightAdapterBase.DataNotTimelocked.selector);
        vm.prank(caller);
        adapter.increaseShortfallAllowance(2);
        vm.expectRevert(IMidnightAdapterBase.NotAuthorized.selector);
        vm.prank(caller);
        adapter.submit(abi.encodeCall(IMidnightAdapterBase.increaseShortfallAllowance, (1)));
    }

    function testShortfallAllowanceOverflow() public {
        vm.prank(curator);
        adapter.submit(abi.encodeCall(IMidnightAdapterBase.increaseShortfallAllowance, (1)));
        vm.expectRevert(ErrorsLib.CastOverflow.selector);
        adapter.increaseShortfallAllowance(1);
    }

    function testMaxNetSellRateDirections(uint128 low, uint128 high) public {
        if (low > high) (low, high) = (high, low);
        setMaxNetSellRate(high);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.DecreaseMaxNetSellRate(low);
        vm.prank(curator);
        adapter.decreaseMaxNetSellRate(low);
        assertEq(adapter.maxNetSellRate(), low);
        vm.prank(curator);
        adapter.decreaseMaxNetSellRate(low);
        bytes memory data = abi.encodeCall(IMidnightAdapterBase.increaseMaxNetSellRate, (high));
        vm.expectRevert(IMidnightAdapterBase.DataNotTimelocked.selector);
        vm.prank(curator);
        adapter.increaseMaxNetSellRate(high);
        submitTimelock(IMidnightAdapterBase.increaseMaxNetSellRate.selector, 1 days);
        vm.prank(curator);
        adapter.submit(data);
        vm.expectRevert(IMidnightAdapterBase.TimelockNotExpired.selector);
        adapter.increaseMaxNetSellRate(high);
        skip(1 days);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.Accept(IMidnightAdapterBase.increaseMaxNetSellRate.selector, data);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.IncreaseMaxNetSellRate(high);
        adapter.increaseMaxNetSellRate(high);
        assertEq(adapter.maxNetSellRate(), high);
    }

    function testMaxNetSellRateMonotonic() public {
        setMaxNetSellRate(1);
        vm.prank(curator);
        adapter.submit(abi.encodeCall(IMidnightAdapterBase.increaseMaxNetSellRate, (0)));
        vm.expectRevert(IMidnightAdapterBase.MaxNetSellRateTooLow.selector);
        adapter.increaseMaxNetSellRate(0);
        vm.expectRevert(IMidnightAdapterBase.MaxNetSellRateTooHigh.selector);
        vm.prank(curator);
        adapter.decreaseMaxNetSellRate(2);
    }

    function testMaxNetSellRateNotAuthorized(address caller, bool sentinel) public {
        vm.assume(caller != curator);
        if (sentinel) {
            stdstore.target(address(parentVault)).sig("isSentinel(address)").with_key(caller).checked_write(true);
        }
        setMaxNetSellRate(1);
        vm.expectRevert(IMidnightAdapterBase.NotAuthorized.selector);
        vm.prank(caller);
        adapter.decreaseMaxNetSellRate(0);
        vm.expectRevert(IMidnightAdapterBase.NotAuthorized.selector);
        vm.prank(caller);
        adapter.decreaseMaxNetSellRate(1);
        vm.expectRevert(IMidnightAdapterBase.DataNotTimelocked.selector);
        vm.prank(caller);
        adapter.increaseMaxNetSellRate(2);
        vm.expectRevert(IMidnightAdapterBase.NotAuthorized.selector);
        vm.prank(caller);
        adapter.submit(abi.encodeCall(IMidnightAdapterBase.increaseMaxNetSellRate, (1)));
    }

    function testMaxNetSellRateOverflow() public {
        vm.prank(curator);
        adapter.submit(abi.encodeCall(IMidnightAdapterBase.increaseMaxNetSellRate, (uint256(type(uint128).max) + 1)));
        vm.expectRevert(ErrorsLib.CastOverflow.selector);

        adapter.increaseMaxNetSellRate(uint256(type(uint128).max) + 1);
    }

    function testMinNetForceSellPriceDirections(uint256 low, uint256 high, bytes32 marketId) public {
        if (low > high) (low, high) = (high, low);
        setMinNetForceSellPrice(marketId, low);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.SetMinNetForceSellPrice(marketId, high);
        vm.prank(curator);
        adapter.setMinNetForceSellPrice(marketId, high);
        assertEq(adapter.marketData(marketId).minNetForceSellPrice, high);
        vm.prank(curator);
        adapter.setMinNetForceSellPrice(marketId, high);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.SetMinNetForceSellPrice(marketId, low);
        vm.prank(curator);
        adapter.setMinNetForceSellPrice(marketId, low);
        assertEq(adapter.marketData(marketId).minNetForceSellPrice, low);
    }

    function testMinNetForceSellPriceNotAuthorized(address caller, bool sentinel, bytes32 marketId) public {
        vm.assume(caller != curator);
        if (sentinel) {
            stdstore.target(address(parentVault)).sig("isSentinel(address)").with_key(caller).checked_write(true);
        }
        setMinNetForceSellPrice(marketId, 1);
        vm.expectRevert(IMidnightAdapterBase.NotAuthorized.selector);
        vm.prank(caller);
        adapter.setMinNetForceSellPrice(marketId, 2);
        vm.expectRevert(IMidnightAdapterBase.NotAuthorized.selector);
        vm.prank(caller);
        adapter.setMinNetForceSellPrice(marketId, 1);
        vm.expectRevert(IMidnightAdapterBase.NotAuthorized.selector);
        vm.prank(caller);
        adapter.setMinNetForceSellPrice(marketId, 0);
    }

    /* MULTICALL */

    function testMulticall(uint128 allowanceDecrease, uint128 newMaxNetSellRate) public {
        setMaxNetSellRate(type(uint128).max);
        bytes[] memory data = new bytes[](2);
        data[0] = abi.encodeCall(IMidnightAdapterBase.decreaseShortfallAllowance, (allowanceDecrease));
        data[1] = abi.encodeCall(IMidnightAdapterBase.decreaseMaxNetSellRate, (newMaxNetSellRate));

        vm.prank(curator);
        adapter.multicall(data);

        assertEq(adapter.shortfallAllowance(), type(uint128).max - allowanceDecrease, "wrong shortfallAllowance");
        assertEq(adapter.maxNetSellRate(), newMaxNetSellRate, "wrong maxNetSellRate");
    }

    function testMulticallFailing() public {
        bytes[] memory data = new bytes[](2);
        data[0] = abi.encodeCall(IMidnightAdapterBase.decreaseShortfallAllowance, (1));
        data[1] = abi.encodeCall(IMidnightAdapterBase.increaseMinNetBuyRate, (uint256(type(uint128).max) + 1));
        vm.prank(curator);
        vm.expectRevert(ErrorsLib.CastOverflow.selector);
        adapter.multicall(data);
    }

    function testMulticallEmpty() public {
        vm.prank(curator);
        adapter.multicall(new bytes[](0));
    }

    function testMulticallTimelocked() public {
        bytes[] memory data = new bytes[](2);
        data[0] = abi.encodeCall(
            IMidnightAdapterBase.submit, (abi.encodeCall(IMidnightAdapterBase.setSkimRecipient, (recipient)))
        );
        data[1] = abi.encodeCall(IMidnightAdapterBase.setSkimRecipient, (recipient));
        vm.prank(curator);
        adapter.multicall(data);
        assertEq(adapter.skimRecipient(), recipient, "timelocked() reads the inner calldata");
    }

    function testMulticallAllocator(address subRatifier, bytes32 group) public {
        bytes[] memory data = new bytes[](2);
        data[0] = abi.encodeCall(IMidnightAdapterBase.setIsSubRatifier, (subRatifier, true));
        data[1] = abi.encodeCall(IMidnightAdapterBase.setConsumed, (group, uint128(1)));
        vm.prank(signerAllocator);
        adapter.multicall(data);
        assertTrue(adapter.isSubRatifier(subRatifier), "msg.sender preserved");
        assertEq(midnight.consumed(address(adapter), group), 1, "consumed");
    }

    /* SHORTFALL ALLOWANCE */

    function testShortfallAllowanceBlocksShortfallSale() public {
        Offer memory offer = buy(30 days, 100e18, MAX_TICK / 2);
        skip(1 days);
        bytes32 marketId = _marketId(offer.market);
        uint256 netCredit = adapter.marketData(marketId).netCredit;
        uint256 tick = TickLib.priceToTick(0.45e18, DEFAULT_TICK_SPACING);

        uint256 snapshot = vm.snapshotState();
        sellUnits(offer.market, 10e18, tick);
        uint256 shortfall = type(uint128).max - adapter.shortfallAllowance();
        assertGt(shortfall, 0, "sale has a shortfall");
        vm.revertToState(snapshot);

        setShortfallAllowance(0);
        vm.expectRevert(IMidnightAdapterBase.ShortfallAllowanceExceeded.selector);
        sellUnits(offer.market, 10e18, tick);
        assertEq(adapter.marketData(marketId).netCredit, netCredit, "shortfall sale rejected");

        setShortfallAllowance(shortfall - 1);
        vm.expectRevert(IMidnightAdapterBase.ShortfallAllowanceExceeded.selector);
        sellUnits(offer.market, 10e18, tick);

        setShortfallAllowance(shortfall + 1);
        uint256 allowanceIncrease = shortfall * 2;
        vm.prank(curator);
        adapter.submit(abi.encodeCall(IMidnightAdapterBase.increaseShortfallAllowance, (allowanceIncrease)));
        sellUnits(offer.market, 10e18, tick);
        assertEq(adapter.marketData(marketId).netCredit, netCredit - 10e18, "shortfall sale accepted");
        assertEq(adapter.shortfallAllowance(), 1, "shortfall consumed");

        vm.expectRevert(IMidnightAdapterBase.ShortfallAllowanceExceeded.selector);
        sellUnits(offer.market, 10e18, tick);

        adapter.increaseShortfallAllowance(allowanceIncrease);
        assertEq(adapter.shortfallAllowance(), 1 + allowanceIncrease, "increase does not restore consumed allowance");
    }

    /* FORCE SELLABLE. */

    function testSetForceSellableNotTimelocked(address caller, bytes32 marketId) public {
        vm.expectRevert(IMidnightAdapterBase.DataNotTimelocked.selector);
        vm.prank(caller);
        adapter.setForceSellable(marketId);
    }

    function testUnsetForceSellable(address caller, bytes32 marketId, bool sentinel) public {
        vm.assume(caller != curator && !parentVault.isSentinel(caller));
        setForceSellable(marketId);

        vm.expectRevert(IMidnightAdapterBase.NotAuthorized.selector);
        vm.prank(caller);
        adapter.unsetForceSellable(marketId);
        assertTrue(adapter.marketData(marketId).forceSellable, "unauthorized caller cannot disable");

        address authorizedCaller = curator;
        if (sentinel) {
            authorizedCaller = makeAddr("forceSellableSentinel");
            stdstore.target(address(parentVault))
                .sig("isSentinel(address)")
                .with_key(authorizedCaller)
                .checked_write(true);
        }

        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.UnsetForceSellable(authorizedCaller, marketId);
        vm.recordLogs();
        vm.prank(authorizedCaller);
        adapter.unsetForceSellable(marketId);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 1, "no Accept event");
        assertFalse(adapter.marketData(marketId).forceSellable, "setting updated");
    }

    function testUnsetForceSellableWhenAbdicated(bytes32 marketId) public {
        setForceSellable(marketId);

        bytes memory data = abi.encodeCall(IMidnightAdapterBase.setForceSellable, (marketId));
        vm.prank(curator);
        adapter.submit(data);

        bytes4 selector = IMidnightAdapterBase.setForceSellable.selector;
        vm.prank(curator);
        adapter.submit(abi.encodeCall(IMidnightAdapterBase.abdicate, (selector)));
        adapter.abdicate(selector);

        unsetForceSellable(marketId);
        assertFalse(adapter.marketData(marketId).forceSellable, "curator can disable");

        vm.expectRevert(IMidnightAdapterBase.Abdicated.selector);
        adapter.setForceSellable(marketId);
    }

    function testSetForceSellableRevokedOrAbdicated(bytes32 marketId, bool abdicate_) public {
        bytes memory data = abi.encodeCall(IMidnightAdapterBase.setForceSellable, (marketId));
        vm.prank(curator);
        adapter.submit(data);

        if (abdicate_) {
            bytes4 selector = IMidnightAdapterBase.setForceSellable.selector;
            vm.prank(curator);
            adapter.submit(abi.encodeCall(IMidnightAdapterBase.abdicate, (selector)));
            adapter.abdicate(selector);
            vm.expectRevert(IMidnightAdapterBase.Abdicated.selector);
        } else {
            vm.prank(curator);
            adapter.revoke(data);
            vm.expectRevert(IMidnightAdapterBase.DataNotTimelocked.selector);
        }
        adapter.setForceSellable(marketId);
        assertFalse(adapter.marketData(marketId).forceSellable);
    }

    function testForceSellablePreservesMarketData(bool newForceSellable, uint256 newMinNetForceSellPrice) public {
        Offer memory first = buy(1 days, 1e18);
        Offer memory second = buy(7 days, 1e18, discountTick);
        bytes32 marketId = _marketId(second.market);
        setMinNetForceSellPrice(marketId, newMinNetForceSellPrice);
        MarketData memory before = adapter.marketData(marketId);

        setForceSellable(marketId);
        if (!newForceSellable) unsetForceSellable(marketId);
        MarketData memory after_ = adapter.marketData(marketId);
        assertEq(after_.netCredit, before.netCredit, "netCredit unchanged");
        assertEq(after_.netRate, before.netRate, "rate unchanged");
        assertEq(after_.maturity, before.maturity, "maturity unchanged");
        assertEq(after_.index, before.index, "index unchanged");
        assertEq(after_.forceSellable, newForceSellable, "setting updated");

        sell(first.market, 1e18);
        assertEq(adapter.marketData(marketId).index, 0, "updated index");
        assertEq(adapter.marketData(marketId).forceSellable, newForceSellable, "setting unchanged");
        assertEq(adapter.marketData(marketId).minNetForceSellPrice, newMinNetForceSellPrice, "min price unchanged");
    }

    function testForceRemoveNotSubmitted(address caller, bytes32 marketId) public {
        vm.expectRevert(IMidnightAdapterBase.DataNotTimelocked.selector);
        vm.prank(caller);
        adapter.forceRemove(marketId);
    }

    function testForceRemoveRequiresOwnApproval() public {
        Offer memory offer = buy(7 days, 1e18);
        bytes32 marketId = _marketId(offer.market);
        setForceSellable(marketId);
        vm.expectRevert(IMidnightAdapterBase.DataNotTimelocked.selector);
        vm.prank(curator);
        adapter.forceRemove(marketId);
    }

    function testForceRemoveTimelock(address caller) public {
        Offer memory offer = buy(7 days, 1e18);
        bytes32 marketId = _marketId(offer.market);
        submitTimelock(IMidnightAdapterBase.forceRemove.selector, 1 days);
        bytes memory data = abi.encodeCall(IMidnightAdapterBase.forceRemove, (marketId));
        assertEq(data.length, 36, "calldata fits submit limit");
        vm.prank(curator);
        adapter.submit(data);

        vm.expectRevert(IMidnightAdapterBase.DataNotTimelocked.selector);
        adapter.forceRemove(bytes32(uint256(marketId) ^ 1));
        vm.expectRevert(IMidnightAdapterBase.TimelockNotExpired.selector);
        adapter.forceRemove(marketId);
        skip(1 days);
        vm.prank(caller);
        adapter.forceRemove(marketId);

        assertTrue(adapter.marketData(marketId).forceRemoved, "removed after delay");
        assertEq(adapter.executableAt(data), 0, "approval consumed");
        vm.expectRevert(IMidnightAdapterBase.DataNotTimelocked.selector);
        adapter.forceRemove(marketId);
    }

    function testForceRemoveRevoked(bool sentinel) public {
        Offer memory offer = buy(7 days, 1e18);
        bytes32 marketId = _marketId(offer.market);
        bytes memory data = abi.encodeCall(IMidnightAdapterBase.forceRemove, (marketId));
        vm.prank(curator);
        adapter.submit(data);
        address revoker = sentinel ? makeAddr("sentinel") : curator;
        if (sentinel) {
            stdstore.target(address(parentVault)).sig("isSentinel(address)").with_key(revoker).checked_write(true);
        }
        vm.prank(revoker);
        adapter.revoke(data);

        vm.expectRevert(IMidnightAdapterBase.DataNotTimelocked.selector);
        adapter.forceRemove(marketId);
        assertFalse(adapter.marketData(marketId).forceRemoved, "not removed");
    }

    function testForceRemoveAbdicated() public {
        Offer memory offer = buy(7 days, 1e18);
        bytes32 marketId = _marketId(offer.market);
        vm.startPrank(curator);
        adapter.submit(abi.encodeCall(IMidnightAdapterBase.forceRemove, (marketId)));
        adapter.submit(abi.encodeCall(IMidnightAdapterBase.abdicate, (IMidnightAdapterBase.forceRemove.selector)));
        vm.stopPrank();
        adapter.abdicate(IMidnightAdapterBase.forceRemove.selector);

        vm.expectRevert(IMidnightAdapterBase.Abdicated.selector);
        adapter.forceRemove(marketId);
        assertFalse(adapter.marketData(marketId).forceRemoved, "not removed");
    }

    function testForceRemove() public {
        Offer memory first = buy(1 days, 1e18);
        Offer memory second = buy(7 days, 2e18);
        bytes32 marketId = _marketId(first.market);
        uint128 creditBefore = midnight.credit(marketId, address(adapter));
        uint256 vaultBalanceBefore = loanToken.balanceOf(address(parentVault));
        uint256 allocationBefore = parentVault.allocation(adapter.adapterId());
        vm.prank(curator);
        adapter.submit(abi.encodeCall(IMidnightAdapterBase.forceRemove, (marketId)));

        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.ForceRemove(marketId, 1e18);
        adapter.forceRemove(marketId);

        MarketData memory data = adapter.marketData(marketId);
        assertEq(data.netCredit, 0, "written off");
        assertEq(data.netRate, 0, "rate reset");
        assertEq(data.maturity, 0, "maturity reset");
        assertFalse(data.forceSellable, "force sellable not required");
        assertTrue(data.forceRemoved, "force removed");
        assertEq(adapter.marketIdsLength(), 1, "one market remains");
        assertEq(adapter.marketIds(0), _marketId(second.market), "remaining market");
        assertEq(adapter.marketData(_marketId(second.market)).index, 0, "remaining market index");
        assertEq(midnight.credit(marketId, address(adapter)), creditBefore, "Midnight credit unchanged");
        assertEq(loanToken.balanceOf(address(parentVault)), vaultBalanceBefore, "vault balance unchanged");
        assertEq(parentVault.allocation(adapter.adapterId()), allocationBefore - 1e18, "allocation written off");
        bytes32[] memory ids = adapter.ids(first.market);
        for (uint256 i; i < ids.length; i++) {
            assertEq(parentVault.allocation(ids[i]), allocationBefore - 1e18, "cap allocation written off");
        }

        vm.expectRevert(IMidnightAdapterBase.ForceRemoved.selector);
        withdrawToVault(first.market, 0);
    }

    function testForceRemoveLastMarket() public {
        Offer memory offer = buy(7 days, 1e18);
        forceRemove(_marketId(offer.market));
        assertEq(adapter.marketIdsLength(), 0, "no tracked markets");
        assertEq(adapter.realAssets(), 0, "written off");
        assertEq(parentVault.allocation(adapter.adapterId()), 0, "allocation cleared");
    }

    /// forge-config: default.isolate = true
    function testForceRemoveAfterFullExitRealVault() public {
        setUpRealVault();
        Offer memory offer = buyOnRealVault(7 days, 1e18);
        bytes32 marketId = _marketId(offer.market);
        vm.prank(curator);
        adapter.submit(abi.encodeCall(IMidnightAdapterBase.forceRemove, (marketId)));
        skip(7 days);
        deal(address(loanToken), address(this), 1e18);
        forceDeallocateOnRealVault(offer.market, 1e18);
        assertEq(adapter.marketData(marketId).netCredit, 0, "fully exited");

        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.ForceRemove(marketId, 0);
        adapter.forceRemove(marketId);

        assertTrue(adapter.marketData(marketId).forceRemoved, "force removed");
        assertEq(realVault.allocation(adapter.adapterId()), 0, "allocation unchanged");
    }

    function testForceRemoveRealVaultWithSentinelAfterAllocatorRevocation() public {
        setUpRealVault();
        Offer memory offer = buyOnRealVault(7 days, 1e18);
        bytes32 marketId = _marketId(offer.market);
        submitAndCall(realVault, abi.encodeCall(IVaultV2.setIsAllocator, (address(adapter), false)));
        bytes memory data = abi.encodeCall(IMidnightAdapterBase.forceRemove, (marketId));
        vm.prank(curator);
        adapter.submit(data);

        vm.expectRevert(ErrorsLib.Unauthorized.selector);
        adapter.forceRemove(marketId);
        assertFalse(adapter.marketData(marketId).forceRemoved, "failed removal rolled back");
        assertEq(adapter.marketData(marketId).netCredit, 1e18, "credit retained");
        assertGt(adapter.executableAt(data), 0, "approval retained");

        vm.prank(owner);
        realVault.setIsSentinel(address(adapter), true);
        adapter.forceRemove(marketId);

        assertFalse(realVault.isAllocator(address(adapter)), "allocator not restored");
        assertTrue(adapter.marketData(marketId).forceRemoved, "force removed");
        assertEq(adapter.marketIdsLength(), 0, "no tracked markets");
        assertEq(adapter.realAssets(), 0, "written off");
        bytes32[] memory ids = adapter.ids(offer.market);
        for (uint256 i; i < ids.length; i++) {
            assertEq(realVault.allocation(ids[i]), 0, "cap allocation cleared");
        }
        assertEq(midnight.credit(marketId, address(adapter)), 1e18, "Midnight credit unchanged");
        assertEq(loanToken.balanceOf(address(realVault)), 9e18, "vault balance unchanged");
    }

    function testForceRemovePreventsBuy(bool zeroCredit) public {
        Offer memory offer = buy(7 days, 1e18);
        bytes32 marketId = _marketId(offer.market);
        setForceSellable(marketId);
        forceRemove(marketId);
        unsetForceSellable(marketId);
        if (zeroCredit) setMidnightCredit(marketId, address(adapter), 0);

        offer.group = bytes32("removed buy");
        midnight.supplyCollateral(offer.market, 0, 1e18, taker);
        midnight.supplyCollateral(offer.market, 1, 1e18, taker);
        vm.expectRevert(IMidnightAdapterBase.ForceRemoved.selector);
        take(offer);

        assertTrue(adapter.marketData(marketId).forceRemoved, "removal is permanent");
        assertEq(adapter.marketIdsLength(), 0, "market not reinserted");
    }

    function testForceRemovePreventsSell(bool forceDeallocation) public {
        Offer memory offer = buy(7 days, 1e18);
        setForceSellable(_marketId(offer.market));
        forceRemove(_marketId(offer.market));

        if (forceDeallocation) {
            deal(address(loanToken), address(this), 0.5e18);
            vm.expectRevert(IMidnightAdapterBase.ForceRemoved.selector);
            forceDeallocate(offer.market, 0.5e18);
        } else {
            offer = makeSellOffer(offer.market, 0.5e18, MAX_TICK);
            vm.expectRevert(IMidnightAdapterBase.ForceRemoved.selector);
            take(offer);
        }
        assertEq(midnight.credit(_marketId(offer.market), address(adapter)), 1e18, "credit unchanged");
    }

    function testForceRemovedSaleRejectsBeforeShortfallAccounting() public {
        Offer memory removed = buy(7 days, 1e18);
        Offer memory remaining = buy(1 days, 1e18);
        bytes32 marketId = _marketId(removed.market);
        setForceSellable(marketId);
        forceRemove(marketId);
        unsetForceSellable(marketId);
        setShortfallAllowance(1e18);

        Offer memory offer = makeSellOffer(removed.market, 0.5e18, discountTick);
        bytes memory data = ratify([offer], signerAllocator);
        vm.mockCall(
            address(midnight),
            abi.encodeCall(IMidnight.liquidationLocked, (_marketId(remaining.market), address(adapter))),
            abi.encode(true)
        );
        vm.expectRevert(IMidnightAdapterBase.ForceRemoved.selector);
        vm.prank(taker);
        midnight.take(offer, data, offer.maxUnits, taker, address(0), address(0), "");

        assertEq(adapter.marketData(marketId).netCredit, 0, "written off");
        assertEq(adapter.marketIdsLength(), 1, "remaining market retained");
        assertEq(midnight.credit(marketId, address(adapter)), 1e18, "credit unchanged");
    }

    function testEmptyMarketIsNotForceRemoved() public {
        Offer memory first = buy(1 days, 1e18);
        Offer memory second = buy(7 days, 2e18);
        sell(first.market, 1e18);

        assertFalse(adapter.marketData(_marketId(first.market)).forceRemoved, "normal removal");
        withdrawToVault(first.market, 0);
        Offer memory zeroSale = makeSellOffer(first.market, 1e18, MAX_TICK);
        bytes memory data = ratify([zeroSale], signerAllocator);
        vm.prank(taker);
        midnight.take(zeroSale, data, 0, taker, address(0), address(0), "");
        assertEq(adapter.marketIdsLength(), 1, "remaining market retained");
        assertEq(adapter.marketIds(0), _marketId(second.market), "remaining market");
        assertEq(parentVault.allocation(adapter.adapterId()), 2e18, "allocation unchanged");

        buyAdditionalCredit(first.market, 1e18);
        assertEq(adapter.marketIdsLength(), 2, "market reinserted");
    }

    function testForceSellablePreventsBuys(bool takerBuy) public {
        Offer memory offer = makeBuyOffer(30 days, 1e18, MAX_TICK);
        bytes32 marketId = _marketId(offer.market);
        bytes memory data;
        if (takerBuy) {
            offer = makeExternalOffer(offer.market, false, 1e18, MAX_TICK);
        } else {
            midnight.supplyCollateral(offer.market, 0, 1e18, taker);
            midnight.supplyCollateral(offer.market, 1, 1e18, taker);
            data = ratify([offer], signerAllocator);
        }
        uint256 vaultBalanceBefore = loanToken.balanceOf(address(parentVault));
        setForceSellable(marketId);

        vm.expectRevert(IMidnightAdapterBase.UnauthorizedBuy.selector);
        if (takerBuy) {
            vm.prank(signerAllocator);
            adapter.take(offer, "", offer.maxUnits, abi.encode(address(0), address(0), bytes("")));
        } else {
            this.takeWithAccrual(offer, data, taker, address(0));
        }
        assertEq(adapter.marketData(marketId).netCredit, 0, "buy rejected");
        assertEq(loanToken.balanceOf(address(parentVault)), vaultBalanceBefore, "no assets spent");

        Offer memory otherOffer = buy(7 days, 1e18);
        assertEq(adapter.marketData(_marketId(otherOffer.market)).netCredit, 1e18, "other market unaffected");

        unsetForceSellable(marketId);
        if (takerBuy) {
            vm.prank(signerAllocator);
            adapter.take(offer, "", offer.maxUnits, abi.encode(address(0), address(0), bytes("")));
        } else {
            this.takeWithAccrual(offer, data, taker, address(0));
        }
        assertEq(adapter.marketData(marketId).netCredit, 1e18, "buy allowed after disabling");
    }

    function testForceSellableOverridesShortfallAllowance(bool takerSale) public {
        Offer memory boughtOffer = buy(30 days, 1e18, discountTick);
        bytes32 marketId = _marketId(boughtOffer.market);
        uint256 netCredit = adapter.marketData(marketId).netCredit;
        uint256 rate = adapter.marketData(marketId).netRate;

        uint256 soldUnits = 0.5e18;
        uint256 tick = TickLib.priceToTick(0.9e18, DEFAULT_TICK_SPACING);
        Offer memory offer = takerSale
            ? makeExternalOffer(boughtOffer.market, true, soldUnits, MAX_TICK)
            : makeSellOffer(boughtOffer.market, soldUnits, tick);
        offer.tick = tick;

        setShortfallAllowance(0);

        vm.expectRevert(IMidnightAdapterBase.ShortfallAllowanceExceeded.selector);
        if (takerSale) {
            vm.prank(signerAllocator);
            adapter.take(offer, "", soldUnits, "");
        } else {
            take(offer);
        }
        assertEq(adapter.marketData(marketId).netCredit, netCredit, "netCredit unchanged after rejected sale");

        setForceSellable(marketId);
        uint256 proceeds = soldUnits.mulDivUp(TickLib.tickToPrice(tick), 1e18);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.Sell(marketId, proceeds, soldUnits, netCredit - soldUnits, 0, 0);
        if (takerSale) {
            vm.prank(signerAllocator);
            adapter.take(offer, "", soldUnits, "");
        } else {
            take(offer);
        }
        assertEq(adapter.marketData(marketId).netCredit, netCredit - soldUnits, "position partially sold");
        assertEq(adapter.marketData(marketId).netRate, rate, "rate unchanged");
    }

    function testForceSellableIsPerMarketAndCanBeDisabled() public {
        Offer memory first = buy(2 days, 2e18);
        Offer memory second = buy(1 days, 1e18);
        bytes32 firstMarketId = _marketId(first.market);
        bytes32 secondMarketId = _marketId(second.market);
        setForceSellable(firstMarketId);

        sellUnits(first.market, 1e18, MAX_TICK / 2);
        vm.expectRevert(IMidnightAdapterBase.ShortfallTooHigh.selector);
        sellUnits(second.market, 1e18, MAX_TICK / 2);
        assertFalse(adapter.marketData(secondMarketId).forceSellable, "other market protected");
        assertEq(adapter.marketData(secondMarketId).netCredit, 1e18);

        unsetForceSellable(firstMarketId);
        vm.expectRevert(IMidnightAdapterBase.ShortfallTooHigh.selector);
        sellUnits(first.market, 1e18, MAX_TICK / 2);
        assertFalse(adapter.marketData(firstMarketId).forceSellable, "override disabled");
        assertEq(adapter.marketData(firstMarketId).netCredit, 1e18);

        sellUnits(first.market, 1e18, MAX_TICK);
        assertEq(adapter.marketData(firstMarketId).netCredit, 0, "par sale still allowed");
    }

    /* SALES BELOW AMORTIZED VALUE */

    function testLossSaleLowersRate(uint256 elapsed, uint256 sold, uint256 price) public {
        elapsed = bound(elapsed, 0, 20 days);
        Offer memory offer = buyAtDiscount(30 days, 100e18);
        bytes32 marketId = _marketId(offer.market);
        skip(elapsed);
        uint256 ttm = 30 days - elapsed;
        uint256 rate = adapter.marketData(marketId).netRate;
        uint256 tick = TickLib.priceToTick(bound(price, 0.5e18, 0.9e18), DEFAULT_TICK_SPACING);
        uint256 maxSold = ((100e18 - adapter.realAssets()) * 1e18 - 2e18) / (1e18 - TickLib.tickToPrice(tick));
        sold = bound(sold, 1, maxSold);
        uint256 proceeds = sold.mulDivUp(TickLib.tickToPrice(tick), 1e18);
        uint256 discount = 1e18 + rate * ttm;
        uint256 assetsBefore = adapter.realAssets();
        uint256 remainingValue = (100e18 - sold).mulDivDown(1e18, discount);
        uint256 shortfall = (assetsBefore - remainingValue).zeroFloorSub(proceeds);
        uint256 newAmortizedValue = remainingValue + shortfall;
        uint256 newRate = shortfall == 0 ? rate : (100e18 - sold - newAmortizedValue) * 1e18 / (newAmortizedValue * ttm);
        uint256 balanceBefore = loanToken.balanceOf(address(parentVault));

        if (shortfall > 0) {
            vm.expectEmit(address(adapter));
            emit IMidnightAdapterBase.ReduceRate(marketId, newRate);
        }
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.Sell(
            marketId, proceeds, sold, 100e18 - sold, shortfall, type(uint128).max - shortfall
        );
        sellUnits(offer.market, sold, tick);

        MarketData memory data = adapter.marketData(marketId);
        assertEq(data.netCredit, 100e18 - sold);
        assertEq(data.netRate, newRate, "rate decreases");
        assertEq(loanToken.balanceOf(address(parentVault)), balanceBefore + proceeds);
        assertGe(adapter.realAssets(), assetsBefore - proceeds, "amortized value decreases by the proceeds");
        assertLe(adapter.realAssets() - (assetsBefore - proceeds), (100e18 - sold) * ttm / 1e18 + 1, "rounding");
        skip(ttm);
        assertEq(adapter.realAssets(), 100e18 - sold, "accrues to net credit at maturity");
    }

    function testLossSaleIgnoresMinNetBuyRate(uint256 elapsed, uint256 sold, uint256 price) public {
        elapsed = bound(elapsed, 0, 20 days);
        Offer memory offer = buyAtDiscount(30 days, 100e18);
        bytes32 marketId = _marketId(offer.market);
        skip(elapsed);
        uint256 ttm = 30 days - elapsed;
        uint256 rate = adapter.marketData(marketId).netRate;
        setMinNetBuyRate(type(uint64).max);
        uint256 tick = TickLib.priceToTick(bound(price, 0.5e18, 0.9e18), DEFAULT_TICK_SPACING);
        uint256 maxSold = ((100e18 - adapter.realAssets()) * 1e18 - 2e18) / (1e18 - TickLib.tickToPrice(tick));
        sold = bound(sold, 1, maxSold);
        uint256 discount = 1e18 + rate * ttm;
        uint256 remainingValue = (100e18 - sold).mulDivDown(1e18, discount);
        uint256 proceeds = sold.mulDivUp(TickLib.tickToPrice(tick), 1e18);
        uint256 shortfall = (adapter.realAssets() - remainingValue).zeroFloorSub(proceeds);
        uint256 newAmortizedValue = remainingValue + shortfall;
        bool remainingRateTooLow = newAmortizedValue > 100e18 - sold;
        uint256 newRate = shortfall == 0
            ? rate
            : remainingRateTooLow ? 0 : (100e18 - sold - newAmortizedValue) * 1e18 / (newAmortizedValue * ttm);

        if (remainingRateTooLow) {
            vm.expectRevert(IMidnightAdapterBase.ShortfallTooHigh.selector);
            sellUnits(offer.market, sold, tick);
        } else {
            sellUnits(offer.market, sold, tick);
            assertEq(adapter.marketData(marketId).netRate, newRate, "rate decreases");
        }
    }

    function testGainSaleIgnoresMinNetBuyRate() public {
        Offer memory offer = buyAtDiscount(30 days, 100e18);
        bytes32 marketId = _marketId(offer.market);
        setMinNetBuyRate(type(uint64).max);
        deal(address(loanToken), taker, 100e18);
        uint256 rate = adapter.marketData(marketId).netRate;

        sellUnits(offer.market, 1e18, MAX_TICK);

        assertEq(adapter.marketData(marketId).netRate, rate, "rate unchanged");
    }

    function testGainSaleKeepsRate(uint256 elapsed, uint256 sold) public {
        elapsed = bound(elapsed, 0, 30 days);
        Offer memory offer = buyAtDiscount(30 days, 100e18);
        bytes32 marketId = _marketId(offer.market);
        skip(elapsed);
        sold = bound(sold, 1, 100e18);
        deal(address(loanToken), taker, 100e18);
        uint256 rate = adapter.marketData(marketId).netRate;
        uint256 newRate = sold == 100e18 ? 0 : rate;

        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.Sell(marketId, sold, sold, 100e18 - sold, 0, type(uint128).max);
        sellUnits(offer.market, sold, MAX_TICK);

        assertEq(adapter.marketData(marketId).netRate, newRate, "rate unchanged");
        assertEq(adapter.realAssets(), (100e18 - sold).mulDivDown(1e18, 1e18 + rate * (30 days - elapsed)));
    }

    function testSellAtBuyRateKeepsRate(uint256 elapsed, uint256 sold) public {
        elapsed = bound(elapsed, 0, 30 days - 1);
        Offer memory offer = buyAtDiscount(30 days, 100e18);
        bytes32 marketId = _marketId(offer.market);
        uint256 rate = adapter.marketData(marketId).netRate;
        setMinNetBuyRate(rate);
        skip(elapsed);
        sold = bound(sold, 1, 100e18);
        deal(address(loanToken), taker, 100e18);
        // Lowest tick above the amortized value of one unit: the sale yields the purchase rate or less.
        uint256 tick = TickLib.priceToTick(1e36 / (1e18 + rate * (30 days - elapsed)) + 1, DEFAULT_TICK_SPACING);

        sellUnits(offer.market, sold, tick);

        assertEq(adapter.marketData(marketId).netRate, sold == 100e18 ? 0 : rate, "rate unchanged");
    }

    function testLossSaleCanUseAllRemainingInterest() public {
        Offer memory offer = buyAtDiscount(30 days, 100e18);
        bytes32 marketId = _marketId(offer.market);
        setMinNetBuyRate(0);
        uint256 rate = adapter.marketData(marketId).netRate;
        uint256 assetsBefore = adapter.realAssets();
        uint256 low;
        uint256 high = 100e18 - assetsBefore;
        // Largest shortfall that the interest remaining after the sale can absorb.
        while (high - low > 1) {
            uint256 mid = (low + high) / 2;
            uint256 units = 2 * mid.mulDivDown(1e18, 2 * (1e36 / (1e18 + rate * 30 days) - 0.5e18));
            uint256 newAmortizedValue = assetsBefore - units / 2;
            if (newAmortizedValue <= 100e18 - units) low = mid;
            else high = mid;
        }

        vm.expectRevert(IMidnightAdapterBase.ShortfallTooHigh.selector);
        this.sellWithShortfall(offer.market, low + 1);
        this.sellWithShortfall(offer.market, low);
        assertEq(adapter.marketData(marketId).netRate, 0, "all remaining interest is used");
        assertEq(adapter.realAssets(), adapter.marketData(marketId).netCredit, "carried at par");
        sellUnits(offer.market, 1e18, MAX_TICK);
    }

    function testParPurchaseCannotSellBelowPar(uint256 elapsed) public {
        Offer memory offer = buy(30 days, 100e18);
        elapsed = bound(elapsed, 0, 30 days);
        skip(elapsed);
        if (elapsed == 30 days) vm.expectRevert(IMidnightAdapterBase.NetSellRateTooHigh.selector);
        else vm.expectRevert(IMidnightAdapterBase.ShortfallTooHigh.selector);
        sellUnits(offer.market, 1e18, MAX_TICK - DEFAULT_TICK_SPACING);
        sellUnits(offer.market, 1e18, MAX_TICK);
        assertEq(adapter.marketData(_marketId(offer.market)).netCredit, 99e18);
    }

    function testLossSaleReducesOtherMarketRate() public {
        Offer memory first = buyAtDiscount(30 days, 100e18);
        Offer memory second = buyAtDiscount(31 days, 100e18);
        bytes32 secondMarketId = _marketId(second.market);
        uint256 secondRate = adapter.marketData(secondMarketId).netRate;
        uint256 assetsBefore = adapter.realAssets();
        uint256 balanceBefore = loanToken.balanceOf(address(parentVault));

        this.sellWithShortfall(first.market, 1e18);
        assertLt(adapter.marketData(secondMarketId).netRate, secondRate, "other market shares shortfall");
        assertEq(adapter.marketData(secondMarketId).netCredit, 100e18);
        uint256 proceeds = loanToken.balanceOf(address(parentVault)) - balanceBefore;
        assertGe(adapter.realAssets() + proceeds, assetsBefore);
    }

    /// forge-config: default.isolate = true
    function testLossSaleKeepsBacking() public {
        Offer memory initial = freshPosition(TickLib.priceToTick(0.9e18, DEFAULT_TICK_SPACING));
        uint256 backingBefore = backing();
        this.sellWithShortfall(initial.market, 0.1e18);
        assertGe(backing(), backingBefore, "loss is deferred");
        assertLe(backing() - backingBefore, realVault.allocation(adapter.adapterId()) * 7 days / 1e18 + 2, "rounding");
        assertEq(realVault.totalAssets(), 10e18);
    }

    function testBuyAfterLossSale() public {
        Offer memory offer = buyAtDiscount(30 days, 100e18);
        bytes32 marketId = _marketId(offer.market);
        this.sellWithShortfall(offer.market, 1e18);
        MarketData memory before = adapter.marketData(marketId);
        uint256 assetsBefore = adapter.realAssets();

        buyAdditionalCredit(offer.market, 50e18);

        MarketData memory after_ = adapter.marketData(marketId);
        assertEq(after_.netCredit, uint256(before.netCredit) + 50e18);
        uint256 amortizedValue = uint256(before.netCredit).mulDivDown(1e18, 1e18 + before.netRate * 30 days) + 50e18;
        assertEq(
            after_.netRate, (after_.netCredit - amortizedValue) * 1e18 / (amortizedValue * 30 days), "rate is diluted"
        );
        assertGe(adapter.realAssets(), assetsBefore + 50e18, "purchase adds its cost");
    }

    /* MIN RATE */

    function testMinNetBuyRateRejectsPreviouslyRatifiedZeroRateOffer() public {
        Offer memory offer = makeBuyOffer(30 days, 1e18, MAX_TICK);
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        bytes memory data = ratify([offer], signerAllocator);
        assertEq(adapter.minNetBuyRate(), 0, "default minNetBuyRate");
        setMinNetBuyRate(1);

        vm.prank(taker);
        vm.expectRevert(IMidnightAdapterBase.NetBuyRateTooLow.selector);
        midnight.take(offer, data, offer.maxUnits, taker, taker, address(0), "");
        assertEq(adapter.realAssets(), 0, "failed buy leaves no assets");
        assertEq(midnight.consumed(address(adapter), offer.group), 0, "offer not consumed");

        setMinNetBuyRate(0);
        take(offer);
        assertEq(adapter.marketData(_marketId(offer.market)).netCredit, offer.maxUnits, "zero rate accepted");
    }

    function testMinNetBuyRateBoundary(uint256 duration, uint256 assets, uint256 continuousFee) public {
        duration = bound(duration, 1, 365 days);
        assets = bound(assets, MIN_TEST_ASSETS, MAX_TEST_ASSETS);
        continuousFee = bound(continuousFee, 0, MAX_CONTINUOUS_FEE);
        midnight.setDefaultContinuousFee(address(loanToken), continuousFee);
        Offer memory offer = makeBuyOffer(duration, assets, discountTick);
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits / 2, taker);
        midnight.supplyCollateral(offer.market, 1, offer.maxUnits - offer.maxUnits / 2, taker);
        uint256 paidAssets = uint256(offer.maxUnits).mulDivDown(TickLib.tickToPrice(offer.tick), 1e18);
        uint256 pendingFee = uint256(offer.maxUnits).mulDivDown(continuousFee * duration, 1e18);
        uint256 netCredit = offer.maxUnits - pendingFee;
        uint256 rate = (netCredit - paidAssets) * 1e18 / (paidAssets * duration);
        setMinNetBuyRate(rate + 1);

        vm.expectRevert(IMidnightAdapterBase.NetBuyRateTooLow.selector);
        take(offer);

        setMinNetBuyRate(rate);
        take(offer);
        assertEq(adapter.marketData(_marketId(offer.market)).netCredit, netCredit, "net rate accepted");
    }

    function testMinNetBuyRateUsesRemainingDuration() public {
        Offer memory offer = makeBuyOffer(30 days, 1e18, discountTick);
        offer.expiry = offer.market.maturity;
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        uint256 paidAssets = uint256(offer.maxUnits).mulDivDown(TickLib.tickToPrice(offer.tick), 1e18);
        uint256 rate = (offer.maxUnits - paidAssets) * 1e18 / (paidAssets * 15 days);
        setMinNetBuyRate(rate);

        vm.expectRevert(IMidnightAdapterBase.NetBuyRateTooLow.selector);
        take(offer);

        skip(15 days);
        take(offer);
        assertEq(adapter.marketData(_marketId(offer.market)).netCredit, offer.maxUnits, "remaining duration used");
    }

    function testFirstBuyAtZeroPriceReverts() public {
        // The division by zero comes from the market having no prior net credit.
        Offer memory offer = makeBuyOffer(30 days, 1e18, MAX_TICK);
        offer.tick = 0;
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);

        vm.expectRevert(stdError.divisionError);
        take(offer);
    }

    function testBuyNetRateAboveUint64Reverts() public {
        uint256 tick = TickLib.priceToTick(0.01e18, DEFAULT_TICK_SPACING);
        Offer memory offer = makeBuyOffer(1, 1e18, tick);
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        midnight.supplyCollateral(offer.market, 1, offer.maxUnits, taker);

        vm.expectRevert(ErrorsLib.CastOverflow.selector);
        take(offer);
    }

    function testBuyNetRateUint64Boundary(bool overflow) public {
        Offer memory offer = makeBuyOffer(1, 1e18, MAX_TICK);
        bytes32 marketId = _marketId(offer.market);
        uint256 rate = uint256(type(uint64).max) + (overflow ? 1 : 0);
        uint256 credit = 1e18 + rate;
        setMidnightCredit(marketId, address(adapter), credit);

        if (overflow) vm.expectRevert(ErrorsLib.CastOverflow.selector);
        vm.prank(address(midnight));
        adapter.onBuy(marketId, offer.market, 1e18, credit, 0, address(adapter), offer.callbackData);

        assertEq(adapter.marketData(marketId).netRate, overflow ? 0 : rate, "checked rate");
        assertEq(adapter.marketData(marketId).netCredit, overflow ? 0 : credit, "credit rolled back on overflow");
    }

    function testBuyNetRateOverflowReverts() public {
        uint256 price = TickLib.tickToPrice(DEFAULT_TICK_SPACING);
        assertGt(price, 0, "lowest nonzero price");
        Offer memory offer = makeBuyOffer(1, 1e18, DEFAULT_TICK_SPACING);
        offer.maxUnits = uint128(21e36 / price);
        midnight.supplyCollateral(offer.market, 0, 1e18, taker);
        midnight.supplyCollateral(offer.market, 1, 1e18, taker);

        vm.expectRevert(ErrorsLib.CastOverflow.selector);
        take(offer);
    }

    /// @dev A par buy is rejected even though the market's net rate after it would stay above minNetBuyRate.
    function testMinNetBuyRateIsMarginal() public {
        Offer memory offer = buyAtDiscount(30 days, 100e18);
        bytes32 marketId = _marketId(offer.market);
        uint256 amortizedValue =
            uint256(100e18).mulDivDown(1e18, 1e18 + adapter.marketData(marketId).netRate * 30 days) + 50e18;
        uint256 averageRate = (150e18 - amortizedValue) * 1e18 / (amortizedValue * 30 days);
        Offer memory freeCredit = makeBuyOffer(30 days, 50e18, MAX_TICK);
        freeCredit.group = bytes32(vm.randomUint());
        midnight.supplyCollateral(offer.market, 0, 50e18, taker);
        midnight.supplyCollateral(offer.market, 1, 50e18, taker);
        setMinNetBuyRate(1);

        vm.expectRevert(IMidnightAdapterBase.NetBuyRateTooLow.selector);
        take(freeCredit);

        setMinNetBuyRate(0);
        take(freeCredit);
        assertEq(adapter.marketData(marketId).netRate, averageRate, "average rate");
    }

    /// forge-config: default.isolate = true
    function testMinNetBuyRateAllocatorTakeRealVault() public {
        setUpRealVault();
        Market memory market = makeBuyOffer(7 days, 1e18, MAX_TICK).market;
        Offer memory offer = makeExternalOffer(market, false, 1e18, MAX_TICK);
        setMinNetBuyRate(1);

        vm.prank(signerAllocator);
        vm.expectRevert(IMidnightAdapterBase.NetBuyRateTooLow.selector);
        adapter.take(offer, "", offer.maxUnits, abi.encode(address(0), address(0), bytes("")));
        assertEq(realVault.allocation(adapter.adapterId()), 0, "failed buy leaves no allocation");
        assertEq(loanToken.balanceOf(address(realVault)), 10e18, "failed buy leaves vault funds unchanged");

        setMinNetBuyRate(0);
        vm.prank(signerAllocator);
        adapter.take(offer, "", offer.maxUnits, abi.encode(address(0), address(0), bytes("")));
        assertEq(realVault.allocation(adapter.adapterId()), 1e18, "buy accepted");
    }

    /// forge-config: default.isolate = true
    function testMinNetBuyRateAllocatorTakeNetRate() public {
        setUpRealVault();
        uint256 duration = 7 days;
        midnight.setDefaultContinuousFee(address(loanToken), MAX_CONTINUOUS_FEE);
        for (uint256 i = 0; i <= 6; i++) {
            midnight.setDefaultSettlementFee(address(loanToken), i, 10 * CBP);
        }
        Market memory market = makeBuyOffer(duration, 1e18, MAX_TICK).market;
        Offer memory offer = makeExternalOffer(market, false, 1e18, discountTick);
        midnight.supplyCollateral(market, 0, offer.maxUnits - 1e18, offer.maker);
        bytes32 marketId = _marketId(market);
        uint256 buyerPrice = TickLib.tickToPrice(offer.tick) + midnight.settlementFee(marketId, duration);
        uint256 paidAssets = uint256(offer.maxUnits).mulDivUp(buyerPrice, 1e18);
        uint256 pendingFee = uint256(offer.maxUnits).mulDivDown(uint256(MAX_CONTINUOUS_FEE) * duration, 1e18);
        uint256 netCredit = offer.maxUnits - pendingFee;
        uint256 rate = (netCredit - paidAssets) * 1e18 / (paidAssets * duration);
        setMinNetBuyRate(rate + 1);

        vm.prank(signerAllocator);
        vm.expectRevert(IMidnightAdapterBase.NetBuyRateTooLow.selector);
        adapter.take(offer, "", offer.maxUnits, abi.encode(address(0), address(0), bytes("")));

        setMinNetBuyRate(rate);
        vm.prank(signerAllocator);
        adapter.take(offer, "", offer.maxUnits, abi.encode(address(0), address(0), bytes("")));
        assertEq(adapter.marketData(marketId).netCredit, netCredit, "net rate accepted");
        assertEq(loanToken.balanceOf(address(realVault)), 10e18 - paidAssets, "includes settlement fee");
    }

    /* RATIFICATION */

    function _ratificationSetup() internal returns (Offer memory offer) {
        offer.buy = true;
        offer.maker = address(adapter);

        offer.market.midnight = address(midnight);
        offer.market.loanToken = address(loanToken);
        uint256 numCollaterals = bound(vm.randomUint(), 1, 3);
        CollateralParams[] memory collateralParams = new CollateralParams[](numCollaterals);
        address[] memory tokens = new address[](numCollaterals);
        address[] memory oracles = new address[](numCollaterals);
        for (uint256 i = 0; i < numCollaterals; i++) {
            tokens[i] = address(new ERC20Mock(18));
            oracles[i] = address(new OracleMock());
        }
        // Sort tokens ascending (bubble sort)
        for (uint256 i = 0; i < numCollaterals; i++) {
            for (uint256 j = i + 1; j < numCollaterals; j++) {
                if (tokens[i] > tokens[j]) {
                    (tokens[i], tokens[j]) = (tokens[j], tokens[i]);
                    (oracles[i], oracles[j]) = (oracles[j], oracles[i]);
                }
            }
        }
        for (uint256 i = 0; i < numCollaterals; i++) {
            collateralParams[i] =
                CollateralParams({token: tokens[i], lltv: 1 ether, liquidationCursor: 0.25e18, oracle: oracles[i]});
        }
        offer.market.collateralParams = collateralParams;
        offer.market.maturity = bound(vm.randomUint(), vm.getBlockTimestamp(), type(uint48).max - 1);
        offer.market.rcfThreshold = 0;
        offer.market.enterGate = address(0);
        offer.market.liquidatorGate = address(0);

        offer.start = bound(vm.randomUint(), 0, vm.getBlockTimestamp());
        offer.expiry = bound(vm.randomUint(), offer.start, type(uint48).max);
        offer.tick = bound(vm.randomUint(), 0, MAX_TICK);
        offer.callback = address(adapter);
        offer.callbackData = bytes("");
        offer.receiverIfMakerIsSeller = address(adapter);
        offer.ratifier = address(adapter);
        offer.reduceOnly = false;
        offer.maxUnits = 0;
        offer.maxAssets = 0;
    }

    function testMaxNetSellRateDefault() public {
        MidnightAdapter newAdapter = MidnightAdapter(
            factory.createMidnightAdapter(address(parentVault), allDurations, address(0), bytes32("default"))
        );
        assertEq(newAdapter.maxNetSellRate(), 0, "sales below face value blocked by default");
    }

    function testShortfallAllowanceDefault() public {
        MidnightAdapter newAdapter = MidnightAdapter(
            factory.createMidnightAdapter(address(parentVault), allDurations, address(0), bytes32("default"))
        );
        assertEq(newAdapter.shortfallAllowance(), 0, "sales with shortfall blocked by default");
    }

    function testMaxNetSellRateZeroBlocksTakerSale() public {
        Offer memory initial = buy(30 days, 1e18, discountTick);
        uint256 tick = MAX_TICK - DEFAULT_TICK_SPACING;
        Offer memory buyOffer = makeExternalOffer(initial.market, true, 1e18, tick);

        setMaxNetSellRate(0);
        vm.expectRevert(IMidnightAdapterBase.NetSellRateTooHigh.selector);
        vm.prank(signerAllocator);
        adapter.take(buyOffer, "", 1e18, "");
    }

    function testMaxNetSellRateZeroBlocksMakerSale() public {
        Offer memory initial = buy(30 days, 1e18, discountTick);
        uint256 tick = MAX_TICK - DEFAULT_TICK_SPACING;
        Offer memory sellOffer = makeSellOffer(initial.market, 1e18, tick);
        deal(address(loanToken), taker, 1e18);

        setMaxNetSellRate(0);
        vm.expectRevert(IMidnightAdapterBase.NetSellRateTooHigh.selector);
        take(sellOffer);
    }

    function testMaxNetSellRateZeroAllowsTakerSaleAtOne() public {
        Offer memory initial = buy(30 days, 1e18, MAX_TICK);
        Offer memory buyOffer = makeExternalOffer(initial.market, true, 1e18, MAX_TICK);
        bytes32 marketId = _marketId(initial.market);
        uint256 netCreditBefore = adapter.marketData(marketId).netCredit;

        setMaxNetSellRate(0);
        vm.prank(signerAllocator);
        adapter.take(buyOffer, "", 1e18, "");

        assertEq(adapter.marketData(marketId).netCredit, netCreditBefore - 1e18, "net credit");
    }

    function testMaxNetSellRateZeroAllowsMakerSaleAtOne() public {
        Offer memory initial = buy(30 days, 1e18, MAX_TICK);
        Offer memory sellOffer = makeSellOffer(initial.market, 1e18, MAX_TICK);
        bytes32 marketId = _marketId(initial.market);
        uint256 netCreditBefore = adapter.marketData(marketId).netCredit;
        deal(address(loanToken), taker, 1e18);

        setMaxNetSellRate(0);
        take(sellOffer);

        assertEq(adapter.marketData(marketId).netCredit, netCreditBefore - 1e18, "net credit");
    }

    function testMaxNetSellRateDoesNotBlockForceDeallocate() public {
        Offer memory initial = buy(30 days, 1e18, MAX_TICK);
        deal(address(loanToken), address(this), 0.25e18);

        setMaxNetSellRate(0);
        forceDeallocate(initial.market, 0.25e18);
        assertEq(adapter.marketData(_marketId(initial.market)).netCredit, 0.75e18);
    }

    /// @dev maxNetSellRate = 0 requires sale proceeds to cover the sold net credit (face value).
    function testMaxNetSellRateZeroWithContinuousFee() public {
        midnight.setDefaultContinuousFee(address(loanToken), MAX_CONTINUOUS_FEE);
        Offer memory initial = buy(30 days, 1e18, discountTick);
        bytes32 marketId = _marketId(initial.market);
        (uint128 credit, uint128 pendingFee,) = midnight.updatePositionView(initial.market, marketId, address(adapter));
        assertGt(pendingFee, 0, "continuous fee accrued");
        uint256 sold = credit / 2;
        // Face value is the sold net credit: units sold minus the pending fee they release.
        uint256 soldNet = sold - uint256(pendingFee).mulDivUp(sold, credit);
        uint256 passTick = TickLib.priceToTick(soldNet * 1e18 / sold, DEFAULT_TICK_SPACING);
        uint256 failTick = passTick - DEFAULT_TICK_SPACING;
        assertGe(sold.mulDivDown(TickLib.tickToPrice(passTick), 1e18), soldNet, "pass proceeds cover net credit");
        assertLt(sold.mulDivDown(TickLib.tickToPrice(failTick), 1e18), soldNet, "fail proceeds below net credit");
        assertLt(TickLib.tickToPrice(passTick), 1e18, "proceeds below the units sold");
        deal(address(loanToken), taker, 2 * sold);

        setMaxNetSellRate(0);
        sellUnits(initial.market, sold, passTick);
        uint256 netCreditAfter = adapter.marketData(marketId).netCredit;
        vm.expectRevert(IMidnightAdapterBase.NetSellRateTooHigh.selector);
        sellUnits(initial.market, sold, failTick);
        assertEq(adapter.marketData(marketId).netCredit, netCreditAfter, "sale blocked");
    }

    /// @dev The sale is priced exactly at maxNetSellRate, so one tick lower reverts.
    function testMaxNetSellRateBoundary() public {
        uint256 price = TickLib.tickToPrice(MAX_TICK - 4);
        uint256 saleRate = (1e18 - price).mulDivUp(1e18, price * 30 days);

        deal(address(loanToken), address(parentVault), 1e18);
        Offer memory offer = buyAtDiscount(32 days, 1e18);
        skip(2 days);
        deal(address(loanToken), taker, 1e18);
        setMaxNetSellRate(saleRate - 1);

        vm.expectRevert(IMidnightAdapterBase.NetSellRateTooHigh.selector);
        sellUnits(offer.market, 1e18, MAX_TICK - 4);

        setMaxNetSellRate(saleRate);
        sellUnits(offer.market, 1e18, MAX_TICK - 4);

        assertEq(adapter.marketData(_marketId(offer.market)).netCredit, 0, "net credit");
        assertEq(adapter.realAssets(), 0, "real assets");
    }

    function testForceSellableOverridesMaxNetSellRate() public {
        Offer memory initial = buy(30 days, 1e18, discountTick);
        bytes32 marketId = _marketId(initial.market);
        uint256 tick = MAX_TICK - DEFAULT_TICK_SPACING;
        deal(address(loanToken), taker, 1e18);

        setMaxNetSellRate(0);
        vm.expectRevert(IMidnightAdapterBase.NetSellRateTooHigh.selector);
        sellUnits(initial.market, 1e18, tick);

        uint256 netCreditBefore = adapter.marketData(marketId).netCredit;
        setForceSellable(marketId);
        sellUnits(initial.market, 1e18, tick);
        assertEq(adapter.marketData(marketId).netCredit, netCreditBefore - 1e18, "net credit");
    }

    function testMaxNetSellRatePostMaturityRequiresFaceValue() public {
        Offer memory initial = buy(30 days, 2e18, MAX_TICK);
        bytes32 marketId = _marketId(initial.market);
        skip(31 days);
        deal(address(loanToken), taker, 2e18);

        vm.expectRevert(IMidnightAdapterBase.NetSellRateTooHigh.selector);
        sellUnits(initial.market, 1e18, MAX_TICK - DEFAULT_TICK_SPACING);

        sellUnits(initial.market, 1e18, MAX_TICK);
        assertEq(adapter.marketData(marketId).netCredit, 1e18, "net credit");
    }

    function testMinNetForceSellPriceDefault(bytes32 marketId) public view {
        assertEq(adapter.marketData(marketId).minNetForceSellPrice, 0, "no minimum price by default");
    }

    /// @dev The sale is priced exactly at minNetForceSellPrice, so one wei higher reverts.
    function testMinNetForceSellPriceBoundary(bool postMaturity) public {
        uint256 tick = MAX_TICK - 4;
        uint256 price = TickLib.tickToPrice(tick);
        Offer memory initial = buy(30 days, 1e18, MAX_TICK);
        bytes32 marketId = _marketId(initial.market);
        setForceSellable(marketId);
        if (postMaturity) skip(31 days);
        deal(address(loanToken), taker, 1e18);

        setMinNetForceSellPrice(marketId, price + 1);
        vm.expectRevert(IMidnightAdapterBase.ForceSellNetPriceTooLow.selector);
        sellUnits(initial.market, 1e18, tick);

        setMinNetForceSellPrice(marketId, price);
        sellUnits(initial.market, 1e18, tick);
        assertEq(adapter.marketData(marketId).netCredit, 0, "net credit");
        assertEq(adapter.marketData(marketId).minNetForceSellPrice, price, "min price retained");
    }

    function testMinNetForceSellPriceIgnoredInOtherMarkets() public {
        Offer memory initial = buy(30 days, 1e18, MAX_TICK);
        bytes32 marketId = _marketId(initial.market);
        deal(address(loanToken), taker, 1e18);

        setMinNetForceSellPrice(marketId, type(uint128).max);
        sellUnits(initial.market, 1e18, MAX_TICK);
        assertEq(adapter.marketData(marketId).netCredit, 0, "net credit");
    }

    function testMinNetForceSellPriceDoesNotBlockForceDeallocate() public {
        Offer memory initial = buy(30 days, 1e18, MAX_TICK);
        bytes32 marketId = _marketId(initial.market);
        deal(address(loanToken), address(this), 0.25e18);

        setForceSellable(marketId);
        setMinNetForceSellPrice(marketId, type(uint128).max);
        forceDeallocate(initial.market, 0.25e18);
        assertEq(adapter.marketData(marketId).netCredit, 0.75e18);
    }

    function testRatifyLoanAssetMismatch(uint256 seed, address otherToken) public {
        vm.setSeed(seed);
        Offer memory offer = _ratificationSetup();
        vm.assume(otherToken != offer.market.loanToken);
        offer.market.loanToken = otherToken;
        bytes32 _root = root(offer);
        bytes memory data = ratifierData(_root, signerAllocator);
        vm.expectRevert(IMidnightAdapterBase.LoanAssetMismatch.selector);
        adapter.isRatified(offer, data, taker);
    }

    function testRatifyNotMidnight(uint256 seed, address otherMidnight) public {
        vm.setSeed(seed);
        Offer memory offer = _ratificationSetup();
        vm.assume(otherMidnight != address(midnight));
        offer.market.midnight = otherMidnight;
        bytes32 _root = root(offer);
        bytes memory data = ratifierData(_root, signerAllocator);
        vm.expectRevert(IMidnightAdapterBase.NotMidnight.selector);
        adapter.isRatified(offer, data, taker);
    }

    function testRatifyIncorrectMaker(uint256 seed, address otherMaker) public {
        vm.setSeed(seed);
        Offer memory offer = _ratificationSetup();
        vm.assume(otherMaker != address(adapter));
        offer.maker = otherMaker;
        bytes32 _root = root(offer);
        bytes memory data = ratifierData(_root, signerAllocator);
        vm.expectRevert(IMidnightAdapterBase.IncorrectMaker.selector);
        adapter.isRatified(offer, data, taker);
    }

    function testRatifyIncorrectCallbackAddress(uint256 seed) public {
        vm.setSeed(seed);
        Offer memory offer = _ratificationSetup();
        offer.callback = address(0);
        bytes32 _root = root(offer);
        bytes memory data = ratifierData(_root, signerAllocator);
        vm.expectRevert(IMidnightAdapterBase.IncorrectCallbackAddress.selector);
        adapter.isRatified(offer, data, taker);
    }

    function testRatifyOK(uint256 seed) public {
        vm.setSeed(seed);
        Offer memory offer = _ratificationSetup();
        bytes32 _root = root(offer);
        bytes memory data = ratifierData(_root, signerAllocator);
        assertEq(adapter.isRatified(offer, data, taker), CALLBACK_SUCCESS, "callback success");
    }

    function testRatifySellOfferIgnoresReduceOnly(uint256 seed, bool reduceOnly) public {
        vm.setSeed(seed);
        Offer memory offer = _ratificationSetup();
        offer.buy = false;
        offer.reduceOnly = reduceOnly;
        bytes32 _root = HashLib.hashPriceRatifierV1Offer(offer, address(0));
        bytes memory data = ratifierData(_root, signerAllocator);
        assertEq(adapter.isRatified(offer, data, taker), CALLBACK_SUCCESS, "callback success");
    }

    function testRatifyIncorrectReceiver(uint256 seed, address otherReceiver) public {
        vm.setSeed(seed);
        vm.assume(otherReceiver != address(adapter));
        Offer memory offer = _ratificationSetup();
        offer.buy = false;
        offer.reduceOnly = true;
        offer.receiverIfMakerIsSeller = otherReceiver;
        bytes32 _root = root(offer);
        bytes memory data = ratifierData(_root, signerAllocator);
        vm.expectRevert(IMidnightAdapterBase.IncorrectReceiver.selector);
        adapter.isRatified(offer, data, taker);
    }

    function testSetIsSubRatifierUnauthorized(address caller, address subRatifier, bool newIsSubRatifier) public {
        vm.assume(!parentVault.isAllocator(caller));
        vm.assume(newIsSubRatifier || !parentVault.isSentinel(caller));
        vm.prank(caller);
        vm.expectRevert(IMidnightAdapterBase.NotAuthorized.selector);
        adapter.setIsSubRatifier(subRatifier, newIsSubRatifier);
    }

    function testSentinelCannotAddSubRatifier(address sentinel, address subRatifier) public {
        vm.assume(!parentVault.isAllocator(sentinel));
        stdstore.target(address(parentVault)).sig("isSentinel(address)").with_key(sentinel).checked_write(true);
        vm.prank(sentinel);
        vm.expectRevert(IMidnightAdapterBase.NotAuthorized.selector);
        adapter.setIsSubRatifier(subRatifier, true);
    }

    function testAllocatorSetIsSubRatifier(address subRatifier) public {
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.SetIsSubRatifier(signerAllocator, subRatifier, true);
        vm.prank(signerAllocator);
        adapter.setIsSubRatifier(subRatifier, true);
        assertTrue(adapter.isSubRatifier(subRatifier), "authorized");
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.SetIsSubRatifier(signerAllocator, subRatifier, false);
        vm.prank(signerAllocator);
        adapter.setIsSubRatifier(subRatifier, false);
        assertFalse(adapter.isSubRatifier(subRatifier), "unauthorized");
    }

    function testSentinelCanRemoveSubRatifier(address sentinel) public {
        stdstore.target(address(parentVault)).sig("isSentinel(address)").with_key(sentinel).checked_write(true);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.SetIsSubRatifier(sentinel, address(priceRatifier), false);
        vm.prank(sentinel);
        adapter.setIsSubRatifier(address(priceRatifier), false);
        assertFalse(adapter.isSubRatifier(address(priceRatifier)), "removed by sentinel");
    }

    function testRatifySubRatifierNotSet(uint256 seed, address subRatifier) public {
        vm.setSeed(seed);
        vm.assume(!adapter.isSubRatifier(subRatifier));
        Offer memory offer = _ratificationSetup();
        vm.expectRevert(IMidnightAdapterBase.SubRatifierNotSet.selector);
        adapter.isRatified(offer, abi.encode(subRatifier, bytes("")), taker);
    }

    function testRogueSubRatifierCannotBypassShapeChecks() public {
        address attacker = makeAddr("attacker");
        addSubRatifier(adapter, address(this));
        bytes memory rogueData = abi.encode(address(this), bytes(""));

        Offer memory bought = buy(30 days, 1e18);
        Offer memory offer = makeSellOffer(bought.market, 0, MAX_TICK);
        offer.maxUnits =
            uint128(TakeAmountsLib.sellerAssetsToUnits(address(midnight), _marketId(bought.market), offer, 0.5e18));

        offer.receiverIfMakerIsSeller = attacker;
        vm.prank(taker);
        vm.expectRevert(IMidnightAdapterBase.IncorrectReceiver.selector);
        midnight.take(offer, rogueData, offer.maxUnits, taker, address(0), address(0), "");
        offer.receiverIfMakerIsSeller = address(adapter);

        offer.callback = address(0);
        vm.prank(taker);
        vm.expectRevert(IMidnightAdapterBase.IncorrectCallbackAddress.selector);
        midnight.take(offer, rogueData, offer.maxUnits, taker, address(0), address(0), "");
        offer.callback = address(adapter);

        // The rogue sub-ratifier does approve the same offer once well-shaped.
        vm.prank(taker);
        midnight.take(offer, rogueData, offer.maxUnits, taker, address(0), address(0), "");
    }

    function testDisableSubRatifierBlocksTake() public {
        Offer memory offer = makeBuyOffer(30 days, 1e18, discountTick);
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        midnight.supplyCollateral(offer.market, 1, offer.maxUnits, taker);
        bytes memory data = ratify([offer], signerAllocator);

        vm.prank(signerAllocator);
        adapter.setIsSubRatifier(address(priceRatifier), false);
        vm.prank(taker);
        vm.expectRevert(IMidnightAdapterBase.SubRatifierNotSet.selector);
        midnight.take(offer, data, offer.maxUnits, taker, taker, address(0), "");

        addSubRatifier(adapter, address(priceRatifier));
        vm.prank(taker);
        midnight.take(offer, data, offer.maxUnits, taker, taker, address(0), "");
        assertGt(adapter.realAssets(), 0, "position opened");
    }

    function testGarbageSubRatifierRatifierFailed() public {
        GarbageSubRatifier garbage = new GarbageSubRatifier();
        addSubRatifier(adapter, address(garbage));
        Offer memory offer = makeBuyOffer(30 days, 1e18, discountTick);
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        midnight.supplyCollateral(offer.market, 1, offer.maxUnits, taker);
        bytes memory data = abi.encode(address(garbage), bytes(""));
        assertEq(adapter.isRatified(offer, data, taker), bytes32(uint256(1)), "return value forwarded");
        vm.prank(taker);
        vm.expectRevert(IMidnight.RatifierFailed.selector);
        midnight.take(offer, data, offer.maxUnits, taker, taker, address(0), "");
    }

    /* MAX MARKETS */

    function testIncreaseMaxMarketsNotTimelocked(address caller, uint256 newMaxMarkets) public {
        vm.expectRevert(IMidnightAdapterBase.DataNotTimelocked.selector);
        vm.prank(caller);
        adapter.increaseMaxMarkets(newMaxMarkets);
    }

    function testIncreaseMaxMarketsSubmitNotCurator(address caller) public {
        vm.assume(caller != curator);
        vm.expectRevert(IMidnightAdapterBase.NotAuthorized.selector);
        vm.prank(caller);
        adapter.submit(abi.encodeCall(IMidnightAdapterBase.increaseMaxMarkets, (256)));
    }

    function testIncreaseMaxMarketsAuthorized(uint256 oldMaxMarkets, uint256 newMaxMarkets) public {
        oldMaxMarkets = bound(oldMaxMarkets, 0, 256);
        newMaxMarkets = bound(newMaxMarkets, oldMaxMarkets, 256);
        vm.prank(curator);
        adapter.decreaseMaxMarkets(oldMaxMarkets);

        vm.prank(curator);
        adapter.submit(abi.encodeCall(IMidnightAdapterBase.increaseMaxMarkets, (newMaxMarkets)));
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.IncreaseMaxMarkets(newMaxMarkets);
        adapter.increaseMaxMarkets(newMaxMarkets);
        assertEq(adapter.maxMarkets(), newMaxMarkets, "maxMarkets");
        assertEq(adapter.marketIdsLength(), 0, "empty adapter");
    }

    function testIncreaseMaxMarketsTimelock() public {
        vm.prank(curator);
        adapter.decreaseMaxMarkets(0);
        submitTimelock(IMidnightAdapterBase.increaseMaxMarkets.selector, 1 days);
        bytes memory data = abi.encodeCall(IMidnightAdapterBase.increaseMaxMarkets, (256));
        vm.prank(curator);
        adapter.submit(data);

        skip(1 days - 1);
        vm.expectRevert(IMidnightAdapterBase.TimelockNotExpired.selector);
        adapter.increaseMaxMarkets(256);
        assertEq(adapter.maxMarkets(), 0, "unchanged before expiry");

        skip(1);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.IncreaseMaxMarkets(256);
        adapter.increaseMaxMarkets(256);
        assertEq(adapter.maxMarkets(), 256, "maxMarkets");
        assertEq(adapter.executableAt(data), 0, "executableAt");
        vm.expectRevert(IMidnightAdapterBase.DataNotTimelocked.selector);
        adapter.increaseMaxMarkets(256);
    }

    function testIncreaseMaxMarketsNotIncreasing(uint256 newMaxMarkets) public {
        newMaxMarkets = bound(newMaxMarkets, 0, 255);
        vm.prank(curator);
        adapter.submit(abi.encodeCall(IMidnightAdapterBase.increaseMaxMarkets, (newMaxMarkets)));
        vm.expectRevert(IMidnightAdapterBase.MaxMarketsNotIncreasing.selector);
        adapter.increaseMaxMarkets(newMaxMarkets);
        assertEq(adapter.maxMarkets(), 256, "unchanged cap");
    }

    function testIncreaseMaxMarketsAboveLimit() public {
        vm.prank(curator);
        adapter.submit(abi.encodeCall(IMidnightAdapterBase.increaseMaxMarkets, (257)));
        vm.expectRevert(IMidnightAdapterBase.InvalidMaxMarkets.selector);
        adapter.increaseMaxMarkets(257);
        assertEq(adapter.maxMarkets(), 256, "unchanged cap");
    }

    function testDecreaseMaxMarketsNotAuthorized(address caller) public {
        vm.assume(caller != curator && !parentVault.isSentinel(caller));
        vm.expectRevert(IMidnightAdapterBase.NotAuthorized.selector);
        vm.prank(caller);
        adapter.decreaseMaxMarkets(1);
    }

    function testDecreaseMaxMarketsImmediate(uint256 newMaxMarkets, bool asSentinel) public {
        newMaxMarkets = bound(newMaxMarkets, 0, 256);
        submitTimelock(IMidnightAdapterBase.decreaseMaxMarkets.selector, 1 days);
        address caller = curator;
        if (asSentinel) {
            caller = makeAddr("maxMarketsSentinel");
            stdstore.target(address(parentVault)).sig("isSentinel(address)").with_key(caller).checked_write(true);
        }

        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.DecreaseMaxMarkets(caller, newMaxMarkets);
        vm.prank(caller);
        adapter.decreaseMaxMarkets(newMaxMarkets);
        assertEq(adapter.maxMarkets(), newMaxMarkets, "maxMarkets");
    }

    function testDecreaseMaxMarketsNotDecreasing() public {
        vm.startPrank(curator);
        adapter.decreaseMaxMarkets(1);
        vm.expectRevert(IMidnightAdapterBase.MaxMarketsNotDecreasing.selector);
        adapter.decreaseMaxMarkets(2);
        vm.expectRevert(IMidnightAdapterBase.MaxMarketsNotDecreasing.selector);
        adapter.decreaseMaxMarkets(257);
        vm.stopPrank();
        assertEq(adapter.maxMarkets(), 1, "unchanged cap");
    }

    function testDecreaseMaxMarketsZero() public {
        Offer memory held = buy(7 days, 1e18);
        vm.prank(curator);
        adapter.decreaseMaxMarkets(0);
        assertEq(adapter.maxMarkets(), 0, "zero cap");
        assertEq(adapter.marketIdsLength(), 1, "existing market preserved");

        Offer memory next = makeBuyOffer(14 days, 1e18, MAX_TICK);
        next.expiry += 1 days;
        midnight.supplyCollateral(next.market, 0, next.maxUnits, taker);
        midnight.supplyCollateral(next.market, 1, next.maxUnits, taker);
        vm.expectRevert(IMidnightAdapterBase.TooManyMarkets.selector);
        take(next);

        buyAdditionalCredit(held.market, 1e18);
        deal(address(loanToken), address(this), 0.5e18);
        forceDeallocate(held.market, 0.5e18);
        assertEq(midnight.credit(_marketId(held.market), address(this)), 0.5e18, "in-kind credit");
        sellUnits(held.market, 1.5e18, MAX_TICK);
        assertEq(adapter.marketIdsLength(), 0, "existing market exited");
        vm.expectRevert(IMidnightAdapterBase.TooManyMarkets.selector);
        take(next);

        submitTimelock(IMidnightAdapterBase.increaseMaxMarkets.selector, 1 days);
        vm.prank(curator);
        adapter.submit(abi.encodeCall(IMidnightAdapterBase.increaseMaxMarkets, (1)));
        vm.expectRevert(IMidnightAdapterBase.TimelockNotExpired.selector);
        adapter.increaseMaxMarkets(1);
        skip(1 days);
        adapter.increaseMaxMarkets(1);
        take(next);
        assertMarkets([_marketId(next.market)]);
    }

    /* MAX TTM */

    function testIncreaseMaxTtmNotTimelocked(address caller, uint256 newMaxTtm) public {
        vm.expectRevert(IMidnightAdapterBase.DataNotTimelocked.selector);
        vm.prank(caller);
        adapter.increaseMaxTtm(newMaxTtm);
    }

    function testIncreaseMaxTtmAuthorized(uint256 oldMaxTtm, uint256 newMaxTtm) public {
        oldMaxTtm = bound(oldMaxTtm, 0, type(uint128).max);
        newMaxTtm = bound(newMaxTtm, oldMaxTtm, type(uint128).max);
        setUpMaxTtm(oldMaxTtm);
        vm.prank(curator);
        adapter.submit(abi.encodeCall(IMidnightAdapterBase.increaseMaxTtm, (newMaxTtm)));
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.IncreaseMaxTtm(newMaxTtm);
        adapter.increaseMaxTtm(newMaxTtm);
        assertEq(adapter.maxTtm(), newMaxTtm, "maxTtm");
    }

    function testIncreaseMaxTtmTooLow(uint256 oldMaxTtm) public {
        oldMaxTtm = bound(oldMaxTtm, 1, type(uint128).max);
        setUpMaxTtm(oldMaxTtm);
        uint256 newMaxTtm = oldMaxTtm - 1;
        vm.prank(curator);
        adapter.submit(abi.encodeCall(IMidnightAdapterBase.increaseMaxTtm, (newMaxTtm)));
        vm.expectRevert(IMidnightAdapterBase.MaxTtmTooLow.selector);
        adapter.increaseMaxTtm(newMaxTtm);
    }

    function testIncreaseMaxTtmOverflow(uint256 newMaxTtm) public {
        newMaxTtm = bound(newMaxTtm, uint256(type(uint128).max) + 1, type(uint256).max);
        vm.prank(curator);
        adapter.submit(abi.encodeCall(IMidnightAdapterBase.increaseMaxTtm, (newMaxTtm)));
        vm.expectRevert(ErrorsLib.CastOverflow.selector);
        adapter.increaseMaxTtm(newMaxTtm);
    }

    function testDecreaseMaxTtmNotAuthorized(address caller) public {
        vm.assume(caller != curator && !parentVault.isSentinel(caller));
        vm.expectRevert(IMidnightAdapterBase.NotAuthorized.selector);
        vm.prank(caller);
        adapter.decreaseMaxTtm(0);
    }

    function testDecreaseMaxTtm(uint256 oldMaxTtm, uint256 newMaxTtm, bool sentinel) public {
        oldMaxTtm = bound(oldMaxTtm, 1, type(uint128).max);
        newMaxTtm = bound(newMaxTtm, 0, oldMaxTtm);
        setUpMaxTtm(oldMaxTtm);

        address caller = curator;
        if (sentinel) {
            caller = makeAddr("maxTtmSentinel");
            stdstore.target(address(parentVault)).sig("isSentinel(address)").with_key(caller).checked_write(true);
        }

        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.DecreaseMaxTtm(caller, newMaxTtm);
        vm.prank(caller);
        adapter.decreaseMaxTtm(newMaxTtm);
        assertEq(adapter.maxTtm(), newMaxTtm, "maxTtm");
    }

    function testDecreaseMaxTtmTooHigh(uint256 oldMaxTtm) public {
        oldMaxTtm = bound(oldMaxTtm, 0, type(uint128).max - 1);
        setUpMaxTtm(oldMaxTtm);
        uint256 newMaxTtm = oldMaxTtm + 1;
        vm.expectRevert(IMidnightAdapterBase.MaxTtmTooHigh.selector);
        vm.prank(curator);
        adapter.decreaseMaxTtm(newMaxTtm);
    }

    function testMaxTtmUpdatesApplyToSignedOffer() public {
        Offer memory offer = makeBuyOffer(30 days, 1e18, MAX_TICK);
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        bytes memory data = ratify([offer], signerAllocator);
        setUpMaxTtm(30 days - 1);

        vm.expectRevert(IMidnightAdapterBase.BuyTtmTooHigh.selector);
        this.takeWithAccrual(offer, data, taker, address(0));
        assertEq(midnight.consumed(address(adapter), offer.group), 0, "offer not consumed");

        setUpMaxTtm(30 days);
        this.takeWithAccrual(offer, data, taker, address(0));
        assertEq(adapter.marketData(_marketId(offer.market)).netCredit, offer.maxUnits, "increased maxTtm accepted");
    }

    function testMaxTtmBoundary(uint256 maxTtm, bool takerBuy) public {
        maxTtm = bound(maxTtm, 1, 365 days);
        setUpMaxTtm(maxTtm);
        Offer memory offer = makeBuyOffer(maxTtm + 1, 1e18, MAX_TICK);
        if (takerBuy) {
            offer = makeExternalOffer(offer.market, false, 1e18, MAX_TICK);
        } else {
            midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        }
        offer.expiry = offer.market.maturity;
        uint256 balanceBefore = loanToken.balanceOf(address(parentVault));

        if (takerBuy) {
            vm.prank(signerAllocator);
            vm.expectRevert(IMidnightAdapterBase.BuyTtmTooHigh.selector);
            adapter.take(offer, "", offer.maxUnits, abi.encode(address(0), address(0), bytes("")));
        } else {
            vm.expectRevert(IMidnightAdapterBase.BuyTtmTooHigh.selector);
            take(offer);
        }
        assertEq(adapter.marketIdsLength(), 0, "failed buy leaves no markets");
        assertEq(parentVault.allocation(adapter.adapterId()), 0, "failed buy leaves no allocation");
        assertEq(loanToken.balanceOf(address(parentVault)), balanceBefore, "failed buy leaves funds unchanged");
        assertEq(midnight.consumed(offer.maker, offer.group), 0, "offer not consumed");

        skip(1);
        if (takerBuy) {
            vm.prank(signerAllocator);
            adapter.take(offer, "", offer.maxUnits, abi.encode(address(0), address(0), bytes("")));
        } else {
            take(offer);
        }
        assertEq(adapter.marketData(_marketId(offer.market)).netCredit, offer.maxUnits, "remaining duration accepted");
        assertEq(parentVault.allocation(adapter.adapterId()), offer.maxUnits, "allocation");
        assertEq(loanToken.balanceOf(address(parentVault)), balanceBefore - 1e18, "paid assets");
    }

    function testMaxTtmCoversMidnightMaturityLimitAfter2106() public {
        vm.warp(uint256(type(uint32).max) + 1);
        Offer memory offer = buy(100 * 365 days, 1e18);

        MarketData memory data = adapter.marketData(_marketId(offer.market));
        assertEq(data.netCredit, offer.maxUnits);
        assertEq(data.maturity, vm.getBlockTimestamp() + 100 * 365 days);
        assertEq(adapter.maxTtm(), type(uint32).max);
    }

    function testMaxTtmZero() public {
        setUpMaxTtm(0);
        Offer memory offer = makeBuyOffer(1, 1e18, MAX_TICK);
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        vm.expectRevert(IMidnightAdapterBase.BuyTtmTooHigh.selector);
        take(offer);
    }

    function testMaxTtmDoesNotRestrictSells(uint256 maxTtm, bool takerSale) public {
        maxTtm = bound(maxTtm, 1, 365 days);
        setUpMaxTtm(maxTtm);
        Offer memory offer = buy(maxTtm, 1e18);
        setUpMaxTtm(0);
        if (takerSale) {
            Offer memory buyOffer = makeExternalOffer(offer.market, true, 1e18, MAX_TICK);
            vm.prank(signerAllocator);
            adapter.take(buyOffer, "", buyOffer.maxUnits, "");
        } else {
            sell(offer.market, offer.maxUnits);
        }

        assertEq(adapter.marketData(_marketId(offer.market)).netCredit, 0, "sell accepted");
        assertEq(parentVault.allocation(adapter.adapterId()), 0, "allocation cleared");
    }

    /* FACTORY */

    function testFactoryCreateMidnightAdapter(bytes32 preSalt) public {
        VaultV2Mock newVault = new VaultV2Mock(address(loanToken), owner, curator, signerAllocator, address(0));

        bytes32 initCodeHash = keccak256(
            abi.encodePacked(
                type(MidnightAdapter).creationCode,
                abi.encode(address(newVault), address(midnight), allDurations, address(0))
            )
        );
        bytes32 salt = keccak256(abi.encode(preSalt, address(this)));
        address expected =
            address(uint160(uint256(keccak256(abi.encodePacked(uint8(0xff), address(factory), salt, initCodeHash)))));
        vm.expectEmit(address(factory));
        emit IMidnightAdapterFactory.CreateMidnightAdapter(
            address(this), address(newVault), allDurations, preSalt, expected, address(0)
        );
        address newAdapter = factory.createMidnightAdapter(address(newVault), allDurations, address(0), preSalt);

        assertEq(newAdapter, expected, "expected address");
        assertTrue(factory.isCreated(newAdapter), "isCreated");
        assertEq(IMidnightAdapter(newAdapter).factory(), address(factory), "factory");
        assertEq(IMidnightAdapter(newAdapter).parentVault(), address(newVault), "parentVault");
        assertEq(IMidnightAdapter(newAdapter).midnight(), address(midnight), "midnight");
        assertEq(IMidnightAdapter(newAdapter).durations(), allDurations, "durations");
        assertEq(IMidnightAdapter(newAdapter).maxTtm(), 0, "default maxTtm");
        assertEq(IMidnightAdapter(newAdapter).maxMarkets(), 0, "default maxMarkets");
        assertTrue(midnight.isAuthorized(newAdapter, newAdapter), "adapter is its own ratifier");

        vm.expectRevert();
        factory.createMidnightAdapter(address(newVault), allDurations, address(0), preSalt);

        bytes32 differentPreSalt = bytes32(uint256(preSalt) ^ 1);
        address otherAdapter =
            factory.createMidnightAdapter(address(newVault), allDurations, address(0), differentPreSalt);
        assertTrue(otherAdapter != newAdapter, "different preSalts create different adapters");
        assertTrue(factory.isCreated(newAdapter), "first adapter registered");
        assertTrue(factory.isCreated(otherAdapter), "different preSalt adapter registered");

        address otherCaller = makeAddr("other");
        vm.prank(otherCaller);
        address otherCallerAdapter = factory.createMidnightAdapter(address(newVault), allDurations, address(0), preSalt);
        assertTrue(otherCallerAdapter != newAdapter, "different callers create different adapters");
        assertTrue(factory.isCreated(otherCallerAdapter), "other caller adapter registered");

        uint256[] memory singleDuration = new uint256[](1);
        singleDuration[0] = allDurations[0];
        address otherDurationsAdapter =
            factory.createMidnightAdapter(address(newVault), singleDuration, address(0), preSalt);
        assertTrue(otherDurationsAdapter != newAdapter, "different durations create different adapters");
        assertEq(IMidnightAdapter(otherDurationsAdapter).durations(), singleDuration, "durations");
        assertTrue(factory.isCreated(otherDurationsAdapter), "other durations adapter registered");
    }

    function testFactoryConstructor() public {
        address expectedFactory = vm.computeCreateAddress(address(this), vm.getNonce(address(this)));
        vm.expectEmit();
        emit IMidnightAdapterFactory.CreateMidnightAdapterFactory(address(midnight));
        MidnightAdapterFactory newFactory = new MidnightAdapterFactory(address(midnight));
        assertEq(address(newFactory), expectedFactory);
        assertEq(newFactory.midnight(), address(midnight), "midnight");
    }

    function testFactoryAllowsZeroEnterGateFactory() public {
        MidnightAdapterFactory newFactory = new MidnightAdapterFactory(address(midnight));

        address created = newFactory.createMidnightAdapter(address(parentVault), allDurations, address(0), bytes32(0));
        assertEq(IMidnightAdapter(created).enterGateFactory(), address(0));
    }

    function testFactoryUsesPassedGateFactory(bytes32 preSalt) public {
        address gateFactory = address(new IKRCompatibleEnterGateFactory());
        MidnightAdapterFactory newFactory = new MidnightAdapterFactory(address(midnight));
        assertGt(gateFactory.code.length, 0);

        bytes32 initCodeHash = keccak256(
            abi.encodePacked(
                type(MidnightAdapter).creationCode,
                abi.encode(address(parentVault), address(midnight), allDurations, gateFactory)
            )
        );
        bytes32 salt = keccak256(abi.encode(preSalt, address(this)));
        address expectedAdapter = vm.computeCreate2Address(salt, initCodeHash, address(newFactory));
        vm.expectEmit(address(newFactory));
        emit IMidnightAdapterFactory.CreateMidnightAdapter(
            address(this), address(parentVault), allDurations, preSalt, expectedAdapter, gateFactory
        );
        address created = newFactory.createMidnightAdapter(address(parentVault), allDurations, gateFactory, preSalt);

        assertEq(created, expectedAdapter);
        assertEq(IMidnightAdapter(created).enterGateFactory(), gateFactory);
        assertTrue(newFactory.isCreated(created));

        address otherGateFactory = address(new IKRCompatibleEnterGateFactory());
        address otherCreated =
            newFactory.createMidnightAdapter(address(parentVault), allDurations, otherGateFactory, preSalt);
        assertNotEq(otherCreated, created);
        assertEq(IMidnightAdapter(otherCreated).enterGateFactory(), otherGateFactory);
        assertTrue(newFactory.isCreated(otherCreated));

        vm.expectRevert();
        newFactory.createMidnightAdapter(address(parentVault), allDurations, gateFactory, preSalt);
    }

    function testFactoryDifferentSalts(bytes32 firstPreSalt, bytes32 secondPreSalt) public {
        vm.assume(firstPreSalt != secondPreSalt);
        MidnightAdapterFactory newFactory = new MidnightAdapterFactory(address(midnight));
        address first = newFactory.createMidnightAdapter(address(parentVault), allDurations, address(0), firstPreSalt);
        address second = newFactory.createMidnightAdapter(address(parentVault), allDurations, address(0), secondPreSalt);

        assertNotEq(first, second);
        assertTrue(newFactory.isCreated(first));
        assertTrue(newFactory.isCreated(second));
    }

    function testConstructorTooManyDurations() public {
        VaultV2Mock newVault = new VaultV2Mock(address(loanToken), owner, curator, signerAllocator, address(0));

        uint256[] memory durations = new uint256[](adapter.MAX_DURATIONS() + 1);
        for (uint256 i; i < durations.length; i++) {
            durations[i] = i + 1;
        }
        vm.expectRevert(IMidnightAdapterBase.TooManyDurations.selector);
        factory.createMidnightAdapter(address(newVault), durations, address(0), bytes32(0));
    }

    function testConstructorZeroMaxMarkets() public {
        adapter = IMidnightAdapter(
            factory.createMidnightAdapter(address(parentVault), allDurations, address(0), bytes32("zero"))
        );
        storedOffer.maker = address(adapter);
        storedOffer.ratifier = address(adapter);
        disableDurationCaps(adapter);
        setUpMaxTtm(type(uint32).max);
        addSubRatifier(adapter, address(priceRatifier));
        assertEq(adapter.maxMarkets(), 0, "initial zero cap");
        assertEq(adapter.marketIdsLength(), 0, "empty adapter");

        Offer memory offer = makeBuyOffer(7 days, 1e18, MAX_TICK);
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        midnight.supplyCollateral(offer.market, 1, offer.maxUnits, taker);
        vm.expectRevert(IMidnightAdapterBase.TooManyMarkets.selector);
        take(offer);

        setUpMaxMarkets(adapter, 1);
        take(offer);
        assertMarkets([_marketId(offer.market)]);
    }

    function testConstructorDurationTooHigh(uint256 value) public {
        VaultV2Mock newVault = new VaultV2Mock(address(loanToken), owner, curator, signerAllocator, address(0));

        value = bound(value, uint256(type(uint32).max) + 1, type(uint256).max);
        uint256[] memory durations = new uint256[](1);
        durations[0] = value;
        vm.expectRevert(IMidnightAdapterBase.DurationTooHigh.selector);
        factory.createMidnightAdapter(address(newVault), durations, address(0), bytes32(0));
    }

    function testConstructorZeroDuration() public {
        VaultV2Mock newVault = new VaultV2Mock(address(loanToken), owner, curator, signerAllocator, address(0));

        uint256[] memory durations = new uint256[](1);
        vm.expectRevert(IMidnightAdapterBase.DurationsNotIncreasing.selector);
        factory.createMidnightAdapter(address(newVault), durations, address(0), bytes32(0));
    }

    function testConstructorDurationsNotIncreasing(uint32 first, uint32 second) public {
        VaultV2Mock newVault = new VaultV2Mock(address(loanToken), owner, curator, signerAllocator, address(0));

        first = uint32(bound(first, 1, type(uint32).max));
        second = uint32(bound(second, 0, first));
        uint256[] memory durations = new uint256[](2);
        durations[0] = first;
        durations[1] = second;
        vm.expectRevert(IMidnightAdapterBase.DurationsNotIncreasing.selector);
        factory.createMidnightAdapter(address(newVault), durations, address(0), bytes32(0));
    }

    /* DURATIONS */

    function testConstructorEvent(bool withEnterGateFactory) public {
        VaultV2Mock newVault = new VaultV2Mock(address(loanToken), owner, curator, signerAllocator, address(0));
        address gateFactory = withEnterGateFactory ? makeAddr("enterGateFactory") : address(0);

        vm.expectEmit();
        emit IMidnightAdapterBase.Constructor(address(newVault), address(midnight), allDurations, gateFactory);
        factory.createMidnightAdapter(address(newVault), allDurations, gateFactory, bytes32(0));
    }

    function testConstructorGetters() public view {
        assertEq(adapter.factory(), address(factory), "factory");
        assertEq(adapter.asset(), address(loanToken), "asset");
        assertEq(adapter.parentVault(), address(parentVault), "parentVault");
        assertEq(adapter.midnight(), address(midnight), "midnight");
        assertEq(loanToken.allowance(address(adapter), address(midnight)), 0, "midnight allowance");
        assertEq(loanToken.allowance(address(adapter), address(parentVault)), 0, "vault allowance");
        assertEq(adapter.maxTtm(), type(uint32).max, "maxTtm");
        assertEq(adapter.skimRecipient(), address(0), "skimRecipient");
        assertEq(adapter.durationsLength(), allDurations.length, "durationsLength");
        assertEq(adapter.minNetBuyRate(), 0, "minNetBuyRate");
        bytes32 expectedPackedDurations;
        for (uint256 i = 0; i < allDurations.length; i++) {
            expectedPackedDurations |= bytes32(allDurations[i] << (32 * i));
        }
        assertEq(adapter.packedDurations(), expectedPackedDurations, "packedDurations");
    }

    function testNoDurations() public {
        VaultV2Mock vault = new VaultV2Mock(address(loanToken), owner, curator, signerAllocator, address(0));
        IMidnightAdapter noDurations =
            IMidnightAdapter(factory.createMidnightAdapter(address(vault), new uint256[](0), address(0), bytes32(0)));
        vm.prank(curator);
        noDurations.submit(abi.encodeCall(IMidnightAdapterBase.increaseMaxTtm, (type(uint32).max)));
        noDurations.increaseMaxTtm(type(uint32).max);
        setUpMaxMarkets(noDurations, noDurations.MAX_MAX_MARKETS());
        vm.prank(signerAllocator);
        noDurations.setIsSubRatifier(address(priceRatifier), true);
        deal(address(loanToken), address(vault), 1_000_000e18);

        Offer memory offer = makeBuyOffer(7 days, 1e18, MAX_TICK);
        offer.maker = address(noDurations);
        offer.callback = address(noDurations);
        offer.ratifier = address(noDurations);
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        midnight.supplyCollateral(offer.market, 1, offer.maxUnits, taker);
        bytes32 _root = root([offer]);
        vm.prank(signerAllocator);
        priceRatifier.setIsRootRatified(address(noDurations), _root, true, signerAllocator);
        bytes memory data = abi.encode(address(priceRatifier), abi.encode(_root, 0, proof([offer]), address(0)));
        this.takeWithAccrual(offer, data, taker, address(0));

        assertEq(noDurations.marketData(_marketId(offer.market)).netCredit, offer.maxUnits, "buy works");
        assertEq(noDurations.durations(), new uint256[](0), "durations");
        assertEq(noDurations.durationAllocations(0), new uint256[](0), "durationAllocations");
        vm.expectRevert(IMidnightAdapterBase.InvalidLength.selector);
        noDurations.durationAllocations(1);
    }

    /* INTERNAL DURATION CAPS */

    /// forge-config: default.isolate = true
    function testDurationAbsoluteCapExceeded() public {
        setUpRealVault();
        decreaseDurationAbsoluteCap(1, 1e18);

        Offer memory overCap = fundedDurationOffer(7 days, 1.1e18);
        vm.expectRevert(IMidnightAdapterBase.DurationAbsoluteCapExceeded.selector);
        take(overCap);

        take(fundedDurationOffer(7 days, 1e18));
        take(fundedDurationOffer(6 days, 2e18));
        assertEq(storedDurationAllocations(adapter)[1], 1e18, "7 day absolute cap");
    }

    /// forge-config: default.isolate = true
    function testDurationAbsoluteCapZeroRejectsZeroUnitBuy() public {
        setUpRealVault();
        decreaseDurationAbsoluteCap(1, 0);
        Offer memory offer = fundedDurationOffer(7 days, 1e18);
        bytes memory data = ratify([offer], signerAllocator);
        vm.prank(taker);
        vm.expectRevert(IMidnightAdapterBase.DurationZeroAbsoluteCap.selector);
        midnight.take(offer, data, 0, taker, taker, address(0), "");
    }

    /// forge-config: default.isolate = true
    function testDurationAbsoluteCapZeroDoesNotBlockShorterBuys() public {
        setUpRealVault();
        uint256 longestDurationIndex = allDurations.length - 1;
        decreaseDurationAbsoluteCap(longestDurationIndex, 0);

        buyOnRealVault(allDurations[longestDurationIndex - 1], 1e18);
        assertEq(storedDurationAllocations(adapter)[longestDurationIndex], 0, "longest duration");
    }

    /// forge-config: default.isolate = true
    function testDurationCapsOnlyCheckAffectedDurations() public {
        setUpRealVault();
        buyOnRealVault(90 days, 2e18);
        decreaseDurationCap(2, 0.1e18);

        take(fundedDurationOffer(7 days, 1e18));
        assertEq(storedDurationAllocations(adapter)[2], 2e18, "long duration remains over cap");

        Offer memory overCap = fundedDurationOffer(30 days, 1e18);
        vm.expectRevert(IMidnightAdapterBase.DurationRelativeCapExceeded.selector);
        take(overCap);
    }

    /// forge-config: default.isolate = true
    function testDurationCapsAllowBuyBelowSmallestDuration() public {
        setUpRealVault();
        for (uint256 i; i < allDurations.length; i++) {
            decreaseDurationCap(i, 0);
            decreaseDurationAbsoluteCap(i, 0);
        }

        buyOnRealVault(allDurations[0] - 1, 1e18);
        assertEq(storedDurationAllocations(adapter), new uint256[](allDurations.length));
    }

    /// forge-config: default.isolate = true
    function testDurationCapsUseScopedVaultIds() public {
        setUpRealVault();
        decreaseDurationCap(1, 0);
        bytes memory idData = durationIdData(adapter, 7 days);
        submitAndCall(
            realVault,
            abi.encodeCall(IVaultV2.increaseRelativeCap, (abi.encode("this/duration", uint256(7 days)), 1e18))
        );
        submitAndCall(
            realVault,
            abi.encodeCall(
                IVaultV2.increaseRelativeCap,
                (abi.encode("this/duration", makeAddr("other adapter"), uint256(7 days)), 1e18)
            )
        );
        Offer memory offer = fundedDurationOffer(7 days, 1e18);
        vm.expectRevert(IMidnightAdapterBase.DurationRelativeCapExceeded.selector);
        take(offer);

        submitAndCall(realVault, abi.encodeCall(IVaultV2.increaseRelativeCap, (idData, 0.1e18)));
        take(offer);
        assertEq(storedDurationAllocations(adapter)[1], 1e18);
        assertEq(realVault.allocation(keccak256(idData)), 0);
        bytes32[] memory ids = adapter.ids(offer.market);
        for (uint256 i; i < ids.length; i++) {
            assertNotEq(ids[i], keccak256(idData));
        }
    }

    /// forge-config: default.isolate = true
    function testDurationCapsMultipleHorizonsAndMakerBuy() public {
        setUpRealVault();
        decreaseDurationCap(2, 0.5e18); // At most 50% at or beyond 30 days.
        decreaseDurationCap(3, 0.2e18); // At most 20% at or beyond 90 days.
        buyOnRealVault(90 days, 2e18);
        buyOnRealVault(30 days, 3e18);
        uint256[] memory allocations = storedDurationAllocations(adapter);
        assertEq(allocations[2], 5e18);
        assertEq(allocations[3], 2e18);

        Offer memory tooLong = fundedDurationOffer(91 days, 2);
        vm.expectRevert(IMidnightAdapterBase.DurationRelativeCapExceeded.selector);
        take(tooLong);
        Offer memory tooMuch = fundedDurationOffer(31 days, 2);
        vm.expectRevert(IMidnightAdapterBase.DurationRelativeCapExceeded.selector);
        take(tooMuch);
        assertEq(storedDurationAllocations(adapter), allocations, "failed buys roll back");
        buyOnRealVault(29 days, 1e18);
        assertEq(storedDurationAllocations(adapter)[2], 5e18, "short purchase does not consume long caps");
    }

    /// forge-config: default.isolate = true
    function testDurationCapsTakerBuyAndBoundary() public {
        setUpRealVault();
        decreaseDurationCap(1, 0);
        Market memory market = makeBuyOffer(7 days, 1e18, MAX_TICK).market;
        Offer memory offer = makeExternalOffer(market, false, 1e18, MAX_TICK);
        vm.prank(signerAllocator);
        vm.expectRevert(IMidnightAdapterBase.DurationRelativeCapExceeded.selector);
        adapter.take(offer, "", offer.maxUnits, abi.encode(address(0), address(0), bytes("")));
        assertEq(adapter.marketIdsLength(), 0);

        // Exactly seven days was included; one second below it is excluded.
        skip(1);
        offer.expiry = block.timestamp;
        vm.prank(signerAllocator);
        adapter.take(offer, "", offer.maxUnits, abi.encode(address(0), address(0), bytes("")));
        assertEq(storedDurationAllocations(adapter)[1], 0);
        assertEq(storedDurationAllocations(adapter)[0], 1e18);
    }

    /// forge-config: default.isolate = true
    function testDurationCapsUseNetCreditNotPurchasePrice() public {
        setUpRealVault();
        decreaseDurationCap(2, 0.1e18);
        Offer memory offer = makeBuyOffer(30 days, 1e18, discountTick);
        offer.maker = address(adapter);
        offer.ratifier = address(adapter);
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        assertGt(offer.maxUnits, 1e18);
        vm.expectRevert(IMidnightAdapterBase.DurationRelativeCapExceeded.selector);
        take(offer);
        assertEq(adapter.marketIdsLength(), 0);
    }

    /// forge-config: default.isolate = true
    function testDurationCapsReleaseCapacityWithTime() public {
        setUpRealVault();
        decreaseDurationCap(1, 0.1e18);
        buyOnRealVault(7 days, 1e18);
        Offer memory next = fundedDurationOffer(8 days, 1e18);
        vm.expectRevert(IMidnightAdapterBase.DurationRelativeCapExceeded.selector);
        take(next);
        skip(1);
        next.expiry = block.timestamp;
        take(next);
        assertEq(storedDurationAllocations(adapter)[1], 1e18);
        assertEq(storedDurationAllocations(adapter)[0], 2e18);
    }

    /// forge-config: default.isolate = true
    function testDurationCapsKeepLossesUntilSynchronized(bool sameMarket) public {
        setUpRealVault();
        Offer memory initial = buyOnRealVault(30 days, 2e18);
        decreaseDurationCap(2, 0.25e18);
        this.realizeDefault(initial.market, ORACLE_PRICE_SCALE / 2);
        assertEq(adapter.marketData(_marketId(initial.market)).netCredit, 2e18, "stored credit remains stale");
        assertEq(storedDurationAllocations(adapter)[2], 2e18, "loss remains counted");
        OracleMock(storedCollaterals[0].oracle).setPrice(ORACLE_PRICE_SCALE);
        OracleMock(storedCollaterals[1].oracle).setPrice(ORACLE_PRICE_SCALE);
        Offer memory next = fundedDurationOffer(sameMarket ? 30 days : 31 days, 1e18);
        next.group = bytes32("purchase after duration loss");
        if (!sameMarket) {
            vm.expectRevert(IMidnightAdapterBase.DurationRelativeCapExceeded.selector);
            take(next);
            midnight.updatePosition(initial.market, address(adapter));
            assertEq(storedDurationAllocations(adapter)[2], 2e18, "Midnight update alone does not synchronize caps");
            withdrawToVault(initial.market, 0);
            assertApproxEqAbs(storedDurationAllocations(adapter)[2], 1e18, 1, "zero withdrawal synchronizes loss");
        }
        take(next);
        assertApproxEqAbs(storedDurationAllocations(adapter)[2], 2e18, 1);
    }

    /// forge-config: default.isolate = true
    function testDurationAllocationsConservativeAfterLoss(uint256 fee, uint256 elapsed, uint256 price) public {
        midnight.setDefaultContinuousFee(address(loanToken), bound(fee, 0, MAX_CONTINUOUS_FEE));
        Offer memory initial = freshPosition(discountTick);
        uint256 storedCredit = adapter.marketData(_marketId(initial.market)).netCredit;
        skip(bound(elapsed, 0, 6 days));
        this.realizeDefault(initial.market, bound(price, 0, ORACLE_PRICE_SCALE / 2));
        (uint128 credit, uint128 pendingFee,) = midnight.updatePosition(initial.market, address(adapter));
        uint256 liveCredit = credit - pendingFee;
        assertEq(storedDurationAllocations(adapter)[0], storedCredit, "fees and losses do not change stored caps");
        assertGe(storedCredit, liveCredit, "stored credit conservatively bounds live credit");
        withdrawToVault(initial.market, 0);
        assertEq(storedDurationAllocations(adapter)[0], liveCredit, "synchronized exposure");
    }

    /// forge-config: default.isolate = true
    function testDurationCapsDoNotBlockExits(uint256 exitKind) public {
        exitKind = bound(exitKind, 0, 2);
        setUpRealVault();
        Offer memory initial = buyOnRealVault(7 days, 2e18);
        decreaseDurationCap(1, 0);
        if (exitKind == 0) {
            sellUnits(initial.market, 1e18, MAX_TICK);
        } else if (exitKind == 1) {
            vm.prank(taker);
            midnight.repay(initial.market, 1e18, taker, address(0), "");
            withdrawToVault(initial.market, 1e18);
        } else {
            deal(address(loanToken), address(this), 1e18);
            forceDeallocateOnRealVault(initial.market, 1e18);
        }
        assertEq(storedDurationAllocations(adapter)[1], 1e18);
        assertEq(realVault.allocation(adapter.adapterId()), 1e18);
    }

    /// forge-config: default.isolate = true
    function testDurationCapsCheckAfterSelfFunding() public {
        Offer memory initial = freshPosition(MAX_TICK);
        vm.prank(taker);
        midnight.repay(initial.market, 8e18, taker, address(0), "");
        decreaseDurationCap(1, 0.9e18);
        Offer memory next = fundedDurationOffer(8 days, 4e18);
        next.group = bytes32("funded duration buy");
        next.callbackData = abi.encode(address(adapter), address(0), abi.encode(initial.market));
        // The exposure at the seven-day threshold falls from 12 to 8 during funding: below 90%.
        take(next);
        assertEq(storedDurationAllocations(adapter)[1], 8e18);

        decreaseDurationCap(1, 0.6e18);
        next = fundedDurationOffer(6 days, 4e18);
        next.callbackData = abi.encode(address(adapter), address(0), abi.encode(initial.market));
        take(next);
        assertEq(storedDurationAllocations(adapter)[1], 4e18);
        assertEq(storedDurationAllocations(adapter)[0], 8e18);
    }

    /// forge-config: default.isolate = true
    function testDurationCapsUseFirstTotalAssets() public {
        setUpRealVault();
        decreaseDurationCap(1, 0.1e18);
        Offer memory offer = fundedDurationOffer(7 days, 2e18);
        deal(address(loanToken), address(this), 10e18);
        vm.expectRevert(IMidnightAdapterBase.DurationRelativeCapExceeded.selector);
        this.depositThenDurationBuy(offer);
        assertEq(adapter.marketIdsLength(), 0);
        // A deposit settled in an earlier transaction does expand the cap.
        realVault.deposit(10e18, address(this));
        take(offer);
        assertEq(storedDurationAllocations(adapter)[1], 2e18);
    }

    function depositThenDurationBuy(Offer memory offer) external {
        realVault.accrueInterest();
        realVault.deposit(10e18, address(this));
        directTake(offer);
    }

    /// forge-config: default.isolate = true
    function testDurationCapsKeepUnsettledSalesCounted(bool longBuy) public {
        Offer memory initial = freshPosition(MAX_TICK);
        decreaseDurationCap(1, 0.8e18);
        SaleCallback callback = newCallback();
        Offer memory inner = fundedDurationOffer(longBuy ? 8 days : 6 days, 1e18);
        midnight.supplyCollateral(inner.market, 0, 2e18, address(callback));
        callback.push(address(this), abi.encodeCall(this.assertDurationAllocation, (1, 8e18)), bytes4(0));
        callback.push(
            address(midnight),
            abi.encodeCall(
                IMidnight.take,
                (
                    inner,
                    ratify([inner], signerAllocator),
                    inner.maxUnits,
                    address(callback),
                    address(callback),
                    address(0),
                    ""
                )
            ),
            longBuy ? IMidnightAdapterBase.DurationRelativeCapExceeded.selector : bytes4(0)
        );
        this.accruedCallbackSale(makeSellOffer(initial.market, 4e18, MAX_TICK), callback);
        assertEq(storedDurationAllocations(adapter)[1], 4e18);
        assertEq(adapter.marketData(_marketId(inner.market)).netCredit, longBuy ? 0 : 1e18);
    }

    function assertDurationAllocation(uint256 durationIndex, uint256 expected) external view {
        assertEq(storedDurationAllocations(adapter)[durationIndex], expected);
    }

    /// forge-config: default.isolate = true
    function testDurationCapAmountBoundary(uint256 cap) public {
        cap = bound(cap, 1, 0.4e18);
        setUpRealVault();
        decreaseDurationCap(2, cap);
        uint256 limit = uint256(10e18).mulDivDown(cap, 1e18);
        buyOnRealVault(30 days, limit);
        Offer memory extra = fundedDurationOffer(31 days, 2);
        vm.expectRevert(IMidnightAdapterBase.DurationRelativeCapExceeded.selector);
        take(extra);
        assertEq(storedDurationAllocations(adapter)[2], limit);
    }

    function testDurationCapsAtMarketLimit() public {
        for (uint256 i; i < 256; i++) {
            buy(180 days + i, 1e18);
        }
        stdstore.target(address(parentVault)).sig("firstTotalAssets()").checked_write(1000e18);
        for (uint256 i; i < allDurations.length; i++) {
            decreaseDurationCap(i, 0.5e18);
        }
        uint256[] memory allocations = storedDurationAllocations(adapter);
        for (uint256 i; i < allocations.length; i++) {
            assertEq(allocations[i], adapter.MAX_MAX_MARKETS() * 1e18);
        }

        Offer memory extra = makeBuyOffer(180 days, 1e18, MAX_TICK);
        extra.group = bytes32("buy at market limit");
        take(extra);
        assertEq(storedDurationAllocations(adapter)[4], (adapter.MAX_MAX_MARKETS() + 1) * 1e18);
        assertEq(adapter.marketIdsLength(), 256);
    }

    function testDurationAllocationsLengthTooHigh() public {
        uint256 length = adapter.durationsLength() + 1;
        vm.expectRevert(IMidnightAdapterBase.InvalidLength.selector);
        adapter.durationAllocations(length);
    }

    function testDurationAllocationsPrefix() public {
        buy(1 days, 1e18);
        buy(7 days, 2e18);
        buy(30 days, 3e18);
        buy(90 days, 4e18);
        buy(180 days, 5e18);
        uint256[] memory full = storedDurationAllocations(adapter);
        for (uint256 length = 0; length <= adapter.durationsLength(); length++) {
            uint256[] memory prefix = adapter.durationAllocations(length);
            assertEq(prefix.length, length, "prefix length");
            for (uint256 i = 0; i < length; i++) {
                assertEq(prefix[i], full[i], "prefix allocation");
            }
        }
    }

    /// @dev Returns stored exposure across all configured durations.
    function storedDurationAllocations(IMidnightAdapter target) internal view returns (uint256[] memory allocations) {
        return target.durationAllocations(target.durationsLength());
    }

    function fundedDurationOffer(uint256 duration, uint256 assets) internal returns (Offer memory offer) {
        offer = makeBuyOffer(duration, assets, MAX_TICK);
        offer.maker = address(adapter);
        offer.ratifier = address(adapter);
        midnight.supplyCollateral(offer.market, 0, assets, taker);
    }

    /* IDS */

    function testIds(
        uint256 collateralCount,
        uint256 maturity,
        uint256 otherMaturity,
        address enterGate,
        address liquidatorGate,
        uint256 rcfThreshold
    ) public view {
        collateralCount = bound(collateralCount, 0, 5);

        Market memory market;
        market.chainId = block.chainid;
        market.midnight = address(midnight);
        market.loanToken = address(loanToken);

        CollateralParams[] memory collateralParams = new CollateralParams[](collateralCount);
        for (uint256 i = 0; i < collateralCount; i++) {
            collateralParams[i].token = address(uint160(i));
            collateralParams[i].lltv = i + 1;
            collateralParams[i].liquidationCursor = i + 2;
            collateralParams[i].oracle = address(uint160(i + 3));
        }
        market.collateralParams = collateralParams;
        market.maturity = bound(maturity, 1, 700 days);
        market.enterGate = enterGate;
        market.liquidatorGate = liquidatorGate;
        market.rcfThreshold = rcfThreshold;

        bytes32[] memory ids = adapter.ids(market);
        assertEq(ids[0], adapter.adapterId());
        assertEq(ids[1], keccak256(familyIdData(market)));
        for (uint256 i = 0; i < market.collateralParams.length; i++) {
            assertEq(ids[i + 2], keccak256(abi.encode("collateralToken", market.collateralParams[i].token)));
        }

        assertEq(ids.length, 2 + market.collateralParams.length);

        market.maturity = bound(otherMaturity, 1, 700 days);
        vm.assume(market.maturity != bound(maturity, 1, 700 days));
        assertEq(adapter.ids(market), ids, "ids do not depend on maturity");
    }

    function testFamilyIdDependsOnMarketConfig(uint256 configField, uint160 delta) public view {
        configField = bound(configField, 0, 6);
        delta = uint160(bound(delta, 1, type(uint160).max));
        Market memory market = storedOffer.market;
        bytes32[] memory originalIds = adapter.ids(market);

        if (configField == 0) {
            market.rcfThreshold ^= delta;
        } else if (configField == 1) {
            market.liquidatorGate = address(delta);
        } else if (configField == 2) {
            market.collateralParams[0].token = address(uint160(market.collateralParams[0].token) ^ delta);
        } else if (configField == 3) {
            market.collateralParams[0].lltv ^= delta;
        } else if (configField == 4) {
            market.collateralParams[0].liquidationCursor ^= delta;
        } else if (configField == 5) {
            market.collateralParams[0].oracle = address(uint160(market.collateralParams[0].oracle) ^ delta);
        } else {
            market.enterGate = address(delta);
        }

        bytes32[] memory changedIds = adapter.ids(market);
        assertEq(changedIds.length, originalIds.length);
        assertEq(changedIds[0], originalIds[0], "adapter id unchanged");
        assertNotEq(changedIds[1], originalIds[1], "family includes every risk configuration field");
        if (configField == 2) assertNotEq(changedIds[2], originalIds[2], "collateral token changed");
        else assertEq(changedIds[2], originalIds[2], "collateral token unchanged");
        assertEq(changedIds[3], originalIds[3], "other collateral token unchanged");
    }

    function testIdsIgnoreFixedFields(uint256 chainId, address midnightAddress, address otherLoanToken) public view {
        Market memory market = storedOffer.market;
        bytes32[] memory originalIds = adapter.ids(market);
        market.chainId = chainId;
        assertEq(adapter.ids(market), originalIds, "ids do not depend on chainId");
        market.midnight = midnightAddress;
        assertEq(adapter.ids(market), originalIds, "ids do not depend on midnight");
        market.loanToken = otherLoanToken;
        assertEq(adapter.ids(market), originalIds, "ids do not depend on loanToken");
    }

    function testFamilyIdDependsOnCollateralSet() public view {
        Market memory market = storedOffer.market;
        bytes32[] memory originalIds = adapter.ids(market);
        market.collateralParams = storedSingleCollateral;
        bytes32[] memory subsetIds = adapter.ids(market);
        assertEq(subsetIds.length, 3);
        assertNotEq(subsetIds[1], originalIds[1], "different collateral set");
        assertEq(subsetIds[2], originalIds[2], "shared collateral token");
    }

    /* ALLOCATION UPDATES */

    function testMarketConfigCaps(uint256 configField) public {
        configField = bound(configField, 0, 5);
        setUpRealVault();
        address gate = makeAddr("marketGate");
        vm.etch(gate, hex"01");
        vm.mockCall(gate, bytes(""), abi.encode(true));

        Offer memory offer = makeBuyOffer(7 days, 1e18, MAX_TICK);
        offer.maker = address(adapter);
        offer.ratifier = address(adapter);
        if (configField == 0) {
            offer.market.liquidatorGate = gate;
        } else if (configField == 1) {
            offer.market.rcfThreshold = 1e18;
        } else if (configField == 2) {
            offer.market.collateralParams[0].lltv = 0.9e18;
            midnight.enableLltv(0.9e18);
        } else if (configField == 3) {
            offer.market.collateralParams[0].liquidationCursor = 0.5e18;
            midnight.enableLiquidationCursor(0.5e18);
        } else if (configField == 4) {
            OracleMock oracle = new OracleMock();
            oracle.setPrice(ORACLE_PRICE_SCALE);
            offer.market.collateralParams[0].oracle = address(oracle);
        } else {
            offer.market.enterGate = gate;
        }
        midnight.supplyCollateral(offer.market, 0, 1e18, taker);
        midnight.supplyCollateral(offer.market, 1, 1e18, taker);

        bytes memory idData = familyIdData(offer.market);
        bytes memory data = ratify([offer], signerAllocator);
        vm.expectRevert(ErrorsLib.ZeroAbsoluteCap.selector);
        this.takeWithAccrual(offer, data, taker, address(0));

        submitAndCall(realVault, abi.encodeCall(IVaultV2.increaseAbsoluteCap, (idData, 0.5e18)));
        vm.expectRevert(ErrorsLib.AbsoluteCapExceeded.selector);
        this.takeWithAccrual(offer, data, taker, address(0));

        submitAndCall(realVault, abi.encodeCall(IVaultV2.increaseAbsoluteCap, (idData, 1e18)));
        vm.expectRevert(ErrorsLib.RelativeCapExceeded.selector);
        this.takeWithAccrual(offer, data, taker, address(0));

        submitAndCall(realVault, abi.encodeCall(IVaultV2.increaseRelativeCap, (idData, 1e18)));
        this.takeWithAccrual(offer, data, taker, address(0));
        assertEq(realVault.allocation(keccak256(idData)), 1e18, "config allocation after buy");

        sellUnits(offer.market, 1e18, MAX_TICK);
        assertEq(realVault.allocation(keccak256(idData)), 0, "config allocation after sell");
    }

    function testFamilyCapsSharedAcrossMaturities(bool relativeCap) public {
        setUpRealVault();
        bytes memory idData = familyIdData(storedOffer.market);
        vm.prank(curator);
        if (relativeCap) realVault.decreaseRelativeCap(idData, 0.15e18);
        else realVault.decreaseAbsoluteCap(idData, 1.5e18);

        Offer memory first = buyOnRealVault(7 days, 1e18);
        Offer memory second = makeBuyOffer(30 days, 1e18, MAX_TICK);
        second.maker = address(adapter);
        second.ratifier = address(adapter);
        midnight.supplyCollateral(second.market, 0, 0.5e18, taker);
        midnight.supplyCollateral(second.market, 1, 0.5e18, taker);
        bytes memory data = ratify([second], signerAllocator);
        vm.expectRevert(relativeCap ? ErrorsLib.RelativeCapExceeded.selector : ErrorsLib.AbsoluteCapExceeded.selector);
        this.takeWithAccrual(second, data, taker, address(0));

        sellUnits(first.market, 0.5e18, MAX_TICK);
        assertEq(realVault.allocation(keccak256(idData)), 0.5e18, "sale releases family cap");
        this.takeWithAccrual(second, data, taker, address(0));
        assertEq(realVault.allocation(keccak256(idData)), 1.5e18, "maturities share family allocation");

        sellUnits(second.market, 1e18, MAX_TICK);
        sellUnits(first.market, 0.5e18, MAX_TICK);
        assertEq(realVault.allocation(keccak256(idData)), 0, "both maturities exited");
    }

    function testCollateralTokenCapsSharedAcrossFamilies() public {
        setUpRealVault();
        Offer memory first = buyOnRealVault(7 days, 1e18);
        bytes memory tokenIdData = abi.encode("collateralToken", storedCollaterals[0].token);
        vm.prank(curator);
        realVault.decreaseAbsoluteCap(tokenIdData, 1e18);

        Offer memory second = makeBuyOffer(7 days, 1e18, MAX_TICK);
        second.maker = address(adapter);
        second.ratifier = address(adapter);
        second.group = bytes32("other family");
        second.market.rcfThreshold = 1e18;
        bytes memory familyData = familyIdData(second.market);
        submitAndCall(realVault, abi.encodeCall(IVaultV2.increaseAbsoluteCap, (familyData, type(uint128).max)));
        submitAndCall(realVault, abi.encodeCall(IVaultV2.increaseRelativeCap, (familyData, 1e18)));
        midnight.supplyCollateral(second.market, 0, 0.5e18, taker);
        midnight.supplyCollateral(second.market, 1, 0.5e18, taker);
        bytes memory data = ratify([second], signerAllocator);
        vm.expectRevert(ErrorsLib.AbsoluteCapExceeded.selector);
        this.takeWithAccrual(second, data, taker, address(0));

        submitAndCall(realVault, abi.encodeCall(IVaultV2.increaseAbsoluteCap, (tokenIdData, 2e18)));
        this.takeWithAccrual(second, data, taker, address(0));
        assertEq(realVault.allocation(keccak256(tokenIdData)), 2e18, "families share token allocation");
        assertEq(realVault.allocation(keccak256(familyIdData(first.market))), 1e18, "first family allocation");
        assertEq(realVault.allocation(keccak256(familyData)), 1e18, "second family allocation");

        sellUnits(second.market, 1e18, MAX_TICK);
        assertEq(realVault.allocation(keccak256(tokenIdData)), 1e18, "sale releases shared token cap");
        assertEq(realVault.allocation(keccak256(familyData)), 0, "second family exited");
    }

    /// @dev Midnight still accepts takes (the loss factor is below its maximum), but the adapter's credit rounds down to 0 while its stored net credit does not change.
    function testBuyAfterCreditRoundsToZero(bool zeroUnits) public {
        Offer memory first = buy(1 days, 1e18);
        Offer memory offer = buy(7 days, 1e18, discountTick);
        Offer memory last = buy(30 days, 1e18);
        bytes32 marketId = _marketId(offer.market);

        Offer memory dust = makeExternalOffer(offer.market, false, 2, MAX_TICK);
        deal(address(loanToken), address(this), 1);
        SafeERC20Lib.safeApprove(address(loanToken), address(midnight), type(uint256).max);
        midnight.take(dust, "", 1, address(this), address(0), address(0), "");
        this.realizeDefault(offer.market, 0);
        OracleMock(storedCollaterals[0].oracle).setPrice(ORACLE_PRICE_SCALE);
        OracleMock(storedCollaterals[1].oracle).setPrice(ORACLE_PRICE_SCALE);
        (uint128 credit,,) = midnight.updatePositionView(offer.market, marketId, address(adapter));
        assertEq(credit, 0, "credit rounded to zero");
        assertLt(midnight.lossFactor(marketId), type(uint128).max, "loss factor below maximum");
        assertEq(adapter.marketData(marketId).netCredit, offer.maxUnits, "stored net credit unchanged");

        if (zeroUnits) {
            offer.group = bytes32("zero buy");
            bytes memory data = ratify([offer], signerAllocator);
            vm.expectEmit(address(adapter));
            emit IMidnightAdapterBase.Buy(marketId, 0, 0, 0, 0);
            vm.prank(taker);
            midnight.take(offer, data, 0, taker, taker, address(0), "");

            assertEq(abi.encode(adapter.marketData(marketId)), abi.encode(MarketData(0, 0, 0, 0, false, false, 0)));
            assertEq(parentVault.allocation(adapter.adapterId()), 2e18, "allocation");
            assertMarkets([_marketId(first.market), _marketId(last.market)]);
        } else {
            offer.group = bytes32("second buy");
            offer.maxUnits /= 2;
            midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
            midnight.supplyCollateral(offer.market, 1, offer.maxUnits, taker);
            take(offer);

            assertEq(adapter.marketData(marketId).netCredit, offer.maxUnits, "netCredit is the live credit");
            assertMarkets([_marketId(first.market), marketId, _marketId(last.market)]);
        }
    }

    function testSellClearsFirstMarketAndReactivatesSlot() public {
        checkSellClearsMarketAndReactivatesSlot(0);
    }

    function testSellClearsMiddleMarketAndReactivatesSlot() public {
        checkSellClearsMarketAndReactivatesSlot(125);
    }

    function testSellClearsLastMarketAndReactivatesSlot() public {
        checkSellClearsMarketAndReactivatesSlot(255);
    }

    function checkSellClearsMarketAndReactivatesSlot(uint256 soldIndex) internal {
        Offer memory soldOffer;
        for (uint256 i = 0; i < 256; i++) {
            Offer memory offer = buy(1 days + i, 1e18);
            if (i == soldIndex) soldOffer = offer;
        }
        assertEq(adapter.marketIdsLength(), 256, "marketIdsLength before");
        assertMarketIndex(_marketId(soldOffer.market), soldIndex);

        parentVault.setTotalAssets(1e18);
        bytes32 movedMarket = adapter.marketIds(255);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.Sell(_marketId(soldOffer.market), 1e18, 1e18, 0, 0, type(uint128).max);
        sell(soldOffer.market, 1e18);

        assertEq(
            abi.encode(adapter.marketData(_marketId(soldOffer.market))),
            abi.encode(MarketData(0, 0, 0, 0, false, false, 0))
        );
        assertEq(adapter.marketIdsLength(), 255, "marketIdsLength after");
        if (soldIndex < 255) assertEq(adapter.marketIds(soldIndex), movedMarket, "last market moved");
        for (uint256 i = 0; i < 255; i++) {
            assertNotEq(adapter.marketIds(i), _marketId(soldOffer.market), "sold market removed");
        }

        Offer memory newOffer = buy(60 days, 1e18);

        assertEq(adapter.marketIdsLength(), 256, "marketIdsLength final");
        assertEq(adapter.marketIds(255), _marketId(newOffer.market), "new market appended");
        assertMarketIndex(_marketId(newOffer.market), 255);
    }

    function testMarketBackpointerAfterMoveAndReentry() public {
        Offer memory first = buy(7 days, 1e18, discountTick);
        Offer memory middle = buy(14 days, 1e18, discountTick);
        Offer memory last = buy(30 days, 1e18, discountTick);
        parentVault.setTotalAssets(1e18);

        sellUnits(middle.market, middle.maxUnits, MAX_TICK);
        assertMarketIndex(_marketId(last.market), 1);

        withdrawToVault(last.market, 0);
        assertMarketIndex(_marketId(last.market), 1);

        sellUnits(last.market, last.maxUnits / 2, MAX_TICK);
        assertMarketIndex(_marketId(last.market), 1);
        sellUnits(last.market, last.maxUnits - last.maxUnits / 2, MAX_TICK);
        assertMarkets([_marketId(first.market)]);

        middle.group = bytes32("reentry");
        take(middle);
        assertMarketIndex(_marketId(middle.market), 1);
        assertMarkets([_marketId(first.market), _marketId(middle.market)]);
        sellUnits(middle.market, middle.maxUnits, MAX_TICK);
        assertMarkets([_marketId(first.market)]);
    }

    /* MARKETS */

    function testDecreaseMaxMarketsOverCapLifecycle() public {
        Offer memory first = buy(7 days, 1e18);
        Offer memory second = buy(14 days, 1e18);
        Offer memory third = buy(21 days, 1e18);
        bytes32 firstId = _marketId(first.market);
        bytes32 secondId = _marketId(second.market);

        vm.prank(curator);
        adapter.decreaseMaxMarkets(2);
        assertEq(adapter.marketIdsLength(), 3, "decrease preserves markets");
        assertEq(adapter.realAssets(), 3e18, "over-cap assets");

        Offer memory next = makeBuyOffer(28 days, 1e18, MAX_TICK);
        midnight.supplyCollateral(next.market, 0, next.maxUnits, taker);
        midnight.supplyCollateral(next.market, 1, next.maxUnits, taker);
        vm.expectRevert(IMidnightAdapterBase.TooManyMarkets.selector);
        take(next);

        buyAdditionalCredit(first.market, 1e18);
        assertEq(adapter.marketData(firstId).netCredit, 2e18, "buy existing market");
        assertEq(adapter.marketIdsLength(), 3, "existing buy preserves count");

        deal(address(loanToken), address(this), 0.5e18);
        forceDeallocate(first.market, 0.5e18);
        assertEq(adapter.marketData(firstId).netCredit, 1.5e18, "force deallocate existing market");
        assertEq(midnight.credit(firstId, address(this)), 0.5e18, "in-kind recipient credit");
        assertEq(adapter.marketIdsLength(), 3, "partial exit preserves count");

        sellUnits(third.market, third.maxUnits, MAX_TICK);
        assertEq(adapter.marketIdsLength(), 2, "sale exits market while over cap");
        vm.expectRevert(IMidnightAdapterBase.TooManyMarkets.selector);
        take(next);

        forceRemove(secondId);
        assertEq(adapter.marketIdsLength(), 1, "below cap");
        assertTrue(adapter.marketData(secondId).forceRemoved, "force removed");
        take(next);
        assertMarkets([firstId, _marketId(next.market)]);
    }

    function testOverCapWithdrawAndForceRemove() public {
        Offer memory first = buy(7 days, 1e18);
        Offer memory second = buy(14 days, 1e18);
        Offer memory third = buy(21 days, 1e18);
        vm.prank(curator);
        adapter.decreaseMaxMarkets(0);

        forceRemove(_marketId(third.market));
        assertEq(adapter.marketIdsLength(), 2, "force remove while over cap");
        assertEq(adapter.realAssets(), 2e18, "remaining assets");

        skip(7 days);
        deal(address(loanToken), address(this), 1e18);
        SafeERC20Lib.safeApprove(address(loanToken), address(midnight), type(uint256).max);
        midnight.repay(first.market, 1e18, taker, address(0), "");
        uint256 vaultBalance = loanToken.balanceOf(address(parentVault));
        withdrawToVault(first.market, 1e18);
        assertEq(loanToken.balanceOf(address(parentVault)), vaultBalance + 1e18, "withdraw while over cap");
        assertMarkets([_marketId(second.market)]);
    }

    function testMarketsCap() public {
        uint256 limit = adapter.MAX_MAX_MARKETS();
        assertEq(limit, 256, "physical limit");
        for (uint256 i = 1; i <= limit; i++) {
            buy(i, 1e18);
        }
        assertEq(adapter.marketIdsLength(), limit);
        assertEq(adapter.realAssets(), adapter.MAX_MAX_MARKETS() * 1e18);

        assertMarketIndex(adapter.marketIds(limit - 1), limit - 1);

        Offer memory offer = makeBuyOffer(limit + 1, 1e18, MAX_TICK);
        midnight.supplyCollateral(offer.market, 0, 0.5e18, taker);
        midnight.supplyCollateral(offer.market, 1, 0.5e18, taker);
        vm.expectRevert(IMidnightAdapterBase.TooManyMarkets.selector);
        take(offer);
    }

    function testCustomMarketCap() public {
        adapter = IMidnightAdapter(
            factory.createMidnightAdapter(address(parentVault), allDurations, address(0), bytes32("custom"))
        );
        storedOffer.maker = address(adapter);
        storedOffer.ratifier = address(adapter);
        disableDurationCaps(adapter);
        setUpMaxTtm(type(uint32).max);
        setUpMaxMarkets(adapter, 1);
        addSubRatifier(adapter, address(priceRatifier));

        buy(1, 1e18);
        assertEq(adapter.marketIdsLength(), 1);

        Offer memory offer = makeBuyOffer(2, 1e18, MAX_TICK);
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        midnight.supplyCollateral(offer.market, 1, offer.maxUnits, taker);
        vm.expectRevert(IMidnightAdapterBase.TooManyMarkets.selector);
        take(offer);
    }

    function testMarketsBuySell(uint256 boughtNum, uint256 soldNum) public {
        boughtNum = bound(boughtNum, 1, 50);
        soldNum = bound(soldNum, 0, boughtNum);

        parentVault.setTotalAssets(1e18);

        Market[] memory markets = new Market[](boughtNum);
        for (uint256 i = 0; i < boughtNum; i++) {
            markets[i] = buy(1 days + i, 1e18).market;
        }
        for (uint256 i = 0; i < soldNum; i++) {
            sell(markets[i], 1e18);
        }

        assertEq(adapter.marketIdsLength(), boughtNum - soldNum);
        assertEq(adapter.realAssets(), (boughtNum - soldNum) * 1e18);
    }

    function testBuyAfterUnsyncedLossUsesCurrentNetCredit() public {
        uint256 tick = TickLib.priceToTick(0.95e18, 4);
        uint256 duration = 7 days;
        uint256 assets = 1e18;

        Offer memory offer = makeBuyOffer(duration, assets, tick);
        uint256 units = offer.maxUnits;
        midnight.supplyCollateral(offer.market, 0, units, taker);
        midnight.supplyCollateral(offer.market, 1, units, taker);
        uint256 vaultBalanceBefore = loanToken.balanceOf(address(parentVault));
        take(offer);

        uint256 paid = vaultBalanceBefore - loanToken.balanceOf(address(parentVault));
        uint256 rate = (units - paid) * 1e18 / (paid * duration);
        bytes32 marketId = _marketId(offer.market);
        this.realizeDefault(offer.market, ORACLE_PRICE_SCALE / 4);
        OracleMock(storedCollaterals[0].oracle).setPrice(ORACLE_PRICE_SCALE);
        OracleMock(storedCollaterals[1].oracle).setPrice(ORACLE_PRICE_SCALE);
        (uint128 liveCredit, uint128 livePendingFee,) =
            midnight.updatePositionView(offer.market, marketId, address(adapter));
        uint256 liveNetCredit = liveCredit - livePendingFee;
        assertLt(liveNetCredit, units, "loss realized");

        offer.group = bytes32("second");
        midnight.supplyCollateral(offer.market, 0, units, taker);
        midnight.supplyCollateral(offer.market, 1, units, taker);
        vaultBalanceBefore = loanToken.balanceOf(address(parentVault));
        take(offer);

        uint256 paid2 = vaultBalanceBefore - loanToken.balanceOf(address(parentVault));
        uint256 amortizedValue = liveNetCredit.mulDivDown(1e18, 1e18 + rate * duration) + paid2;
        uint256 newRate = (liveNetCredit + units - amortizedValue) * 1e18 / (amortizedValue * duration);
        uint256 expectedValue = (liveNetCredit + units).mulDivDown(1e18, 1e18 + newRate * duration);
        assertEq(adapter.realAssets(), expectedValue);
        assertEq(adapter.marketData(marketId).netCredit, liveNetCredit + units);
    }

    function testTakeRoundingShortfallUsesInterestThatRoundsDown() public {
        deal(address(loanToken), address(parentVault), 10);
        Offer memory offer = buy(30 days, 10, discountTick);
        bytes32 marketId = _marketId(offer.market);
        assertEq(adapter.marketData(marketId).netCredit, 10);
        assertEq(adapter.realAssets(), 9);
        parentVault.setTotalAssets(10);

        // Selling 5 units for 4 lowers the amortized value from 9 to 4 at the old rate, a shortfall of 1.
        // The remaining 5 units are worth 4 in realAssets, so their 1 wei of remaining interest absorbs it.
        Offer memory buyOffer = makeExternalOffer(offer.market, true, 5, discountTick);
        vm.prank(signerAllocator);
        adapter.take(buyOffer, "", 5, "");
        assertEq(adapter.marketData(marketId).netCredit, 5);
        assertEq(adapter.marketData(marketId).netRate, 0, "all remaining interest is used");
        assertEq(adapter.realAssets(), 5);
        assertEq(loanToken.balanceOf(address(parentVault)), 5);
    }

    function testTakeSaleRoundsValueUp() public {
        deal(address(loanToken), address(parentVault), 10);
        Offer memory offer = buy(30 days, 10, discountTick);
        assertEq(adapter.marketData(_marketId(offer.market)).netCredit, 10);
        assertEq(adapter.realAssets(), 9);
        parentVault.setTotalAssets(10);

        Offer memory buyOffer = makeExternalOffer(offer.market, true, 10, MAX_TICK);
        vm.prank(signerAllocator);
        adapter.take(buyOffer, "", 10, "");
        assertEq(adapter.realAssets(), 0);
        assertEq(loanToken.balanceOf(address(parentVault)), 11);
    }

    function testFullSaleAtAmortizedValueDoesNotUseShortfallAllowance() public {
        deal(address(loanToken), address(parentVault), 10);
        Offer memory offer = buy(30 days, 10, discountTick);
        assertEq(adapter.realAssets(), 9);
        parentVault.setTotalAssets(10);
        setShortfallAllowance(0);

        uint256 tick = TickLib.priceToTick(0.85e18, DEFAULT_TICK_SPACING);
        uint256 balanceBefore = loanToken.balanceOf(address(parentVault));
        sellUnits(offer.market, 10, tick);

        assertEq(loanToken.balanceOf(address(parentVault)) - balanceBefore, 9);
        assertEq(adapter.realAssets(), 0);
    }

    function testBuyRoundsCarriedValueDown() public {
        deal(address(loanToken), address(parentVault), 20);
        Offer memory offer = buy(30 days, 10, discountTick);
        bytes32 marketId = _marketId(offer.market);
        uint256 rate = adapter.marketData(marketId).netRate;
        assertEq(uint256(10).mulDivDown(1e18, 1e18 + rate * 30 days), 9);
        assertEq(uint256(10).mulDivUp(1e18, 1e18 + rate * 30 days), 10);
        assertEq(adapter.realAssets(), 9);

        buyAdditionalCredit(offer.market, 10);

        assertEq(loanToken.balanceOf(address(parentVault)), 1, "paid at par");
        assertEq(adapter.marketData(marketId).netCredit, 20);
        // The carried value counts for 9, as in realAssets, so 20 of net credit is valued at 9 + 10.
        assertEq(
            adapter.marketData(marketId).netRate,
            uint256(1).mulDivDown(1e18, 19 * 30 days),
            "carried value rounded down"
        );
        assertEq(adapter.realAssets(), 19, "held plus paid");
    }

    function testShortfallRoundsTargetAmortizedValueUp() public {
        Offer memory sold = buyAtDiscount(30 days, 100);
        Offer memory other = buyAtDiscount(7 days, 100);
        bytes32 soldId = _marketId(sold.market);
        MarketData memory soldData = adapter.marketData(soldId);
        MarketData memory otherData = adapter.marketData(_marketId(other.market));
        uint256 ttm = soldData.maturity - block.timestamp;
        uint256 value = uint256(90).mulDivDown(WAD, WAD + soldData.netRate * ttm);
        uint256 totalInterest = 190 - value
            - uint256(100).mulDivDown(WAD, WAD + otherData.netRate * (otherData.maturity - block.timestamp));

        vm.recordLogs();
        sellUnits(sold.market, 10, MAX_TICK / 2);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint256 shortfall;
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter == address(adapter) && logs[i].topics[0] == IMidnightAdapterBase.Sell.selector) {
                (,,, shortfall,) = abi.decode(logs[i].data, (uint256, uint256, uint256, uint256, uint256));
            }
        }

        uint256 upTarget = value + shortfall.mulDivUp(90 - value, totalInterest);
        uint256 downTarget = value + shortfall.mulDivDown(90 - value, totalInterest);
        assertGt(upTarget, downTarget, "share is not exact");
        assertEq(
            adapter.marketData(soldId).netRate,
            (90 - upTarget).mulDivDown(WAD, upTarget * ttm),
            "target amortized value rounded up"
        );
    }

    function testSellFromMaturityChecksMaxNetSellRate(
        bool takerSale,
        bool zeroProceeds,
        bool forceSellable,
        uint256 elapsed
    ) public {
        Offer memory boughtOffer = buy(30 days, 1e18);
        bytes32 marketId = _marketId(boughtOffer.market);
        uint256 rate = adapter.marketData(marketId).netRate;
        uint256 soldUnits = 0.5e18;
        uint256 tick = zeroProceeds ? 0 : MAX_TICK / 2;
        Offer memory offer = takerSale
            ? makeExternalOffer(boughtOffer.market, true, soldUnits, MAX_TICK)
            : makeSellOffer(boughtOffer.market, soldUnits, tick);
        offer.tick = tick;
        offer.expiry = boughtOffer.market.maturity + 365 days;
        bytes memory data = takerSale ? bytes("") : ratify([offer], signerAllocator);
        skip(30 days + bound(elapsed, 0, 365 days));
        if (forceSellable) setForceSellable(marketId);
        uint256 vaultBalanceBefore = loanToken.balanceOf(address(parentVault));
        uint256 assetsBefore = adapter.realAssets();

        if (!forceSellable) vm.expectRevert(IMidnightAdapterBase.NetSellRateTooHigh.selector);
        if (takerSale) {
            vm.prank(signerAllocator);
            adapter.take(offer, "", soldUnits, "");
        } else {
            this.takeWithAccrual(offer, data, taker, address(0));
        }

        assertEq(adapter.marketData(marketId).netRate, rate, "rate unchanged");
        if (forceSellable) {
            uint256 proceeds = loanToken.balanceOf(address(parentVault)) - vaultBalanceBefore;
            uint256 assetsAfter = adapter.realAssets();
            uint256 shortfall = soldUnits - proceeds;
            assertEq(midnight.credit(marketId, address(adapter)), 0.5e18, "position partially sold");
            assertEq(adapter.marketData(marketId).netCredit, 0.5e18, "netCredit reduced");
            assertEq(adapter.marketData(marketId).forceSellable, true, "setting retained");
            assertEq(adapter.marketIdsLength(), 1, "market retained");
            assertEq(
                assetsBefore + vaultBalanceBefore - assetsAfter - loanToken.balanceOf(address(parentVault)),
                shortfall,
                "shortfall realized immediately"
            );
        } else {
            assertEq(midnight.credit(marketId, address(adapter)), 1e18, "position unchanged");
            assertEq(adapter.marketData(marketId).netCredit, 1e18, "netCredit unchanged");
            assertEq(adapter.marketData(marketId).forceSellable, false, "setting disabled");
            assertEq(adapter.marketIdsLength(), 1, "market retained");
            assertEq(loanToken.balanceOf(address(parentVault)), vaultBalanceBefore, "vault balance unchanged");
            assertEq(adapter.realAssets(), assetsBefore, "assets unchanged");
        }
    }

    function testTakingParBuyOfferWithReleasedCreditFee() public {
        midnight.setDefaultContinuousFee(address(loanToken), MAX_CONTINUOUS_FEE);
        for (uint256 i = 0; i <= 6; i++) {
            midnight.setDefaultSettlementFee(address(loanToken), i, 10 * CBP);
        }
        Offer memory boughtOffer = buy(30 days, 1e18, discountTick);
        bytes32 marketId = _marketId(boughtOffer.market);
        (uint128 credit, uint128 pendingFee,) =
            midnight.updatePositionView(boughtOffer.market, marketId, address(adapter));
        uint256 settlementFee = midnight.settlementFee(marketId, 30 days);
        assertGt(settlementFee, 0, "nonzero settlement fee");
        uint256 sellerAssets = uint256(credit).mulDivDown(1e18 - settlementFee, 1e18);
        assertGe(pendingFee, credit - sellerAssets, "released credit fee covers settlement fee");
        assertGe(sellerAssets, credit - pendingFee, "proceeds cover net credit sold");
        Offer memory offer = makeExternalOffer(boughtOffer.market, true, credit, MAX_TICK);
        uint256 vaultBalanceBefore = loanToken.balanceOf(address(parentVault));

        uint256 snapshot = vm.snapshotState();
        vm.prank(address(adapter));
        (uint256 midnightBuyerAssets, uint256 midnightSellerAssets) =
            midnight.take(offer, "", credit, address(adapter), address(adapter), address(adapter), "");
        vm.revertToStateAndDelete(snapshot);

        vm.prank(signerAllocator);
        (uint256 returnedBuyerAssets, uint256 returnedSellerAssets) = adapter.take(offer, "", credit, "");

        assertGt(midnightBuyerAssets, midnightSellerAssets, "buyer pays settlement fee");
        assertEq(returnedBuyerAssets, midnightBuyerAssets, "buyer assets");
        assertEq(returnedSellerAssets, midnightSellerAssets, "seller assets");
        assertEq(loanToken.balanceOf(address(parentVault)), vaultBalanceBefore + sellerAssets, "net proceeds");
        assertEq(adapter.marketData(marketId).netCredit, 0, "position sold");
        (, uint128 remainingPendingFee,) = midnight.updatePositionView(boughtOffer.market, marketId, address(adapter));
        assertEq(remainingPendingFee, 0, "credit fee released");
    }

    function testMaturedMarketsRemainTracked() public {
        Offer memory first = buy(1, 1e18);
        Offer memory second = buy(2, 1e18);
        skip(3);
        assertEq(adapter.realAssets(), 2e18, "realAssets");
        assertMarkets([_marketId(first.market), _marketId(second.market)]);
    }

    function testSecondBuyOnSameMarketDoesNotReinsert() public {
        Offer memory first = buy(7 days, 1e18);

        Offer memory second = makeBuyOffer(7 days, 1e18, MAX_TICK);
        second.group = bytes32("second");
        midnight.supplyCollateral(second.market, 0, 0.5e18, taker);
        midnight.supplyCollateral(second.market, 1, 0.5e18, taker);
        take(second);

        assertMarkets([_marketId(first.market)]);
    }

    function testZeroUnitBuyDoesNotInsertMarket() public {
        Offer memory first = buy(1 days, 1e18);
        Offer memory offer = makeBuyOffer(7 days, 1e18, MAX_TICK);
        bytes memory data = ratify([offer], signerAllocator);
        vm.prank(taker);
        midnight.take(offer, data, 0, taker, taker, address(0), "");

        assertEq(
            abi.encode(adapter.marketData(_marketId(offer.market))), abi.encode(MarketData(0, 0, 0, 0, false, false, 0))
        );
        assertEq(parentVault.allocation(adapter.adapterId()), 1e18);
        assertMarkets([_marketId(first.market)]);
    }

    function testBuyEvent() public {
        Offer memory offer = makeBuyOffer(7 days, 1e18, MAX_TICK);
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        midnight.supplyCollateral(offer.market, 1, offer.maxUnits, taker);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.Buy(_marketId(offer.market), 1e18, 1e18, 1e18, 0);
        take(offer);
        assertGe(loanToken.allowance(address(adapter), address(midnight)), type(uint96).max / 2, "midnight allowance");
        assertEq(loanToken.allowance(address(adapter), address(parentVault)), 0);
    }

    function testMakerBuyRestoresLowMidnightAllowance() public {
        Offer memory offer = makeBuyOffer(7 days, 1e18, MAX_TICK);
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        midnight.supplyCollateral(offer.market, 1, offer.maxUnits, taker);

        vm.prank(address(adapter));
        SafeERC20Lib.safeApprove(address(loanToken), address(midnight), 0);

        vm.prank(address(adapter));
        SafeERC20Lib.safeApprove(address(loanToken), address(midnight), 1);

        take(offer);

        assertGe(loanToken.allowance(address(adapter), address(midnight)), type(uint96).max / 2, "midnight allowance");
    }

    /* ACCRUAL */

    function testPurchaseDiscountAccruesAtConstantRate() public {
        uint256 duration = 30 days;
        uint256 vaultBalanceBefore = loanToken.balanceOf(address(parentVault));
        Offer memory offer = buy(duration, 1e18, discountTick);
        uint256 paid = vaultBalanceBefore - loanToken.balanceOf(address(parentVault));
        uint256 interest = offer.maxUnits - paid;
        assertGt(interest, 0, "bought at a discount");
        uint256 rate = interest * 1e18 / (paid * duration);

        assertEq(adapter.realAssets(), uint256(offer.maxUnits).mulDivDown(1e18, 1e18 + rate * duration), "at buy");
        assertGe(adapter.realAssets(), paid, "rounding is realized immediately");
        assertLt(
            adapter.realAssets() - paid, uint256(offer.maxUnits).mulDivUp(duration, 1e18), "initial rounding is bounded"
        );
        skip(duration / 3);
        assertEq(
            adapter.realAssets(),
            uint256(offer.maxUnits).mulDivDown(1e18, 1e18 + rate * (2 * duration / 3)),
            "a third of the way"
        );
        skip(2 * duration / 3);
        assertEq(adapter.realAssets(), offer.maxUnits, "net credit at maturity");
        skip(365 days);
        assertEq(adapter.realAssets(), offer.maxUnits, "flat after maturity");
    }

    function testSecondBuyAccruesExistingDiscount() public {
        uint256 vaultBalanceBefore = loanToken.balanceOf(address(parentVault));
        Offer memory first = buy(30 days, 1e18, discountTick);
        uint256 firstPaid = vaultBalanceBefore - loanToken.balanceOf(address(parentVault));
        uint256 firstRate = (first.maxUnits - firstPaid) * 1e18 / (firstPaid * 30 days);
        skip(15 days);
        uint256 valueBefore = adapter.realAssets();
        vaultBalanceBefore = loanToken.balanceOf(address(parentVault));

        Offer memory second = makeBuyOffer(15 days, 2e18, TickLib.priceToTick(0.9e18, DEFAULT_TICK_SPACING));
        second.group = bytes32("second buy");
        assertEq(_marketId(first.market), _marketId(second.market), "same market");
        midnight.supplyCollateral(second.market, 0, second.maxUnits, taker);
        midnight.supplyCollateral(second.market, 1, second.maxUnits, taker);
        take(second);

        uint256 paid = vaultBalanceBefore - loanToken.balanceOf(address(parentVault));
        uint256 totalNetCredit = uint256(first.maxUnits) + second.maxUnits;
        uint256 amortizedValue = uint256(first.maxUnits).mulDivDown(1e18, 1e18 + firstRate * 15 days) + paid;
        uint256 rate = (totalNetCredit - amortizedValue) * 1e18 / (amortizedValue * 15 days);
        uint256 valueAfter = totalNetCredit.mulDivDown(1e18, 1e18 + rate * 15 days);
        assertEq(adapter.realAssets(), valueAfter, "second purchase updates the rate");
        assertGe(valueAfter, valueBefore + paid, "rounding is realized immediately");
        skip(15 days / 2);
        assertEq(
            adapter.realAssets(),
            totalNetCredit.mulDivDown(1e18, 1e18 + rate * (15 days / 2)),
            "combined discount accrues"
        );
        skip(15 days / 2);
        assertEq(adapter.realAssets(), totalNetCredit, "net credit at maturity");
    }

    function testWithdrawZeroPreservesAmortizedValue() public {
        uint256 vaultBalanceBefore = loanToken.balanceOf(address(parentVault));
        Offer memory offer = buy(30 days, 1e18, discountTick);
        uint256 paid = vaultBalanceBefore - loanToken.balanceOf(address(parentVault));
        uint256 rate = (offer.maxUnits - paid) * 1e18 / (paid * 30 days);
        skip(1 days);
        uint256 valueBefore = adapter.realAssets();

        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.WithdrawToVault(_marketId(offer.market), 0, offer.maxUnits);
        withdrawToVault(offer.market, 0);
        assertEq(adapter.realAssets(), valueBefore, "no discount realized by synchronization");

        skip(1 days);
        uint256 expectedValue = uint256(offer.maxUnits).mulDivDown(1e18, 1e18 + rate * 28 days);
        assertEq(adapter.realAssets(), expectedValue, "rate unchanged by synchronization");
    }

    function testShortfallAllowanceAllowsSaleAtAmortizedValue() public {
        deal(address(loanToken), address(parentVault), 1e18);
        Offer memory offer = buy(30 days, 1e18, discountTick);
        parentVault.setTotalAssets(1e18);

        OracleMock(storedCollaterals[0].oracle).setPrice(ORACLE_PRICE_SCALE / 4);
        OracleMock(storedCollaterals[1].oracle).setPrice(ORACLE_PRICE_SCALE / 4);
        midnight.liquidate(offer.market, 0, 0, 0, taker, false, address(this), address(0), "");
        (uint128 credit, uint128 pendingFee,) =
            midnight.updatePositionView(offer.market, _marketId(offer.market), address(adapter));

        // Round up to a tick covering the amortized value, including rate-rounding dust.
        uint256 sellTick =
            TickLib.priceToTick(adapter.realAssets().mulDivUp(1e18, credit - pendingFee), DEFAULT_TICK_SPACING);
        assertLt(sellTick, MAX_TICK, "below par");
        parentVault.setTotalAssets(adapter.realAssets() + loanToken.balanceOf(address(parentVault)));
        uint256 rate = adapter.marketData(_marketId(offer.market)).netRate;
        uint256 assetsBefore = adapter.realAssets();
        setShortfallAllowance(0);
        sellUnits(offer.market, credit / 2, sellTick);

        assertGe(
            loanToken.balanceOf(address(parentVault)) + adapter.realAssets(),
            parentVault.totalAssets(),
            "vault assets covered"
        );
        assertLt(adapter.realAssets(), assetsBefore, "position partially sold");
        assertGt(adapter.realAssets(), 0, "position remains");
        assertEq(adapter.marketData(_marketId(offer.market)).netRate, rate, "rate unchanged");
        assertLt(loanToken.balanceOf(address(parentVault)), 1e18, "market loss remains");
    }

    function testRealAssetsPastAllMaturities() public {
        Offer memory offerA = buy(7 days, 1e18, discountTick);
        Offer memory offerB = buy(30 days, 2e18, discountTick);
        Offer memory offerC = buy(90 days, 3e18, discountTick);
        skip(100 days);

        assertEq(adapter.realAssets(), offerA.maxUnits + offerB.maxUnits + offerC.maxUnits, "sum of net credits");
        assertMarkets([_marketId(offerA.market), _marketId(offerB.market), _marketId(offerC.market)]);
    }

    function testSellBeforeMaturityRemovesNetCredit() public {
        uint256 duration = 30 days;
        Offer memory offer = buy(duration, 1e18, discountTick);
        skip(duration / 2);
        uint256 valueBefore = adapter.realAssets();

        sell(offer.market, offer.maxUnits / 2);

        assertEq(
            adapter.realAssets(),
            valueBefore.mulDivDown(offer.maxUnits - offer.maxUnits / 2, offer.maxUnits),
            "proportional amortized value removed"
        );
        skip(duration / 2);
        assertEq(adapter.realAssets(), offer.maxUnits - offer.maxUnits / 2, "remaining net credit unchanged");
    }

    function testSellAllBeforeMaturity() public {
        Offer memory offer = buy(30 days, 1e18, discountTick);
        skip(10 days);
        deal(address(loanToken), taker, offer.maxUnits);

        sell(offer.market, offer.maxUnits);

        assertEq(adapter.realAssets(), 0, "realAssets");
        assertEq(adapter.marketIdsLength(), 0, "marketIdsLength");
        assertGe(loanToken.allowance(address(adapter), address(parentVault)), type(uint96).max / 2, "vault allowance");
        assertGe(loanToken.allowance(address(adapter), address(midnight)), type(uint96).max / 2, "midnight allowance");
    }

    function testRealAssetsUsesCachedNetCredit(uint256 elapsed) public {
        elapsed = bound(elapsed, 0, 60 days);
        midnight.setDefaultContinuousFee(address(loanToken), MAX_CONTINUOUS_FEE);
        uint256 vaultBalanceBefore = loanToken.balanceOf(address(parentVault));
        Offer memory offer = buy(30 days, 1e18, discountTick);
        bytes32 marketId = _marketId(offer.market);
        uint128 netCredit = adapter.marketData(marketId).netCredit;
        uint256 paid = vaultBalanceBefore - loanToken.balanceOf(address(parentVault));
        uint256 rate = (netCredit - paid) * 1e18 / (paid * 30 days);

        skip(elapsed);
        (uint128 credit, uint128 pendingFee,) = midnight.updatePosition(offer.market, address(adapter));
        assertEq(credit - pendingFee, netCredit, "continuous fees preserve net credit");

        vm.mockCallRevert(
            address(midnight), abi.encodeWithSelector(IMidnight.updatePositionView.selector), "position read"
        );
        uint256 timeToMaturity = offer.market.maturity.zeroFloorSub(block.timestamp);
        assertEq(
            adapter.realAssets(), uint256(netCredit).mulDivDown(1e18, 1e18 + rate * timeToMaturity), "cached net credit"
        );

        // A loss-factor change makes realAssets fall back to reading Midnight.
        this.realizeDefault(offer.market, ORACLE_PRICE_SCALE / 4);
        vm.expectRevert("position read");
        adapter.realAssets();
    }

    function testCurrentNetCreditMatchesMidnight(
        uint128 credit,
        uint128 pendingFee,
        uint128 lastLossFactor,
        uint128 lossFactor,
        uint256 elapsed
    ) public {
        pendingFee = uint128(bound(pendingFee, 0, credit));
        // A loss factor equal to the cached one (0) would make realAssets skip Midnight.
        lossFactor = uint128(bound(lossFactor, lastLossFactor > 0 ? lastLossFactor : 1, type(uint128).max));
        elapsed = bound(elapsed, 0, 60 days);
        Offer memory offer = buy(30 days, 1e18, MAX_TICK);
        bytes32 marketId = _marketId(offer.market);

        stdstore.enable_packed_slots();
        setMidnightCredit(marketId, address(adapter), credit);
        stdstore.enable_packed_slots()
            .target(address(midnight))
            .sig("pendingFee(bytes32,address)")
            .with_key(marketId)
            .with_key(address(adapter))
            .checked_write(pendingFee);
        stdstore.enable_packed_slots()
            .target(address(midnight))
            .sig("lastLossFactor(bytes32,address)")
            .with_key(marketId)
            .with_key(address(adapter))
            .checked_write(lastLossFactor);
        stdstore.enable_packed_slots()
            .target(address(midnight))
            .sig("lossFactor(bytes32)")
            .with_key(marketId)
            .checked_write(lossFactor);

        skip(elapsed);
        (uint128 expectedCredit, uint128 expectedPendingFee,) =
            midnight.updatePositionView(offer.market, marketId, address(adapter));
        assertEq(adapter.realAssets(), expectedCredit - expectedPendingFee, "same net credit as Midnight");
    }

    function testCurrentNetCreditAcrossLossAndAccrual(uint256 units, uint256 fee, uint256 elapsed, bool fullLoss)
        public
    {
        units = bound(units, 1000, 100e18);
        fee = bound(fee, 0, MAX_CONTINUOUS_FEE);
        elapsed = bound(elapsed, 0, 60 days);
        midnight.setDefaultContinuousFee(address(loanToken), fee);
        uint256 vaultBalanceBefore = loanToken.balanceOf(address(parentVault));
        Offer memory offer = buy(30 days, units, discountTick);
        uint128 netCredit = adapter.marketData(_marketId(offer.market)).netCredit;
        uint256 paid = vaultBalanceBefore - loanToken.balanceOf(address(parentVault));
        uint256 rate = (netCredit - paid) * 1e18 / (paid * 30 days);

        skip(elapsed);
        assertCurrentNetCredit(offer.market, rate);

        uint256 price = fullLoss ? 0 : ORACLE_PRICE_SCALE / 4;
        OracleMock(storedCollaterals[0].oracle).setPrice(price);
        OracleMock(storedCollaterals[1].oracle).setPrice(price);
        midnight.liquidate(offer.market, 0, 0, 0, taker, false, address(this), address(0), "");
        assertCurrentNetCredit(offer.market, rate);

        midnight.updatePosition(offer.market, address(adapter));
        assertCurrentNetCredit(offer.market, rate);

        skip(30 days);
        assertCurrentNetCredit(offer.market, rate);
    }

    function testRealAssetsLossFallbackAndCacheSynchronization(uint256 units) public {
        units = bound(units, 1000, 100e18);
        midnight.setDefaultContinuousFee(address(loanToken), MAX_CONTINUOUS_FEE);
        uint256 vaultBalanceBefore = loanToken.balanceOf(address(parentVault));
        Offer memory offer = buy(30 days, units, discountTick);
        bytes32 marketId = _marketId(offer.market);
        uint128 oldNetCredit = adapter.marketData(marketId).netCredit;
        uint256 paid = vaultBalanceBefore - loanToken.balanceOf(address(parentVault));
        uint256 rate = (oldNetCredit - paid) * 1e18 / (paid * 30 days);
        skip(15 days);

        OracleMock(storedCollaterals[0].oracle).setPrice(ORACLE_PRICE_SCALE / 4);
        OracleMock(storedCollaterals[1].oracle).setPrice(ORACLE_PRICE_SCALE / 4);
        midnight.liquidate(offer.market, 0, 0, 0, taker, false, address(this), address(0), "");

        (uint128 credit, uint128 pendingFee,) = midnight.updatePositionView(offer.market, marketId, address(adapter));
        uint256 expectedValue = uint256(credit - pendingFee).mulDivDown(1e18, 1e18 + rate * 15 days);
        assertLt(credit - pendingFee, oldNetCredit, "loss realized");
        assertEq(adapter.realAssets(), expectedValue, "exact loss-adjusted amortized value");
        assertEq(adapter.marketData(marketId).netCredit, oldNetCredit, "view does not update the cache");

        midnight.updatePosition(offer.market, address(adapter));
        assertEq(adapter.realAssets(), expectedValue, "permissionless position update");

        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.WithdrawToVault(marketId, 0, credit - pendingFee);
        withdrawToVault(offer.market, 0);
        vm.mockCallRevert(
            address(midnight), abi.encodeWithSelector(IMidnight.updatePositionView.selector), "position read"
        );
        assertGt(midnight.lossFactor(marketId), 0, "bad debt keeps fallback active");
        vm.expectRevert("position read");
        adapter.realAssets();
    }

    function testLossBeforeMaturityIsVisibleWithoutPing() public {
        uint256 duration = 30 days;
        Offer memory offer = buy(duration, 1e18, discountTick);
        bytes32 marketId = _marketId(offer.market);
        skip(duration / 2);
        uint256 valueBefore = adapter.realAssets();

        OracleMock(storedCollaterals[0].oracle).setPrice(ORACLE_PRICE_SCALE / 4);
        OracleMock(storedCollaterals[1].oracle).setPrice(ORACLE_PRICE_SCALE / 4);
        midnight.liquidate(offer.market, 0, 0, 0, taker, false, address(this), address(0), "");

        assertGt(midnight.lossFactor(marketId), midnight.lastLossFactor(marketId, address(adapter)));
        assertEq(midnight.credit(marketId, address(adapter)), offer.maxUnits, "position not updated");
        assertEq(adapter.marketData(marketId).netCredit, offer.maxUnits, "cap accounting not updated");
        uint256 valueAfter = adapter.realAssets();
        assertApproxEqAbs(valueAfter, valueBefore / 2, 2, "half the value is lost");
        skip(duration / 2);
        (uint128 credit, uint128 pendingFee,) = midnight.updatePositionView(offer.market, marketId, address(adapter));
        assertEq(adapter.realAssets(), credit - pendingFee, "net credit at maturity");
        assertGt(adapter.realAssets(), valueAfter, "remaining discount accrued");
    }

    function testRealAssetsSeesLossesAcrossMaturities() public {
        Offer[3] memory offers = [buy(1, 1e18), buy(7 days, 1e18), buy(30 days, 1e18)];
        OracleMock(storedCollaterals[0].oracle).setPrice(ORACLE_PRICE_SCALE / 4);
        OracleMock(storedCollaterals[1].oracle).setPrice(ORACLE_PRICE_SCALE / 4);
        skip(1);

        for (uint256 i = 0; i < offers.length; i++) {
            bytes32 marketId = _marketId(offers[i].market);
            midnight.liquidate(offers[i].market, 0, 0, 0, taker, false, address(this), address(0), "");

            assertEq(midnight.credit(marketId, address(adapter)), 1e18, "position not updated");
            assertEq(adapter.marketData(marketId).netCredit, 1e18, "cap accounting not updated");
            assertApproxEqAbs(adapter.realAssets(), 3e18 - (i + 1) * 0.5e18, offers.length, "loss visible");
        }
    }

    function testFullLossCanBeRemovedWithWithdrawZero() public {
        Offer memory offer = buy(7 days, 1e18);
        bytes32 marketId = _marketId(offer.market);
        OracleMock(storedCollaterals[0].oracle).setPrice(0);
        OracleMock(storedCollaterals[1].oracle).setPrice(0);
        midnight.liquidate(offer.market, 0, 0, 0, taker, false, address(this), address(0), "");

        assertEq(midnight.lossFactor(marketId), type(uint128).max, "total loss");
        assertEq(adapter.realAssets(), 0, "loss visible before cleanup");
        assertEq(adapter.marketIdsLength(), 1, "market still tracked");

        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.WithdrawToVault(marketId, 0, 0);
        withdrawToVault(offer.market, 0);

        assertEq(adapter.marketIdsLength(), 0, "market removed");
        assertEq(adapter.marketData(marketId).netCredit, 0, "netCredit");
        assertEq(parentVault.allocation(adapter.adapterId()), 0, "allocation");
    }

    /* FEES */

    function testContinuousFeeIsNotALoss() public {
        midnight.setDefaultContinuousFee(address(loanToken), MAX_CONTINUOUS_FEE);
        uint256 duration = 30 days;
        Offer memory offer = buy(duration, 1e18, discountTick);
        bytes32 marketId = _marketId(offer.market);

        uint256 pendingFee = midnight.pendingFee(marketId, address(adapter));
        assertGt(pendingFee, 0, "pendingFee");
        uint128 netCredit = adapter.marketData(marketId).netCredit;
        assertEq(netCredit, offer.maxUnits - pendingFee, "net credit excludes the pending fee");

        // The fee accrues out of the credit and of the pending fee alike, so the net credit does not move.
        skip(duration / 2);
        uint256 valueBefore = adapter.realAssets();
        withdrawToVault(offer.market, 0);
        assertLt(midnight.pendingFee(marketId, address(adapter)), pendingFee, "fee accrued");
        uint128 netCreditAfter = adapter.marketData(marketId).netCredit;
        assertEq(netCreditAfter, netCredit, "net credit unchanged");
        assertEq(adapter.realAssets(), valueBefore, "no loss booked");

        skip(duration / 2);
        assertEq(adapter.realAssets(), netCredit, "net credit at maturity");
    }

    function testBuyAtLossReverts() public {
        midnight.setDefaultContinuousFee(address(loanToken), MAX_CONTINUOUS_FEE);
        // At par, the pending fee makes the net credit lower than the assets paid.
        Offer memory offer = makeBuyOffer(30 days, 1e18, MAX_TICK);
        midnight.supplyCollateral(offer.market, 0, 1e18, taker);
        midnight.supplyCollateral(offer.market, 1, 1e18, taker);
        vm.expectRevert(IMidnightAdapterBase.BuyAtLoss.selector);
        take(offer);
    }

    function testBuyPostMaturityReverts(uint256 elapsed) public {
        elapsed = bound(elapsed, 0, 365 days);
        Offer memory offer = makeBuyOffer(30 days, 1e18, MAX_TICK);
        offer.expiry = type(uint256).max;
        // The taker needs credit to sell: Midnight itself refuses new debt after maturity.
        Offer memory sellOffer = makeExternalOffer(offer.market, false, 1e18, MAX_TICK);
        deal(address(loanToken), taker, 1e18);
        vm.prank(taker);
        midnight.take(sellOffer, "", sellOffer.maxUnits, taker, address(0), address(0), "");
        skip(30 days + elapsed);

        vm.expectRevert(IMidnightAdapterBase.BuyPostMaturity.selector);
        take(offer);
    }

    /// @dev Distinct fees per time-to-maturity bucket, each within its bucket's max, before and after maturity.
    function testForceDeallocateWithSettlementFee(uint256 assets, uint256 feeCbp, uint256 elapsed) public {
        assets = bound(assets, 1, 1e18);
        feeCbp = bound(feeCbp, 0, MAX_SETTLEMENT_FEE_0_DAYS / CBP);
        elapsed = bound(elapsed, 1, 8 days);
        for (uint256 i = 0; i <= 6; i++) {
            midnight.setDefaultSettlementFee(address(loanToken), i, feeCbp * CBP * (i == 0 ? 1 : i));
        }
        Offer memory offer = buy(7 days, 1e18);
        skip(elapsed);
        bytes32 marketId = _marketId(offer.market);
        uint256 vaultBalanceBefore = loanToken.balanceOf(address(parentVault));
        uint256 claimableFeeBefore = midnight.claimableSettlementFee(address(loanToken));
        uint256 settlementFee = assets.mulDivUp(
            midnight.settlementFee(marketId, offer.market.maturity.zeroFloorSub(block.timestamp)), 1e18
        );
        deal(address(loanToken), address(this), assets + settlementFee);

        forceDeallocate(offer.market, assets);

        assertEq(loanToken.balanceOf(address(parentVault)), vaultBalanceBefore + assets, "vault balance");
        assertEq(adapter.marketData(marketId).netCredit, 1e18 - assets, "netCredit");
        assertEq(midnight.credit(marketId, address(this)), assets, "caller got the credit");
        assertEq(loanToken.balanceOf(address(this)), 0, "caller paid the credit value and the settlement fee");
        assertEq(loanToken.balanceOf(address(adapter)), 0, "adapter balance");
        assertEq(
            midnight.claimableSettlementFee(address(loanToken)), claimableFeeBefore + settlementFee, "settlement fee"
        );
    }

    function testForceDeallocateRestoresMidnightAllowance() public {
        for (uint256 i = 0; i <= 6; i++) {
            midnight.setDefaultSettlementFee(address(loanToken), i, 10 * CBP);
        }
        Offer memory offer = buy(7 days, 1e18);
        bytes32 marketId = _marketId(offer.market);
        skip(1);
        uint256 assets = 0.5e18;
        uint256 settlementFee = assets.mulDivUp(10 * CBP, 1e18);
        deal(address(loanToken), address(this), assets + settlementFee);
        vm.prank(address(adapter));
        SafeERC20Lib.safeApprove(address(loanToken), address(midnight), 0);
        uint256 vaultBalanceBefore = loanToken.balanceOf(address(parentVault));
        uint256 claimableFeeBefore = midnight.claimableSettlementFee(address(loanToken));

        forceDeallocate(offer.market, assets);

        assertEq(loanToken.balanceOf(address(parentVault)), vaultBalanceBefore + assets, "vault balance");
        assertEq(adapter.marketData(marketId).netCredit, 1e18 - assets, "netCredit");
        assertEq(loanToken.balanceOf(address(this)), 0, "caller paid credit value and settlement fee");
        assertEq(loanToken.balanceOf(address(adapter)), 0, "adapter balance");
        assertEq(
            midnight.claimableSettlementFee(address(loanToken)), claimableFeeBefore + settlementFee, "settlement fee"
        );
    }

    /// @dev Funded: no allowance. Not funded: the allowance from setUp, no balance.
    function testForceDeallocateCallerMustPay(bool funded) public {
        Offer memory boughtOffer = buy(7 days, 1e18);
        bytes32 marketId = _marketId(boughtOffer.market);
        uint256 vaultBalanceBefore = loanToken.balanceOf(address(parentVault));
        if (funded) {
            deal(address(loanToken), address(this), 0.5e18);
            SafeERC20Lib.safeApprove(address(loanToken), address(adapter), 0);
        }

        vm.expectRevert(
            loanTokenType == 1 ? ErrorsLib.TransferFromReturnedFalse.selector : ErrorsLib.TransferFromReverted.selector
        );
        forceDeallocate(boughtOffer.market, 0.5e18);

        assertEq(adapter.marketData(marketId).netCredit, 1e18, "netCredit unchanged");
        assertEq(midnight.credit(marketId, address(adapter)), 1e18, "sale reverted");
        assertEq(loanToken.balanceOf(address(parentVault)), vaultBalanceBefore, "vault balance unchanged");
    }

    /// @dev The settlement fee is pulled from the caller with the credit value, before the take.
    function testForceDeallocateCallerMustPaySettlementFee() public {
        for (uint256 i = 0; i <= 6; i++) {
            midnight.setDefaultSettlementFee(address(loanToken), i, 10 * CBP);
        }
        Offer memory boughtOffer = buy(7 days, 1e18);
        skip(1);
        deal(address(loanToken), address(this), 0.5e18);

        vm.expectRevert(
            loanTokenType == 1 ? ErrorsLib.TransferFromReturnedFalse.selector : ErrorsLib.TransferFromReverted.selector
        );
        forceDeallocate(boughtOffer.market, 0.5e18);
    }

    /// forge-config: default.isolate = true
    function testForceDeallocateRealVaultWithSettlementFee() public {
        setUpRealVault();
        for (uint256 i = 0; i <= 6; i++) {
            midnight.setDefaultSettlementFee(address(loanToken), i, 10 * CBP);
        }
        Offer memory boughtOffer = buyOnRealVault(7 days, 1e18);
        bytes32 marketId = _marketId(boughtOffer.market);
        skip(1);
        uint256 settlementFee = uint256(0.5e18).mulDivUp(10 * CBP, 1e18);
        realVault.transfer(taker, 1);
        uint256 sharesBefore = realVault.balanceOf(address(this));
        uint256 expectedPenaltyShares = realVault.previewWithdraw(0.01e18);
        realVault.approve(taker, expectedPenaltyShares);
        deal(address(loanToken), taker, 0.5e18 + settlementFee);
        vm.startPrank(taker);
        SafeERC20Lib.safeApprove(address(loanToken), address(adapter), 0.5e18 + settlementFee);
        midnight.setIsAuthorized(address(adapter), true, taker);

        uint256 penaltyShares =
            realVault.forceDeallocate(address(adapter), abi.encode(boughtOffer.market, taker), 0.5e18, address(this));
        vm.stopPrank();

        assertEq(penaltyShares, expectedPenaltyShares, "penalty shares");
        assertEq(realVault.balanceOf(address(this)), sharesBefore - penaltyShares, "penalty charged to onBehalf");
        assertEq(loanToken.balanceOf(taker), 0, "credit value and settlement fee charged to caller");
        assertEq(midnight.debt(marketId, taker), 0.5e18, "bought credit repaid the caller's debt");
        assertEq(loanToken.balanceOf(address(this)), 0, "onBehalf token balance");
        assertEq(loanToken.balanceOf(address(adapter)), 0, "adapter balance");
        assertEq(loanToken.balanceOf(address(realVault)), 9.5e18, "vault balance");
        assertEq(adapter.marketData(marketId).netCredit, 0.5e18, "netCredit");
        assertEq(realVault.allocation(adapter.adapterId()), 0.5e18, "allocation");
        assertEq(realVault.totalAssets(), 10e18 - 0.01e18, "only penalty reduces totalAssets");
    }

    /* ENTER GATES */

    function testEnterGateNoGate(bool adapterIsMaker) public {
        setUpEnterGateRealVault(true);
        Offer memory offer = makeEnterGateBuyOffer(address(0), adapterIsMaker);

        takeEnterGateOffer(offer, adapterIsMaker);

        assertEq(adapter.marketData(_marketId(offer.market)).netCredit, 1e18);
        assertEq(realVault.allocation(adapter.adapterId()), 1e18);
    }

    function testEnterGateRegisteredGate(bool adapterIsMaker) public {
        (IKRCompatibleEnterGateFactory gateFactory, IWhitelistEnterSubGate gate) = setUpEnterGateRealVault(true);
        address wrapper = createIKRCompatibleEnterGate(gateFactory, gate);
        Offer memory offer = makeEnterGateBuyOffer(wrapper, adapterIsMaker);
        assertTrue(gate.creditIncreaseAllowed(address(adapter)));

        takeEnterGateOffer(offer, adapterIsMaker);

        assertEq(adapter.marketData(_marketId(offer.market)).netCredit, 1e18);
        assertEq(realVault.allocation(adapter.adapterId()), 1e18);
        assertEq(loanToken.balanceOf(address(realVault)), 9e18);
    }

    function testEnterGateRequiresEnabledAdmissionAndRegisteredFactory(bool enabled, bool adapterIsMaker) public {
        (IKRCompatibleEnterGateFactory gateFactory, IWhitelistEnterSubGate gate) = setUpEnterGateRealVault(true);
        IKRCompatibleEnterGate wrapper =
            IKRCompatibleEnterGate(gateFactory.createIKRCompatibleEnterGate(address(gate), enabled, bytes32(0)));
        if (!enabled) wrapper.addAdmitterFactory(address(factory));
        gate.setIsWhitelisted(true, address(adapter), true);
        gate.setIsWhitelisted(false, taker, true);
        gate.setIsWhitelisted(false, makeAddr("externalSeller"), true);
        Offer memory offer = makeEnterGateBuyOffer(address(wrapper), adapterIsMaker);

        assertTrue(gateFactory.isCreated(address(wrapper)));
        assertEq(wrapper.admitterFactory(address(factory)), !enabled);
        vm.expectRevert(IMidnightAdapterBase.IncorrectEnterGate.selector);
        takeEnterGateOffer(offer, adapterIsMaker);
    }

    /// forge-config: default.isolate = true
    function testEnterGateMultipleVaults(bool adapterIsMaker) public {
        (IKRCompatibleEnterGateFactory gateFactory, IWhitelistEnterSubGate gate) = setUpEnterGateRealVault(true);
        address wrapper = createIKRCompatibleEnterGate(gateFactory, gate);
        Offer memory first = makeEnterGateBuyOffer(wrapper, adapterIsMaker);
        takeEnterGateOffer(first, adapterIsMaker);
        IMidnightAdapter firstAdapter = adapter;
        IVaultV2 firstVault = realVault;
        realVault.transfer(recipient, 1);

        setUpRealVault();
        adapter = IMidnightAdapter(
            factory.createMidnightAdapter(address(realVault), allDurations, address(gateFactory), bytes32(uint256(1)))
        );
        disableDurationCaps(adapter);
        setUpMaxTtm(type(uint32).max);
        setUpMaxMarkets(adapter, adapter.MAX_MAX_MARKETS());
        submitAndCall(realVault, abi.encodeCall(IVaultV2.addAdapter, (address(adapter))));
        submitAndCall(realVault, abi.encodeCall(IVaultV2.setIsAllocator, (address(adapter), true)));
        addSubRatifier(adapter, address(priceRatifier));
        bytes memory idData = abi.encode("this", address(adapter));
        submitAndCall(realVault, abi.encodeCall(IVaultV2.increaseAbsoluteCap, (idData, type(uint128).max)));
        submitAndCall(realVault, abi.encodeCall(IVaultV2.increaseRelativeCap, (idData, 1e18)));
        storedOffer.maker = address(adapter);
        storedOffer.ratifier = address(adapter);
        storedOffer.callback = address(adapter);
        Offer memory second = makeEnterGateBuyOffer(wrapper, !adapterIsMaker);
        second.group = bytes32("second vault");
        assertFalse(IKRCompatibleEnterGate(wrapper).canIncreaseCredit(address(this)));

        vm.expectRevert(IMidnight.BuyerGatedFromIncreasingCredit.selector);
        takeEnterGateOffer(second, !adapterIsMaker);

        gate.setIsWhitelisted(true, address(adapter), true);
        takeEnterGateOffer(second, !adapterIsMaker);

        assertEq(_marketId(first.market), _marketId(second.market));
        assertEq(midnight.credit(_marketId(first.market), address(firstAdapter)), 1e18);
        assertEq(midnight.credit(_marketId(first.market), address(adapter)), 1e18);
        address buyer = makeForceDeallocateBuyer(firstAdapter);
        authorizeForceDeallocateBuyer(buyer, adapter);
        firstVault.transfer(buyer, 1);
        this.forceDeallocateFromVault(firstVault, firstAdapter, first.market, buyer, 0.5e18);
        assertFalse(IKRCompatibleEnterGate(wrapper).canIncreaseCredit(buyer));
        realVault.transfer(buyer, 1);
        this.forceDeallocateFromVault(realVault, adapter, second.market, buyer, 0.5e18);
        assertFalse(IKRCompatibleEnterGate(wrapper).canIncreaseCredit(buyer));
        assertEq(midnight.credit(_marketId(first.market), buyer), 1e18);
        assertEq(midnight.credit(_marketId(first.market), address(firstAdapter)), 0.5e18);
        assertEq(midnight.credit(_marketId(first.market), address(adapter)), 0.5e18);
    }

    function testEnterGateMultipleMarkets(bool adapterIsMaker, bool sharedSubGate) public {
        (IKRCompatibleEnterGateFactory gateFactory, IWhitelistEnterSubGate gate) = setUpEnterGateRealVault(true);
        IWhitelistEnterSubGate otherGate = gate;
        if (!sharedSubGate) {
            otherGate = IWhitelistEnterSubGate(
                deployCode(
                    "WhitelistEnterSubGate.sol:WhitelistEnterSubGate:default",
                    abi.encode(address(this), address(this), false, false)
                )
            );
            otherGate.setIsWhitelister(true, address(this), true);
            otherGate.setIsWhitelister(false, address(this), true);
        }
        address firstWrapper = createIKRCompatibleEnterGate(gateFactory, gate);
        address secondWrapper = createIKRCompatibleEnterGate(gateFactory, otherGate);
        Offer memory first = makeEnterGateBuyOffer(firstWrapper, adapterIsMaker);
        takeEnterGateOffer(first, adapterIsMaker);
        Offer memory second = makeEnterGateBuyOffer(secondWrapper, !adapterIsMaker);
        second.group = bytes32("second gate");
        takeEnterGateOffer(second, !adapterIsMaker);

        assertEq(adapter.marketData(_marketId(first.market)).netCredit, 1e18);
        assertEq(adapter.marketData(_marketId(second.market)).netCredit, 1e18);
        assertEq(adapter.marketIdsLength(), 2);
        assertEq(realVault.allocation(adapter.adapterId()), 2e18);
        assertEq(realVault.allocation(keccak256(familyIdData(first.market))), 1e18);
        assertEq(realVault.allocation(keccak256(familyIdData(second.market))), 1e18);
        assertEq(loanToken.balanceOf(address(realVault)), 8e18);
    }

    /// forge-config: default.isolate = false
    function testEnterGateOneGateTwoMarkets() public {
        (IKRCompatibleEnterGateFactory gateFactory, IWhitelistEnterSubGate gate) = setUpEnterGateRealVault(true);
        address wrapper = createIKRCompatibleEnterGate(gateFactory, gate);
        Offer memory first = makeEnterGateBuyOffer(wrapper, true);
        take(first);
        Offer memory second = makeBuyOffer(30 days, 1e18, MAX_TICK);
        second.market.enterGate = wrapper;
        midnight.supplyCollateral(second.market, 0, 0.5e18, taker);
        midnight.supplyCollateral(second.market, 1, 0.5e18, taker);
        take(second);
        assertEq(adapter.marketIdsLength(), 2);
        assertEq(realVault.allocation(adapter.adapterId()), 2e18);
        assertEq(realVault.allocation(keccak256(familyIdData(first.market))), 2e18);
    }

    function testEnterGateUnregisteredGate(bool adapterIsMaker, bool wrap) public {
        (, IWhitelistEnterSubGate gate) = setUpEnterGateRealVault(true);
        address marketGate = wrap ? address(new IKRCompatibleEnterGate(address(gate), true)) : address(gate);
        Offer memory offer = makeEnterGateBuyOffer(marketGate, adapterIsMaker);
        gate.setIsWhitelisted(true, address(adapter), true);
        gate.setIsWhitelisted(false, taker, true);
        gate.setIsWhitelisted(false, makeAddr("externalSeller"), true);

        if (wrap) vm.expectRevert(IMidnightAdapterBase.IncorrectEnterGate.selector);
        else vm.expectRevert(bytes(""));
        takeEnterGateOffer(offer, adapterIsMaker);

        assertEq(adapter.marketData(_marketId(offer.market)).netCredit, 0);
        assertEq(loanToken.balanceOf(address(realVault)), 10e18);
    }

    function testEnterGateDifferentFactory(bool adapterIsMaker) public {
        (, IWhitelistEnterSubGate gate) = setUpEnterGateRealVault(true);
        IKRCompatibleEnterGateFactory otherFactory = new IKRCompatibleEnterGateFactory();
        address wrapper = createIKRCompatibleEnterGate(otherFactory, gate);
        Offer memory offer = makeEnterGateBuyOffer(wrapper, adapterIsMaker);

        vm.expectRevert(IMidnightAdapterBase.IncorrectEnterGate.selector);
        takeEnterGateOffer(offer, adapterIsMaker);
    }

    function testEnterGateDifferentAdapterFactory(bool adapterIsMaker) public {
        (IKRCompatibleEnterGateFactory gateFactory, IWhitelistEnterSubGate gate) = setUpEnterGateRealVault(true);
        address wrapper = createIKRCompatibleEnterGate(gateFactory, gate);
        MidnightAdapterFactory otherFactory = new MidnightAdapterFactory(address(midnight));
        address otherEnterGateFactory = address(new IKRCompatibleEnterGateFactory());
        adapter = IMidnightAdapter(
            otherFactory.createMidnightAdapter(address(realVault), allDurations, otherEnterGateFactory, bytes32(0))
        );
        setUpMaxTtm(type(uint32).max);
        setUpMaxMarkets(adapter, adapter.MAX_MAX_MARKETS());
        submitAndCall(realVault, abi.encodeCall(IVaultV2.addAdapter, (address(adapter))));
        submitAndCall(realVault, abi.encodeCall(IVaultV2.setIsAllocator, (address(adapter), true)));
        addSubRatifier(adapter, address(priceRatifier));
        bytes memory idData = abi.encode("this", address(adapter));
        submitAndCall(realVault, abi.encodeCall(IVaultV2.increaseAbsoluteCap, (idData, type(uint128).max)));
        submitAndCall(realVault, abi.encodeCall(IVaultV2.increaseRelativeCap, (idData, 1e18)));
        storedOffer.maker = address(adapter);
        storedOffer.ratifier = address(adapter);
        storedOffer.callback = address(adapter);
        Offer memory offer = makeEnterGateBuyOffer(wrapper, adapterIsMaker);
        gate.setIsWhitelisted(true, address(adapter), true);
        assertTrue(gateFactory.isCreated(wrapper));
        assertFalse(IKRCompatibleEnterGateFactory(adapter.enterGateFactory()).isCreated(wrapper));
        vm.prank(address(midnight));
        assertTrue(IKRCompatibleEnterGate(wrapper).canIncreaseCredit(address(adapter)));

        vm.expectRevert(IMidnightAdapterBase.IncorrectEnterGate.selector);
        takeEnterGateOffer(offer, adapterIsMaker);
    }

    /// forge-config: default.isolate = false
    function testEnterGateUnadmitsWithoutRequeryingGateFactory() public {
        (IKRCompatibleEnterGateFactory gateFactory, IWhitelistEnterSubGate gate) = setUpEnterGateRealVault(true);
        address wrapper = createIKRCompatibleEnterGate(gateFactory, gate);
        Offer memory boughtOffer = makeEnterGateBuyOffer(wrapper, true);
        take(boughtOffer);
        address buyer = makeForceDeallocateBuyer(adapter);
        realVault.transfer(buyer, 1);
        // The gate factory answers true once, then false. The adapter unadmits the gate anyway.
        bytes[] memory answers = new bytes[](2);
        answers[0] = abi.encode(true);
        answers[1] = abi.encode(false);
        vm.mockCalls(address(gateFactory), abi.encodeCall(gateFactory.isCreated, (wrapper)), answers);

        vm.expectCall(address(gateFactory), abi.encodeCall(gateFactory.isCreated, (wrapper)), 1);
        vm.expectCall(wrapper, abi.encodeCall(IKRCompatibleEnterGate.admit, (buyer, address(factory))), 1);
        vm.expectCall(wrapper, abi.encodeCall(IKRCompatibleEnterGate.unadmit, ()), 1);
        realVault.forceDeallocate(address(adapter), abi.encode(boughtOffer.market, buyer), 0.5e18, address(this));

        assertFalse(IKRCompatibleEnterGate(wrapper).canIncreaseCredit(buyer));
        assertFalse(adapter.admitting());
        assertEq(midnight.credit(_marketId(boughtOffer.market), buyer), 0.5e18);
    }

    /// forge-config: default.isolate = false
    function testEnterGateSameVaultOtherAdapterCannotExitWithoutCredit(bool adapterIsMaker) public {
        (IKRCompatibleEnterGateFactory gateFactory, IWhitelistEnterSubGate gate) = setUpEnterGateRealVault(true);
        address otherAdapter =
            factory.createMidnightAdapter(address(realVault), allDurations, address(gateFactory), bytes32(uint256(1)));
        address wrapper = createIKRCompatibleEnterGate(gateFactory, gate);
        Offer memory offer = makeEnterGateBuyOffer(wrapper, adapterIsMaker);

        takeEnterGateOffer(offer, adapterIsMaker);

        assertEq(adapter.marketData(_marketId(offer.market)).netCredit, 1e18);
        submitAndCall(realVault, abi.encodeCall(IVaultV2.addAdapter, (otherAdapter)));
        address buyer = makeForceDeallocateBuyer(IMidnightAdapter(otherAdapter));
        realVault.transfer(buyer, 1);
        vm.expectRevert(IMidnight.MakerCreditOrDebtIncreased.selector);
        realVault.forceDeallocate(otherAdapter, abi.encode(offer.market, buyer), 0.5e18, address(this));
        assertFalse(IKRCompatibleEnterGate(wrapper).canIncreaseCredit(buyer));
        assertEq(midnight.credit(_marketId(offer.market), otherAdapter), 0);
    }

    function testEnterGateCreditInOtherMarketCannotExit() public {
        (IKRCompatibleEnterGateFactory gateFactory, IWhitelistEnterSubGate gate) = setUpEnterGateRealVault(true);
        address wrapper = createIKRCompatibleEnterGate(gateFactory, gate);
        Offer memory boughtOffer = makeEnterGateBuyOffer(wrapper, true);
        take(boughtOffer);

        Market memory otherMarket = makeBuyOffer(30 days, 1e18, MAX_TICK).market;
        otherMarket.enterGate = wrapper;
        address buyer = makeForceDeallocateBuyer(adapter);
        realVault.transfer(buyer, 1);
        assertEq(midnight.credit(_marketId(boughtOffer.market), address(adapter)), 1e18);
        assertEq(midnight.credit(_marketId(otherMarket), address(adapter)), 0);

        midnight.touchMarket(otherMarket);
        vm.expectRevert(IMidnight.MakerCreditOrDebtIncreased.selector);
        realVault.forceDeallocate(address(adapter), abi.encode(otherMarket, buyer), 0.5e18, address(this));
        assertFalse(IKRCompatibleEnterGate(wrapper).canIncreaseCredit(buyer));
    }

    /// forge-config: default.isolate = false
    function testEnterGateZeroForceDeallocateInMarketWithoutCredit() public {
        (IKRCompatibleEnterGateFactory gateFactory, IWhitelistEnterSubGate gate) = setUpEnterGateRealVault(true);
        address wrapper = createIKRCompatibleEnterGate(gateFactory, gate);
        Offer memory boughtOffer = makeEnterGateBuyOffer(wrapper, true);
        take(boughtOffer);

        Market memory otherMarket = makeBuyOffer(30 days, 1e18, MAX_TICK).market;
        otherMarket.enterGate = wrapper;
        address buyer = makeForceDeallocateBuyer(adapter);
        realVault.transfer(buyer, 1);

        midnight.touchMarket(otherMarket);
        realVault.forceDeallocate(address(adapter), abi.encode(otherMarket, buyer), 0, address(this));

        assertFalse(IKRCompatibleEnterGate(wrapper).canIncreaseCredit(buyer));
        assertEq(midnight.credit(_marketId(otherMarket), buyer), 0);
        assertEq(midnight.credit(_marketId(otherMarket), address(adapter)), 0);
        assertEq(midnight.debt(_marketId(otherMarket), address(adapter)), 0);
        assertEq(adapter.marketIdsLength(), 1);
        assertEq(realVault.allocation(adapter.adapterId()), 1e18);
    }

    /// forge-config: default.isolate = false
    function testEnterGateZeroForceDeallocateNonFactoryGate() public {
        (IKRCompatibleEnterGateFactory gateFactory, IWhitelistEnterSubGate gate) = setUpEnterGateRealVault(true);
        address wrapper = createIKRCompatibleEnterGate(gateFactory, gate);
        take(makeEnterGateBuyOffer(wrapper, true));

        Market memory otherMarket = makeBuyOffer(30 days, 1e18, MAX_TICK).market;
        otherMarket.enterGate = wrapper;
        address buyer = makeForceDeallocateBuyer(adapter);
        realVault.transfer(buyer, 1);
        midnight.touchMarket(otherMarket);

        vm.mockCall(address(gateFactory), abi.encodeCall(gateFactory.isCreated, (wrapper)), abi.encode(false));
        vm.expectCall(wrapper, abi.encodeCall(IKRCompatibleEnterGate.unadmit, ()), 0);
        realVault.forceDeallocate(address(adapter), abi.encode(otherMarket, buyer), 0, address(this));
    }

    /// forge-config: default.isolate = false
    function testEnterGateAttackerGateCannotExit() public {
        (IKRCompatibleEnterGateFactory gateFactory, IWhitelistEnterSubGate gate) = setUpEnterGateRealVault(true);
        address wrapper = createIKRCompatibleEnterGate(gateFactory, gate);
        Offer memory boughtOffer = makeEnterGateBuyOffer(wrapper, true);
        take(boughtOffer);

        address attacker = makeAddr("attacker");
        address attackerSubGate = deployCode(
            "WhitelistEnterSubGate.sol:WhitelistEnterSubGate:default", abi.encode(attacker, attacker, false, true)
        );
        address attackerGate = gateFactory.createIKRCompatibleEnterGate(attackerSubGate, true, bytes32(0));
        vm.prank(attacker);
        IKRCompatibleEnterGate(attackerGate).addAdmitterFactory(address(factory));
        Market memory attackerMarket = makeBuyOffer(7 days, 1e18, MAX_TICK).market;
        attackerMarket.enterGate = attackerGate;
        increaseFamilyCap(realVault, attackerMarket);
        address buyer = makeForceDeallocateBuyer(adapter);
        realVault.transfer(buyer, 1);
        bytes memory data = abi.encode(attackerMarket, buyer);
        midnight.touchMarket(attackerMarket);
        assertTrue(IKRCompatibleEnterGate(attackerGate).canIncreaseDebt(address(adapter)));

        vm.expectRevert(IMidnight.MakerCreditOrDebtIncreased.selector);
        realVault.forceDeallocate(address(adapter), data, 0.5e18, address(this));

        vm.expectRevert(ErrorsLib.ZeroAllocation.selector);
        realVault.forceDeallocate(address(adapter), data, 0, address(this));

        assertEq(midnight.debt(_marketId(attackerMarket), address(adapter)), 0);
        assertEq(midnight.credit(_marketId(attackerMarket), buyer), 0);
        assertEq(adapter.marketData(_marketId(boughtOffer.market)).netCredit, 1e18);
    }

    /// forge-config: default.isolate = false
    function testEnterGateRealVaultWithHookedAssetCannotBuyBeforeAdmission() public {
        (IKRCompatibleEnterGateFactory gateFactory, IWhitelistEnterSubGate gate) = setUpEnterGateRealVault(true);
        address wrapper = createIKRCompatibleEnterGate(gateFactory, gate);
        Offer memory boughtOffer = makeEnterGateBuyOffer(wrapper, true);
        take(boughtOffer);

        // The attacker's vault is a real VaultV2 whose asset is a token with a transferFrom hook. Its adapter comes from the registered factory.
        HookedToken hookedToken = new HookedToken(address(midnight), address(loanToken));
        IVaultV2Factory vaultFactory = IVaultV2Factory(deployCode("out/VaultV2Factory.sol/VaultV2Factory.json"));
        IVaultV2 hookedVault = IVaultV2(vaultFactory.createVaultV2(owner, address(hookedToken), bytes32(0)));
        assertTrue(vaultFactory.isVaultV2(address(hookedVault)));
        vm.prank(owner);
        hookedVault.setCurator(curator);
        IMidnightAdapter hookedAdapter = IMidnightAdapter(
            factory.createMidnightAdapter(address(hookedVault), allDurations, address(gateFactory), bytes32(0))
        );
        vm.prank(curator);
        hookedAdapter.submit(abi.encodeCall(IMidnightAdapterBase.increaseMaxTtm, (type(uint32).max)));
        hookedAdapter.increaseMaxTtm(type(uint32).max);
        setUpMaxMarkets(hookedAdapter, hookedAdapter.MAX_MAX_MARKETS());
        submitAndCall(hookedVault, abi.encodeCall(IVaultV2.addAdapter, (address(hookedAdapter))));
        submitAndCall(hookedVault, abi.encodeCall(IVaultV2.setIsAllocator, (address(hookedAdapter), true)));
        submitAndCall(hookedVault, abi.encodeCall(IVaultV2.setIsAllocator, (signerAllocator, true)));
        Market memory gatedMarket = makeBuyOffer(12 hours, 1e18, MAX_TICK).market;
        gatedMarket.loanToken = address(hookedToken);
        gatedMarket.enterGate = wrapper;
        bytes[] memory idDatas = new bytes[](4);
        idDatas[0] = abi.encode("this", address(hookedAdapter));
        idDatas[1] = abi.encode("collateralToken", storedCollaterals[0].token);
        idDatas[2] = abi.encode("collateralToken", storedCollaterals[1].token);
        idDatas[3] = familyIdData(gatedMarket);
        for (uint256 i = 0; i < idDatas.length; i++) {
            submitAndCall(hookedVault, abi.encodeCall(IVaultV2.increaseAbsoluteCap, (idDatas[i], type(uint128).max)));
            submitAndCall(hookedVault, abi.encodeCall(IVaultV2.increaseRelativeCap, (idDatas[i], 1e18)));
        }
        deal(address(hookedToken), address(this), 10e18);
        SafeERC20Lib.safeApprove(address(hookedToken), address(hookedVault), type(uint256).max);
        hookedVault.deposit(9e18, address(this));

        // The attack needs the adapter to manage to get whitelisted: only then can it hold credit in the gated market, and only force deallocations of held markets reach the funding transfer.
        gate.setIsWhitelisted(true, address(hookedAdapter), true);
        Offer memory gatedSellOffer = makeExternalOffer(gatedMarket, false, 1e18, MAX_TICK);
        vm.prank(signerAllocator);
        hookedAdapter.take(gatedSellOffer, "", gatedSellOffer.maxUnits, abi.encode(address(0), address(0), hex""));
        uint256 heldCredit = midnight.credit(_marketId(gatedMarket), address(hookedAdapter));
        assertGt(heldCredit, 0);
        address buyer = makeForceDeallocateBuyer(hookedAdapter);
        hookedVault.deposit(1e18, buyer);

        // Inside the hooked token's transferFrom, the attacker buys credit in the real market for buyer.
        Offer memory sellOffer = makeExternalOffer(boughtOffer.market, false, 0.5e18, MAX_TICK);
        gate.setIsWhitelisted(false, sellOffer.maker, true);
        deal(address(loanToken), address(hookedToken), 1e18);
        vm.prank(buyer);
        midnight.setIsAuthorized(address(hookedToken), true, buyer);
        hookedToken.setAttack(abi.encode(sellOffer, uint256(sellOffer.maxUnits), buyer));
        assertFalse(IKRCompatibleEnterGate(wrapper).canIncreaseCredit(buyer));

        // The funding transfer runs before admission. The vault's own checks pass.
        vm.expectCall(wrapper, abi.encodeCall(IKRCompatibleEnterGate.admit, (buyer, address(factory))), 1);
        hookedVault.forceDeallocate(address(hookedAdapter), abi.encode(gatedMarket, buyer), 0, address(this));

        assertTrue(hookedToken.attackAttempted());
        assertEq(hookedToken.attackRevert(), IMidnight.BuyerGatedFromIncreasingCredit.selector);
        assertEq(midnight.credit(_marketId(boughtOffer.market), buyer), 0);
        assertEq(midnight.credit(_marketId(gatedMarket), address(hookedAdapter)), heldCredit);
    }

    function testEnterGateFactoryDisabled(bool adapterIsMaker) public {
        setUpEnterGateRealVault(false);
        EnterGateMock gate = new EnterGateMock();
        gate.setCanIncreaseDebt(taker, true);
        gate.setCanIncreaseDebt(makeAddr("externalSeller"), true);
        gate.setCanIncreaseCredit(address(adapter), true);
        Offer memory offer = makeEnterGateBuyOffer(address(gate), adapterIsMaker);
        assertEq(adapter.enterGateFactory(), address(0));

        takeEnterGateOffer(offer, adapterIsMaker);

        assertEq(adapter.marketData(_marketId(offer.market)).netCredit, 1e18);
    }

    /// forge-config: default.isolate = false
    function testEnterGateDepositorDebtStillRestricted(bool adapterIsMaker) public {
        (IKRCompatibleEnterGateFactory gateFactory, IWhitelistEnterSubGate gate) = setUpEnterGateRealVault(true);
        address wrapper = createIKRCompatibleEnterGate(gateFactory, gate);
        Offer memory offer = makeEnterGateBuyOffer(wrapper, adapterIsMaker);
        takeEnterGateOffer(offer, adapterIsMaker);
        offer.group = bytes32("debt still restricted");
        address borrower = adapterIsMaker ? taker : offer.maker;
        realVault.transfer(borrower, 1);
        vm.prank(address(adapter));
        IKRCompatibleEnterGate(wrapper).admit(borrower, address(factory));
        gate.setIsWhitelisted(false, borrower, false);
        vm.prank(address(midnight));
        assertTrue(IKRCompatibleEnterGate(wrapper).canIncreaseCredit(borrower));

        vm.expectRevert(IMidnight.SellerGatedFromIncreasingDebt.selector);
        takeEnterGateOffer(offer, adapterIsMaker);
    }

    /// forge-config: default.isolate = false
    function testEnterGateForceDeallocateAdmitsShareholders(bool hasShares) public {
        (IKRCompatibleEnterGateFactory gateFactory, IWhitelistEnterSubGate gate) = setUpEnterGateRealVault(true);
        address wrapper = createIKRCompatibleEnterGate(gateFactory, gate);
        Offer memory boughtOffer = makeEnterGateBuyOffer(wrapper, true);
        take(boughtOffer);
        gate.setIsWhitelisted(true, address(adapter), false);
        address buyer = makeForceDeallocateBuyer(adapter);
        if (hasShares) realVault.transfer(buyer, 1);
        assertFalse(IKRCompatibleEnterGate(wrapper).canIncreaseCredit(buyer));

        if (!hasShares) vm.expectRevert(IMidnightAdapterBase.TakerHasNoShares.selector);
        realVault.forceDeallocate(address(adapter), abi.encode(boughtOffer.market, buyer), 0.5e18, address(this));

        assertFalse(IKRCompatibleEnterGate(wrapper).canIncreaseCredit(address(this)));
        assertFalse(IKRCompatibleEnterGate(wrapper).canIncreaseCredit(buyer));
        assertEq(midnight.credit(_marketId(boughtOffer.market), buyer), hasShares ? 0.5e18 : 0);
    }

    function testEnterGateForceDeallocateWithoutAdmission() public {
        setUpEnterGateRealVault(false);
        EnterGateMock gate = new EnterGateMock();
        gate.setCanIncreaseCredit(address(adapter), true);
        gate.setCanIncreaseDebt(taker, true);
        Offer memory boughtOffer = makeEnterGateBuyOffer(address(gate), true);
        take(boughtOffer);
        address buyer = makeForceDeallocateBuyer(adapter);
        realVault.transfer(buyer, 1);
        gate.setCanIncreaseCredit(buyer, true);

        realVault.forceDeallocate(address(adapter), abi.encode(boughtOffer.market, buyer), 0.5e18, address(this));

        assertEq(midnight.credit(_marketId(boughtOffer.market), buyer), 0.5e18);
        assertEq(adapter.marketData(_marketId(boughtOffer.market)).netCredit, 0.5e18);
    }

    /// forge-config: default.isolate = false
    function testEnterGateShareholderExitBypassesRevertingSubGate() public {
        (IKRCompatibleEnterGateFactory gateFactory, IWhitelistEnterSubGate gate) = setUpEnterGateRealVault(true);
        address wrapper = createIKRCompatibleEnterGate(gateFactory, gate);
        Offer memory boughtOffer = makeEnterGateBuyOffer(wrapper, true);
        take(boughtOffer);
        address buyer = makeForceDeallocateBuyer(adapter);
        realVault.transfer(buyer, 1);
        vm.mockCallRevert(
            address(gate), abi.encodeCall(IEnterSubGate.creditIncreaseAllowed, (buyer)), "subgate reverted"
        );

        realVault.forceDeallocate(address(adapter), abi.encode(boughtOffer.market, buyer), 0.5e18, address(this));
        assertEq(midnight.credit(_marketId(boughtOffer.market), buyer), 0.5e18);
        vm.expectRevert(bytes("subgate reverted"));
        IKRCompatibleEnterGate(wrapper).canIncreaseCredit(buyer);
    }

    /// forge-config: default.isolate = true
    function testEnterGateForceDeallocateRequiresRecipientShares() public {
        (IKRCompatibleEnterGateFactory gateFactory, IWhitelistEnterSubGate gate) = setUpEnterGateRealVault(true);
        address wrapper = createIKRCompatibleEnterGate(gateFactory, gate);
        Offer memory boughtOffer = makeEnterGateBuyOffer(wrapper, true);
        take(boughtOffer);
        address buyer = makeForceDeallocateBuyer(adapter);
        setUpReceiveSharesGate(buyer);
        bytes memory data = abi.encode(boughtOffer.market, buyer);
        assertTrue(realVault.canReceiveShares(buyer));
        assertEq(realVault.balanceOf(buyer), 0);
        assertGt(realVault.balanceOf(address(this)), 0);
        ERC20Mock otherVault = new ERC20Mock(18);
        deal(address(otherVault), buyer, 1);
        gate.setIsWhitelisted(true, buyer, true);

        // Even a buyer approved by the subgate needs shares of the parent vault.
        vm.expectRevert(IMidnightAdapterBase.TakerHasNoShares.selector);
        realVault.forceDeallocate(address(adapter), data, 1e18, address(this));
        assertEq(adapter.marketData(_marketId(boughtOffer.market)).netCredit, 1e18);

        realVault.transfer(buyer, 1);
        realVault.forceDeallocate(address(adapter), data, 1e18, address(this));

        assertEq(midnight.credit(_marketId(boughtOffer.market), buyer), 1e18);
        assertEq(adapter.marketData(_marketId(boughtOffer.market)).netCredit, 0);
    }

    /// forge-config: default.isolate = true
    function testEnterGateFullExitAfterVaultGateRevocation(bool fullyInvested) public {
        (IKRCompatibleEnterGateFactory gateFactory, IWhitelistEnterSubGate gate) = setUpEnterGateRealVault(true);
        address wrapper = createIKRCompatibleEnterGate(gateFactory, gate);
        Offer memory offer = makeEnterGateBuyOffer(wrapper, true);
        uint256 investedAssets = fullyInvested ? 10e18 : 1e18;
        offer.maxUnits = uint128(investedAssets);
        if (fullyInvested) {
            midnight.supplyCollateral(offer.market, 0, 4.5e18, taker);
            midnight.supplyCollateral(offer.market, 1, 4.5e18, taker);
        }
        take(offer);
        assertEq(loanToken.balanceOf(address(realVault)), 10e18 - investedAssets);
        IWhitelistReceiveSharesGate receiveSharesGate = setUpReceiveSharesGate(address(this));
        receiveSharesGate.setIsWhitelisted(address(this), false);
        submitAndCall(realVault, abi.encodeCall(IVaultV2.setIsAllocator, (address(adapter), false)));
        assertFalse(realVault.canReceiveShares(address(this)));
        assertFalse(gate.creditIncreaseAllowed(address(this)));
        assertFalse(IKRCompatibleEnterGate(wrapper).canIncreaseCredit(address(this)));
        assertEq(loanToken.balanceOf(address(this)), 0);

        uint256 penalty = realVault.forceDeallocatePenalty(address(adapter));
        uint256 forceAssets = fullyInvested ? uint256(10e18).mulDivDown(1e18, 1e18 + penalty) : investedAssets;
        address[] memory tokens = new address[](1);
        tokens[0] = address(loanToken);
        uint256[] memory assets = new uint256[](1);
        assets[0] = forceAssets;
        deal(address(loanToken), address(midnight), forceAssets);

        midnight.setIsAuthorized(address(adapter), true, address(this));
        midnight.flashLoan(tokens, assets, address(this), abi.encode(offer.market));

        assertEq(realVault.balanceOf(address(this)), 0, "all remaining shares redeemed");
        assertEq(midnight.credit(_marketId(offer.market), address(this)), forceAssets, "credit received in kind");
        assertEq(adapter.marketData(_marketId(offer.market)).netCredit, investedAssets - forceAssets);
        assertEq(realVault.allocation(adapter.adapterId()), investedAssets - forceAssets);
        assertEq(loanToken.balanceOf(address(midnight)), forceAssets, "flash loan repaid");
        assertEq(
            loanToken.balanceOf(address(this)),
            10e18 - forceAssets - forceAssets.mulDivUp(penalty, 1e18),
            "remaining assets after purchase and penalty"
        );
        assertFalse(IKRCompatibleEnterGate(wrapper).canIncreaseCredit(address(this)));
    }

    function forceDeallocateFromVault(
        IVaultV2 vault,
        IMidnightAdapter targetAdapter,
        Market memory market,
        address buyer,
        uint256 assets
    ) external {
        vault.forceDeallocate(address(targetAdapter), abi.encode(market, buyer), assets, address(this));
    }

    /// @dev Returns a buyer that lets this contract force deallocate to it from targetAdapter.
    function makeForceDeallocateBuyer(IMidnightAdapter targetAdapter) internal returns (address buyer) {
        buyer = makeAddr("buyer");
        authorizeForceDeallocateBuyer(buyer, targetAdapter);
    }

    function authorizeForceDeallocateBuyer(address buyer, IMidnightAdapter targetAdapter) internal {
        vm.startPrank(buyer);
        midnight.setIsAuthorized(address(targetAdapter), true, buyer);
        midnight.setIsAuthorized(address(this), true, buyer);
        vm.stopPrank();
        deal(address(loanToken), address(this), 2e18);
        SafeERC20Lib.safeApprove(address(loanToken), address(targetAdapter), type(uint256).max);
    }

    function onFlashLoan(address caller, address[] memory tokens, uint256[] memory assets, bytes memory data)
        external
        returns (bytes32)
    {
        assertEq(msg.sender, address(midnight));
        assertEq(caller, address(this));
        assertEq(tokens[0], address(loanToken));
        Market memory market = abi.decode(data, (Market));
        SafeERC20Lib.safeApprove(address(loanToken), address(midnight), type(uint256).max);
        SafeERC20Lib.safeApprove(address(loanToken), address(adapter), assets[0]);
        uint256 expectedPenaltyShares =
            realVault.previewWithdraw(assets[0].mulDivUp(realVault.forceDeallocatePenalty(address(adapter)), 1e18));
        uint256 penaltyShares =
            realVault.forceDeallocate(address(adapter), abi.encode(market, address(this)), assets[0], address(this));
        assertEq(penaltyShares, expectedPenaltyShares);
        assertFalse(IKRCompatibleEnterGate(market.enterGate).canIncreaseCredit(address(this)));
        realVault.redeem(realVault.balanceOf(address(this)), address(this), address(this));
        assertFalse(IKRCompatibleEnterGate(market.enterGate).canIncreaseCredit(address(this)));
        return CALLBACK_SUCCESS;
    }

    /* CALLBACKS */

    function testOnBuyNotMidnight(address caller) public {
        vm.assume(caller != address(midnight));
        vm.prank(caller);
        vm.expectRevert(IMidnightAdapterBase.NotMidnight.selector);
        adapter.onBuy(bytes32(0), storedOffer.market, 0, 0, 0, address(adapter), "");
    }

    function testOnBuyNotSelf(address buyer) public {
        vm.assume(buyer != address(adapter));
        vm.prank(address(midnight));
        vm.expectRevert(IMidnightAdapterBase.NotSelf.selector);
        adapter.onBuy(bytes32(0), storedOffer.market, 0, 0, 0, buyer, "");
    }

    function testOnBuyFundsFromCallbackDataAdapter() public {
        AdapterMock fundingAdapter = new AdapterMock(address(parentVault));
        uint256 vaultBalance = loanToken.balanceOf(address(parentVault));
        parentVault.allocate(address(fundingAdapter), hex"", vaultBalance);
        assertEq(loanToken.balanceOf(address(parentVault)), 0, "vault has no idle assets");

        Offer memory offer = makeBuyOffer(30 days, 1e18, MAX_TICK);
        offer.callbackData = abi.encode(address(fundingAdapter), address(0), bytes(""));
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        midnight.supplyCollateral(offer.market, 1, offer.maxUnits, taker);
        take(offer);

        uint128 netCredit = adapter.marketData(_marketId(offer.market)).netCredit;
        assertEq(netCredit, offer.maxUnits, "bought without idle assets");
        assertEq(loanToken.balanceOf(address(fundingAdapter)), vaultBalance - 1e18, "funding adapter funded the buy");
    }

    function testOnBuyFundsFromCallbackDataAdapterWithIdleAssets() public {
        AdapterMock fundingAdapter = new AdapterMock(address(parentVault));
        parentVault.allocate(address(fundingAdapter), hex"", 2e18);
        assertGt(loanToken.balanceOf(address(parentVault)), 1e18, "vault has idle assets");

        Offer memory offer = makeBuyOffer(30 days, 1e18, MAX_TICK);
        offer.callbackData = abi.encode(address(fundingAdapter), address(0), bytes(""));
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        midnight.supplyCollateral(offer.market, 1, offer.maxUnits, taker);
        take(offer);

        assertEq(fundingAdapter.recordedDeallocateAssets(), 1e18, "full paidAssets deallocated");
        assertEq(loanToken.balanceOf(address(fundingAdapter)), 1e18, "funding adapter funded the buy");
        assertGt(loanToken.balanceOf(address(parentVault)), 1e18, "vault idle assets remain");
    }

    function testTakeFundsFromCallbackDataAdapter() public {
        AdapterMock fundingAdapter = new AdapterMock(address(parentVault));
        uint256 vaultBalance = loanToken.balanceOf(address(parentVault));
        parentVault.allocate(address(fundingAdapter), hex"", vaultBalance);
        assertEq(loanToken.balanceOf(address(parentVault)), 0, "vault has no idle assets");

        Market memory market = makeBuyOffer(30 days, 1e18, MAX_TICK).market;
        Offer memory offer = makeExternalOffer(market, false, 1e18, MAX_TICK);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.Take(signerAllocator);
        vm.prank(signerAllocator);
        adapter.take(offer, "", offer.maxUnits, abi.encode(address(fundingAdapter), address(0), bytes("")));

        assertEq(adapter.marketData(_marketId(market)).netCredit, offer.maxUnits, "bought without idle assets");
        assertEq(loanToken.balanceOf(address(fundingAdapter)), vaultBalance - 1e18, "funding adapter funded the buy");
    }

    function testTakeWithoutFundingRouteReverts() public {
        parentVault.allocate(address(extraAssetsAdapter), hex"", loanToken.balanceOf(address(parentVault)));

        Market memory market = makeBuyOffer(30 days, 1e18, MAX_TICK).market;
        Offer memory offer = makeExternalOffer(market, false, 1e18, MAX_TICK);
        vm.prank(signerAllocator);
        vm.expectRevert(
            loanTokenType == 1 ? ErrorsLib.TransferReturnedFalse.selector : ErrorsLib.TransferReverted.selector
        );
        adapter.take(offer, "", offer.maxUnits, abi.encode(address(0), address(0), bytes("")));
    }

    function testOnBuyEmptyCallbackDataReverts() public {
        Offer memory offer = makeBuyOffer(30 days, 1e18, MAX_TICK);
        offer.callbackData = bytes("");
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        midnight.supplyCollateral(offer.market, 1, offer.maxUnits, taker);

        vm.expectRevert();
        take(offer);
    }

    function testOnBuyUsesIdleWhenAddressZero() public {
        AdapterMock fundingAdapter = new AdapterMock(address(parentVault));
        parentVault.allocate(address(fundingAdapter), hex"", 2e18);
        uint256 idleBalanceBefore = loanToken.balanceOf(address(parentVault));

        Offer memory offer = makeBuyOffer(30 days, 1e18, MAX_TICK);
        offer.callbackData = abi.encode(address(0), address(0), bytes(""));
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        midnight.supplyCollateral(offer.market, 1, offer.maxUnits, taker);
        take(offer);

        assertEq(idleBalanceBefore - loanToken.balanceOf(address(parentVault)), 1e18, "idle funded paidAssets");
        assertEq(fundingAdapter.recordedDeallocateAssets(), 0, "no adapter deallocation");
    }

    function testOnBuyWithoutFundingRouteReverts() public {
        parentVault.allocate(address(extraAssetsAdapter), hex"", loanToken.balanceOf(address(parentVault)));

        Offer memory offer = makeBuyOffer(30 days, 1e18, MAX_TICK);
        offer.callbackData = abi.encode(address(0), address(0), bytes(""));
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        midnight.supplyCollateral(offer.market, 1, offer.maxUnits, taker);
        vm.expectRevert(
            loanTokenType == 1 ? ErrorsLib.TransferReturnedFalse.selector : ErrorsLib.TransferReverted.selector
        );
        take(offer);
    }

    /// forge-config: default.isolate = true
    function testTakeSameMarketSelfFundedReverts() public {
        Market memory market = freshPosition(MAX_TICK).market;
        vm.prank(taker);
        midnight.repay(market, 8e18, taker, address(0), "");

        Offer memory offer = makeExternalOffer(market, false, 1e18, MAX_TICK);
        vm.prank(signerAllocator);
        vm.expectRevert(IMidnightAdapterBase.SameMarketFunding.selector);
        adapter.take(offer, "", offer.maxUnits, abi.encode(address(adapter), address(0), abi.encode(market)));
    }

    /// forge-config: default.isolate = true
    function testOnBuySameMarketSelfFundedReverts() public {
        Offer memory initial = freshPosition(MAX_TICK);
        vm.prank(taker);
        midnight.repay(initial.market, 8e18, taker, address(0), "");

        Offer memory offer = makeBuyOffer(7 days, 1e18, MAX_TICK);
        offer.group = bytes32("same market purchase");
        offer.callbackData = abi.encode(address(adapter), address(0), abi.encode(initial.market));
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        vm.expectRevert(IMidnightAdapterBase.SameMarketFunding.selector);
        directTake(offer);
    }

    function disableMarketCaps(Market memory market) internal {
        bytes32[] memory marketIds = adapter.ids(market);
        for (uint256 i; i < marketIds.length; i++) {
            parentVault.setAbsoluteCap(marketIds[i], type(uint128).max);
            parentVault.setRelativeCap(marketIds[i], 1e18);
        }
    }

    function testBuyerAssetsBoundIdle(uint256 idle) public {
        idle = bound(idle, MIN_TEST_ASSETS, MAX_TEST_ASSETS - 1);
        deal(address(loanToken), address(parentVault), idle);

        Offer memory offer = makeBuyOffer(30 days, idle + 1, MAX_TICK);
        disableMarketCaps(offer.market);
        offer.callbackData = abi.encode(address(0), address(boundV1), bytes(""));
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        midnight.supplyCollateral(offer.market, 1, offer.maxUnits, taker);
        bytes32 marketId = _marketId(offer.market);
        assertEq(adapter.buyerAssetsBound(marketId, offer.market, address(adapter), offer.callbackData), idle, "bound");

        vm.expectRevert(
            loanTokenType == 1 ? ErrorsLib.TransferReturnedFalse.selector : ErrorsLib.TransferReverted.selector
        );
        take(offer);

        offer.maxUnits = uint128(idle);
        take(offer);
        assertEq(adapter.marketData(marketId).netCredit, idle, "bought the bound");
    }

    function testBuyerAssetsBoundSelfFunded(uint256 repaid) public {
        Offer memory initial = freshPosition(MAX_TICK);
        uint256 credit = initial.maxUnits;
        // Another lender, so that the withdrawable liquidity can exceed the adapter's credit.
        Offer memory otherBuy = makeExternalOffer(initial.market, true, credit, MAX_TICK);
        midnight.supplyCollateral(initial.market, 0, credit, taker);
        vm.prank(taker);
        midnight.take(otherBuy, "", otherBuy.maxUnits, taker, taker, address(0), "");
        repaid = bound(repaid, 1, 2 * credit);
        vm.prank(taker);
        midnight.repay(initial.market, repaid, taker, address(0), "");

        bytes memory callbackData = abi.encode(address(adapter), address(boundV1), abi.encode(initial.market));
        uint256 expectedBound = MathLib.min(repaid, credit);
        Offer memory next = fundedDurationOffer(6 days, expectedBound + 1);
        next.callbackData = callbackData;
        assertEq(
            adapter.buyerAssetsBound(_marketId(next.market), next.market, address(adapter), callbackData),
            expectedBound,
            "bound"
        );

        vm.expectRevert(stdError.arithmeticError);
        take(next);

        next.maxUnits = uint128(expectedBound);
        take(next);
        assertEq(adapter.marketData(_marketId(next.market)).netCredit, expectedBound, "bought the bound");
        assertEq(adapter.marketData(_marketId(initial.market)).netCredit, credit - expectedBound, "funding market");
    }

    function testBuyerAssetsBoundSelfFundedBalance(uint256 balance) public {
        Offer memory initial = freshPosition(MAX_TICK);
        uint256 credit = initial.maxUnits;
        vm.prank(taker);
        midnight.repay(initial.market, credit, taker, address(0), "");

        balance = bound(balance, 1, credit - 1);
        deal(address(loanToken), address(midnight), balance);

        bytes memory callbackData = abi.encode(address(adapter), address(boundV1), abi.encode(initial.market));
        Offer memory next = fundedDurationOffer(6 days, balance + 1);
        next.callbackData = callbackData;
        assertEq(
            adapter.buyerAssetsBound(_marketId(next.market), next.market, address(adapter), callbackData),
            balance,
            "bound"
        );

        vm.expectRevert();
        take(next);

        next.maxUnits = uint128(balance);
        take(next);
        assertEq(adapter.marketData(_marketId(next.market)).netCredit, balance, "bought the bound");
        assertEq(loanToken.balanceOf(address(midnight)), 0, "midnight balance drained");
    }

    function testBuyerAssetsBoundSameMarket() public {
        Offer memory initial = freshPosition(MAX_TICK);
        bytes32 marketId = _marketId(initial.market);
        vm.prank(taker);
        midnight.repay(initial.market, initial.maxUnits, taker, address(0), "");

        bytes memory callbackData = abi.encode(address(adapter), address(boundV1), abi.encode(initial.market));
        assertEq(adapter.buyerAssetsBound(marketId, initial.market, address(adapter), callbackData), 0, "same market");
        assertEq(
            adapter.buyerAssetsBound(bytes32(0), initial.market, address(adapter), callbackData),
            initial.maxUnits,
            "other market"
        );

        Offer memory next = makeBuyOffer(7 days, 1e18, MAX_TICK);
        next.group = bytes32("same market");
        next.callbackData = callbackData;
        midnight.supplyCollateral(next.market, 0, next.maxUnits, taker);
        vm.expectRevert(IMidnightAdapterBase.SameMarketFunding.selector);
        take(next);
    }

    function testBuyerAssetsBoundVaultV1(uint256 allocated) public {
        allocated = bound(allocated, MIN_TEST_ASSETS, MAX_TEST_ASSETS - 1);
        ERC4626Mock morphoVaultV1 = new ERC4626Mock(address(loanToken));
        address fundingAdapter =
            vaultV1AdapterFactory.createMorphoVaultV1Adapter(address(parentVault), address(morphoVaultV1));
        deal(address(loanToken), address(parentVault), allocated);
        parentVault.allocate(fundingAdapter, hex"", allocated);

        Offer memory offer = makeBuyOffer(30 days, allocated + 1, MAX_TICK);
        disableMarketCaps(offer.market);
        offer.callbackData = abi.encode(fundingAdapter, address(boundV1), hex"");
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        midnight.supplyCollateral(offer.market, 1, offer.maxUnits, taker);
        bytes32 marketId = _marketId(offer.market);
        assertEq(
            adapter.buyerAssetsBound(marketId, offer.market, address(adapter), offer.callbackData), allocated, "bound"
        );

        vm.expectRevert(
            abi.encodeWithSelector(
                ERC4626.ERC4626ExceededMaxWithdraw.selector, fundingAdapter, allocated + 1, allocated
            )
        );
        take(offer);

        offer.maxUnits = uint128(allocated);
        take(offer);
        assertEq(adapter.marketData(marketId).netCredit, allocated, "bought the bound");
        assertEq(morphoVaultV1.maxWithdraw(fundingAdapter), 0, "funding adapter");
    }

    function testBuyerAssetsBoundVaultV1DifferentFactory() public {
        disableMarketCaps(storedOffer.market);
        ERC4626Mock morphoVaultV1 = new ERC4626Mock(address(loanToken));
        address fundingAdapter =
            vaultV1AdapterFactory.createMorphoVaultV1Adapter(address(parentVault), address(morphoVaultV1));
        address otherVaultV1Factory = deployCode("MorphoVaultV1AdapterFactory.sol:MorphoVaultV1AdapterFactory");
        address otherFactoryBound = deployCode(
            "MidnightAdapterBoundV1.sol:MidnightAdapterBoundV1",
            abi.encode(boundV1.morphoMarketV1AdapterV2Factory(), otherVaultV1Factory)
        );
        bytes memory callbackData = abi.encode(fundingAdapter, otherFactoryBound, hex"");
        assertEq(
            adapter.buyerAssetsBound(bytes32(0), storedOffer.market, address(adapter), callbackData), type(uint128).max
        );
    }

    function testBuyerAssetsBoundZeroBoundContract(address fundingAdapter, bytes memory fundingData) public view {
        bytes memory callbackData = abi.encode(fundingAdapter, address(0), fundingData);
        assertEq(
            adapter.buyerAssetsBound(bytes32(0), storedOffer.market, address(adapter), callbackData), type(uint256).max
        );
    }

    function testBuyerAssetsBoundUnrecognizedAdapter(address fundingAdapter, bytes memory fundingData) public {
        vm.assume(fundingAdapter != address(0) && fundingAdapter != address(adapter));
        disableMarketCaps(storedOffer.market);
        bytes memory callbackData = abi.encode(fundingAdapter, address(boundV1), fundingData);
        assertEq(
            adapter.buyerAssetsBound(bytes32(0), storedOffer.market, address(adapter), callbackData), type(uint128).max
        );
    }

    function makeRealVaultBuyOffer(uint256 duration, uint256 assets) internal view returns (Offer memory offer) {
        offer = makeBuyOffer(duration, assets, MAX_TICK);
        offer.maker = address(adapter);
        offer.callback = address(adapter);
        offer.ratifier = address(adapter);
        offer.callbackData = abi.encode(address(0), address(boundV1), bytes(""));
    }

    function testBuyerAssetsBoundAbsoluteCap(uint256 existing, uint256 headroom, uint256 idIndex) public {
        setUpRealVault();
        existing = bound(existing, MIN_TEST_ASSETS, 4e18);
        headroom = bound(headroom, 1, 4e18);
        idIndex = bound(idIndex, 0, 3);

        // Pre-allocate existing amount into the market.
        Offer memory initial = makeRealVaultBuyOffer(30 days, existing);
        midnight.supplyCollateral(initial.market, 0, existing, taker);
        midnight.supplyCollateral(initial.market, 1, existing, taker);
        take(initial);

        bytes[] memory idDatas = new bytes[](4);
        idDatas[0] = abi.encode("this", address(adapter));
        idDatas[1] = familyIdData(initial.market);
        idDatas[2] = abi.encode("collateralToken", storedCollaterals[0].token);
        idDatas[3] = abi.encode("collateralToken", storedCollaterals[1].token);

        vm.prank(curator);
        realVault.decreaseAbsoluteCap(idDatas[idIndex], existing + headroom);

        Offer memory next = makeRealVaultBuyOffer(30 days, headroom + 1);
        next.group = bytes32("abs cap");
        midnight.supplyCollateral(next.market, 0, next.maxUnits, taker);
        midnight.supplyCollateral(next.market, 1, next.maxUnits, taker);
        bytes32 marketId = _marketId(next.market);
        assertEq(
            adapter.buyerAssetsBound(marketId, next.market, address(adapter), next.callbackData),
            headroom,
            "abs cap headroom"
        );

        vm.expectRevert(ErrorsLib.AbsoluteCapExceeded.selector);
        take(next);

        next.maxUnits = uint128(headroom);
        take(next);
        assertEq(adapter.marketData(marketId).netCredit, existing + headroom, "bought the bound");

        // Lowering cap below allocation gives zero bound.
        vm.prank(curator);
        realVault.decreaseAbsoluteCap(idDatas[idIndex], existing);
        assertEq(adapter.buyerAssetsBound(marketId, next.market, address(adapter), next.callbackData), 0, "over cap");

        // Zero absolute cap gives zero bound.
        vm.prank(curator);
        realVault.decreaseAbsoluteCap(idDatas[idIndex], 0);
        assertEq(adapter.buyerAssetsBound(marketId, next.market, address(adapter), next.callbackData), 0, "zero cap");
        next.group = bytes32("zero cap");
        next.maxUnits = 1;
        vm.expectRevert(ErrorsLib.ZeroAbsoluteCap.selector);
        take(next);
    }

    function testBuyerAssetsBoundRelativeCap(uint256 relCap) public {
        setUpRealVault();
        relCap = bound(relCap, 0.01e18, 0.9e18);
        bytes memory adapterIdData = abi.encode("this", address(adapter));
        vm.prank(curator);
        realVault.decreaseRelativeCap(adapterIdData, relCap);

        uint256 totalAssets = realVault.totalAssets();
        uint256 expectedBound = totalAssets.mulDivDown(relCap, 1e18);

        Offer memory offer = makeRealVaultBuyOffer(30 days, expectedBound + 1);
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        midnight.supplyCollateral(offer.market, 1, offer.maxUnits, taker);
        bytes32 marketId = _marketId(offer.market);
        assertEq(
            adapter.buyerAssetsBound(marketId, offer.market, address(adapter), offer.callbackData),
            expectedBound,
            "rel cap headroom"
        );

        vm.expectRevert(ErrorsLib.RelativeCapExceeded.selector);
        take(offer);

        offer.maxUnits = uint128(expectedBound);
        take(offer);
        assertEq(adapter.marketData(marketId).netCredit, expectedBound, "bought the bound");
    }

    function testBuyerAssetsBoundRelativeCapUsesFirstTotalAssets() public {
        setUpRealVault();
        uint256 relCap = 0.5e18;
        bytes memory adapterIdData = abi.encode("this", address(adapter));
        vm.prank(curator);
        realVault.decreaseRelativeCap(adapterIdData, relCap);

        deal(address(loanToken), address(this), 10e18);
        this.checkRelativeCapUsesFirstTotalAssets(relCap);
    }

    function checkRelativeCapUsesFirstTotalAssets(uint256 relCap) external {
        // Accrue interest to snapshot firstTotalAssets = 10e18, then deposit another 10e18 in the same tx.
        realVault.accrueInterest();
        uint256 snapshot = realVault.firstTotalAssets();
        assertEq(snapshot, 10e18, "snapshot");
        realVault.deposit(10e18, address(this));
        assertEq(realVault.totalAssets(), 20e18, "totalAssets increased");

        uint256 expectedBound = snapshot.mulDivDown(relCap, 1e18);
        Offer memory offer = makeRealVaultBuyOffer(30 days, expectedBound + 1);
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        midnight.supplyCollateral(offer.market, 1, offer.maxUnits, taker);
        bytes32 marketId = _marketId(offer.market);
        assertEq(
            adapter.buyerAssetsBound(marketId, offer.market, address(adapter), offer.callbackData),
            expectedBound,
            "uses firstTotalAssets"
        );

        bytes memory data = ratify([offer], signerAllocator);
        vm.prank(taker);
        vm.expectRevert(ErrorsLib.RelativeCapExceeded.selector);
        midnight.take(offer, data, offer.maxUnits, taker, taker, address(0), "");

        offer.maxUnits = uint128(expectedBound);
        data = ratify([offer], signerAllocator);
        vm.prank(taker);
        midnight.take(offer, data, offer.maxUnits, taker, taker, address(0), "");
        assertEq(adapter.marketData(marketId).netCredit, expectedBound, "bought the bound");
    }

    function testBuyerAssetsBoundDurationCaps(uint256 absCap, uint256 relCap) public {
        setUpRealVault();
        absCap = bound(absCap, 1e18, 8e18);
        relCap = bound(relCap, 0.1e18, 0.9e18);

        // Cap the 30 days duration (index 2) and set a tighter cap on 90 days (index 3) that should not affect 30 days.
        decreaseDurationAbsoluteCap(2, absCap);
        decreaseDurationCap(2, relCap);
        decreaseDurationAbsoluteCap(3, 1);

        uint256 expectedBound = MathLib.min(absCap, realVault.totalAssets().mulDivDown(relCap, 1e18));
        Offer memory offer = makeRealVaultBuyOffer(30 days, expectedBound + 1);
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        midnight.supplyCollateral(offer.market, 1, offer.maxUnits, taker);
        bytes32 marketId = _marketId(offer.market);
        assertEq(
            adapter.buyerAssetsBound(marketId, offer.market, address(adapter), offer.callbackData),
            expectedBound,
            "duration cap headroom"
        );

        vm.expectRevert(
            absCap <= realVault.totalAssets().mulDivDown(relCap, 1e18)
                ? IMidnightAdapterBase.DurationAbsoluteCapExceeded.selector
                : IMidnightAdapterBase.DurationRelativeCapExceeded.selector
        );
        take(offer);

        offer.maxUnits = uint128(expectedBound);
        take(offer);
        assertEq(adapter.marketData(marketId).netCredit, expectedBound, "bought the bound");

        // Zero duration absolute cap gives zero bound.
        decreaseDurationAbsoluteCap(2, 0);
        assertEq(
            adapter.buyerAssetsBound(marketId, offer.market, address(adapter), offer.callbackData),
            0,
            "zero duration cap"
        );
        offer.group = bytes32("zero dur cap");
        offer.maxUnits = 1;
        vm.expectRevert(IMidnightAdapterBase.DurationZeroAbsoluteCap.selector);
        take(offer);
    }

    function testBuyerAssetsBoundSelfFundedSharedCaps() public {
        Offer memory initial = freshPosition(MAX_TICK);
        uint256 credit = initial.maxUnits;
        vm.prank(taker);
        midnight.repay(initial.market, credit, taker, address(0), "");

        // Fill adapter, family, collateral, and 7-day duration caps to exactly `credit`.
        vm.startPrank(curator);
        realVault.decreaseAbsoluteCap(abi.encode("this", address(adapter)), credit);
        realVault.decreaseAbsoluteCap(familyIdData(initial.market), credit);
        realVault.decreaseAbsoluteCap(abi.encode("collateralToken", storedCollaterals[0].token), credit);
        realVault.decreaseAbsoluteCap(abi.encode("collateralToken", storedCollaterals[1].token), credit);
        realVault.decreaseAbsoluteCap(durationIdData(adapter, allDurations[0]), credit);
        realVault.decreaseAbsoluteCap(durationIdData(adapter, allDurations[1]), credit);
        // Set a tighter cap on 30 days (index 2), which fundingMarket (7 days) is not in.
        uint256 longerCap = credit / 2;
        realVault.decreaseAbsoluteCap(durationIdData(adapter, allDurations[2]), longerCap);
        vm.stopPrank();

        bytes memory callbackData = abi.encode(address(adapter), address(boundV1), abi.encode(initial.market));

        // Rolling to a shorter maturity (6 days): all shared ids and 1-day duration are freed, so full credit is available.
        Offer memory shorter = fundedDurationOffer(6 days, credit);
        shorter.callbackData = callbackData;
        assertEq(
            adapter.buyerAssetsBound(_marketId(shorter.market), shorter.market, address(adapter), callbackData),
            credit,
            "shorter roll frees shared caps"
        );

        // Rolling to a longer maturity (30 days): 30-day duration is not freed by 7-day fundingMarket.
        Offer memory longer = fundedDurationOffer(30 days, longerCap + 1);
        longer.callbackData = callbackData;
        assertEq(
            adapter.buyerAssetsBound(_marketId(longer.market), longer.market, address(adapter), callbackData),
            longerCap,
            "longer roll bounded by unfreed duration cap"
        );

        vm.expectRevert(IMidnightAdapterBase.DurationAbsoluteCapExceeded.selector);
        take(longer);

        longer.maxUnits = uint128(longerCap);
        take(longer);
        assertEq(adapter.marketData(_marketId(longer.market)).netCredit, longerCap, "bought longer bound");

        // Over-cap on a shared id gives zero bound even when self-funded.
        vm.prank(curator);
        realVault.decreaseAbsoluteCap(abi.encode("this", address(adapter)), credit - 1);
        assertEq(
            adapter.buyerAssetsBound(_marketId(shorter.market), shorter.market, address(adapter), callbackData),
            0,
            "over-cap shared id gives zero"
        );
    }

    function testBuyerAssetsBoundPostMaturity() public {
        setUpRealVault();
        Offer memory offer = makeBuyOffer(30 days, 1e18, MAX_TICK);
        offer.callbackData = abi.encode(address(0), address(boundV1), bytes(""));
        vm.warp(offer.market.maturity);
        assertEq(
            adapter.buyerAssetsBound(_marketId(offer.market), offer.market, address(adapter), offer.callbackData),
            0,
            "post maturity"
        );
    }

    function testBuyerAssetsBoundExtraDataAndForwardedBuyer(address callerBuyer, uint256 cap) public {
        cap = bound(cap, MIN_TEST_ASSETS, MAX_TEST_ASSETS);
        deal(address(loanToken), address(parentVault), cap);

        ExtraDataBoundMock customBound = new ExtraDataBoundMock();
        Offer memory offer = makeBuyOffer(30 days, cap, MAX_TICK);
        offer.callbackData = abi.encode(address(0), address(customBound), bytes(""), abi.encode(address(adapter), cap));
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        midnight.supplyCollateral(offer.market, 1, offer.maxUnits, taker);

        bytes32 marketId = _marketId(offer.market);
        assertEq(adapter.buyerAssetsBound(marketId, offer.market, callerBuyer, offer.callbackData), cap, "bound");

        take(offer);
        assertEq(adapter.marketData(marketId).netCredit, cap, "buy with 4-arg callbackData");
    }

    function testBuyerAssetsBoundTwoArgReverts(address fundingAdapter, bytes memory fundingData) public {
        vm.expectRevert();
        adapter.buyerAssetsBound(
            bytes32(0), storedOffer.market, address(adapter), abi.encode(fundingAdapter, fundingData)
        );
    }

    function testBuyerAssetsBoundMalformedData() public {
        vm.expectRevert();
        adapter.buyerAssetsBound(bytes32(0), storedOffer.market, address(adapter), bytes(""));

        // 2-arg encodings whose fundingData.length matches precompiles (0, 2, 3, 4) all revert.
        vm.expectRevert();
        adapter.buyerAssetsBound(bytes32(0), storedOffer.market, address(adapter), abi.encode(address(0), hex""));
        vm.expectRevert();
        adapter.buyerAssetsBound(bytes32(0), storedOffer.market, address(adapter), abi.encode(address(0), hex"1122"));
        vm.expectRevert();
        adapter.buyerAssetsBound(bytes32(0), storedOffer.market, address(adapter), abi.encode(address(0), hex"112233"));
        vm.expectRevert();
        adapter.buyerAssetsBound(
            bytes32(0), storedOffer.market, address(adapter), abi.encode(address(0), hex"11223344")
        );

        // Truncated 3-arg encoding (offset 96 with no fundingData tail).
        vm.expectRevert();
        adapter.buyerAssetsBound(
            bytes32(0), storedOffer.market, address(adapter), abi.encode(uint256(0), uint256(0), uint256(96))
        );

        // Dirty upper bits in boundContract address.
        vm.expectRevert();
        adapter.buyerAssetsBound(
            bytes32(0),
            storedOffer.market,
            address(adapter),
            abi.encode(uint256(0), uint256(1) << 160, uint256(96), uint256(0))
        );

        // Malformed fundingMarket inside MidnightAdapterBoundV1.
        vm.expectRevert();
        adapter.buyerAssetsBound(
            bytes32(0), storedOffer.market, address(adapter), abi.encode(address(adapter), address(boundV1), bytes(""))
        );

        // Non-contract boundContract reverts.
        vm.expectRevert();
        adapter.buyerAssetsBound(
            bytes32(0), storedOffer.market, address(adapter), abi.encode(address(0), makeAddr("eoa"), bytes(""))
        );
    }

    function testOnSellNotMidnight(address caller) public {
        vm.assume(caller != address(midnight));
        vm.prank(caller);
        vm.expectRevert(IMidnightAdapterBase.NotMidnight.selector);
        adapter.onSell(bytes32(0), storedOffer.market, 0, 0, 0, address(adapter), address(adapter), "");
    }

    function testOnSellNotSelf(address seller) public {
        vm.assume(seller != address(adapter));
        vm.prank(address(midnight));
        vm.expectRevert(IMidnightAdapterBase.NotSelf.selector);
        adapter.onSell(bytes32(0), storedOffer.market, 0, 0, 0, seller, address(adapter), "");
    }

    function testOnSellNonEmptyCallbackData(bytes memory callbackData) public {
        vm.assume(callbackData.length > 0);
        vm.prank(address(midnight));
        vm.expectRevert(IMidnightAdapterBase.NonEmptyCallbackData.selector);
        adapter.onSell(bytes32(0), storedOffer.market, 0, 0, 0, address(adapter), address(adapter), callbackData);
    }

    function testSellOfferNonEmptyCallbackDataReverts(bytes memory callbackData) public {
        vm.assume(callbackData.length > 0);
        Offer memory offer = buy(30 days, 1e18, discountTick);
        Offer memory sellOffer = makeSellOffer(offer.market, offer.maxUnits, MAX_TICK);
        sellOffer.callbackData = callbackData;
        deal(address(loanToken), taker, offer.maxUnits);

        vm.expectRevert(IMidnightAdapterBase.NonEmptyCallbackData.selector);
        this.takeWithAccrual(sellOffer, "", taker, address(0));
    }

    function testTakeSellNonEmptyCallbackDataReverts(bytes memory callbackData) public {
        vm.assume(callbackData.length > 0);
        Offer memory offer = buy(30 days, 1e18, discountTick);
        Offer memory buyOffer = makeExternalOffer(offer.market, true, offer.maxUnits, MAX_TICK);

        vm.expectRevert(IMidnightAdapterBase.NonEmptyCallbackData.selector);
        vm.prank(signerAllocator);
        adapter.take(buyOffer, "", offer.maxUnits, callbackData);
    }

    function testDeallocateNotParentVault(address caller) public {
        vm.assume(caller != address(parentVault));
        vm.prank(caller);
        vm.expectRevert(IMidnightAdapterBase.NotAuthorized.selector);
        adapter.deallocate("", 0, bytes4(0), caller);
    }

    function testAllocateNotParentVault(address caller) public {
        vm.assume(caller != address(parentVault));
        vm.prank(caller);
        vm.expectRevert(IMidnightAdapterBase.NotAuthorized.selector);
        adapter.allocate("", 0, bytes4(0), caller);
    }

    /// @dev Only the adapter can allocate through the vault, so it cannot be a liquidity adapter.
    function testVaultAllocateReverts() public {
        vm.expectRevert(IMidnightAdapterBase.SelfAllocationOnly.selector);
        parentVault.allocate(address(adapter), "", 0);
    }

    /* SET CONSUMED */

    function testSetConsumedNotAuthorized(address caller) public {
        vm.assume(!parentVault.isAllocator(caller) && !parentVault.isSentinel(caller));
        vm.prank(caller);
        vm.expectRevert(IMidnightAdapterBase.NotAuthorized.selector);
        adapter.setConsumed(bytes32(0), type(uint128).max);
    }

    function testSetConsumedCancelsGroup(bool sentinel) public {
        address caller = signerAllocator;
        if (sentinel) {
            caller = makeAddr("sentinel");
            stdstore.target(address(parentVault)).sig("isSentinel(address)").with_key(caller).checked_write(true);
        }
        Offer memory offer = makeBuyOffer(7 days, 1e18, MAX_TICK);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.SetConsumed(caller, offer.group, type(uint128).max);
        vm.prank(caller);
        adapter.setConsumed(offer.group, type(uint128).max);
        assertEq(midnight.consumed(address(adapter), offer.group), type(uint128).max, "consumed");

        bytes memory data = ratify([offer], signerAllocator);
        vm.expectRevert(IMidnight.ConsumedUnits.selector);
        this.takeWithAccrual(offer, data, taker, address(0));
    }

    /* TAKE */

    function testTakeLoanAssetMismatch() public {
        Offer memory offer = storedOffer;
        offer.market.loanToken = address(rewardToken);
        vm.prank(signerAllocator);
        vm.expectRevert(IMidnightAdapterBase.LoanAssetMismatch.selector);
        adapter.take(offer, "", 0, "");
    }

    /// @dev Selling more than its credit would put the adapter in debt, which it has no collateral for.
    function testTakeMoreThanPositionReverts() public {
        Offer memory offer = buy(7 days, 1e18);
        Offer memory buyOffer = makeExternalOffer(offer.market, true, 2e18, MAX_TICK);

        vm.expectRevert(IMidnight.SellerIsLiquidatable.selector);
        vm.prank(signerAllocator);
        adapter.take(buyOffer, "", 2e18, "");
    }

    /* FORCE DEALLOCATE */

    /// @dev The forced sell offer is reduce-only: the adapter never borrows.
    function testForceDeallocateMoreThanPositionReverts() public {
        Offer memory boughtOffer = buy(7 days, 1e18);
        deal(address(loanToken), address(this), 2e18);

        vm.expectRevert(IMidnight.MakerCreditOrDebtIncreased.selector);
        forceDeallocate(boughtOffer.market, 2e18);
    }

    function testForceDeallocateOK() public {
        Offer memory boughtOffer = buy(7 days, 1e18);
        bytes32 marketId = _marketId(boughtOffer.market);
        deal(address(loanToken), address(this), 0.5e18);

        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.ForceDeallocate(marketId, 0.5e18, 0.5e18);
        forceDeallocate(boughtOffer.market, 0.5e18);

        assertEq(adapter.marketData(marketId).netCredit, 0.5e18, "netCredit");
        assertEq(midnight.credit(marketId, address(adapter)), 0.5e18, "adapter credit");
        assertEq(midnight.credit(marketId, address(this)), 0.5e18, "caller credit");
        assertEq(loanToken.balanceOf(address(this)), 0, "caller paid the credit value");
        assertEq(midnight.consumed(address(adapter), bytes32(0)), 0, "consumed");
        assertGe(loanToken.allowance(address(adapter), address(parentVault)), type(uint96).max / 2, "vault allowance");
        assertGe(loanToken.allowance(address(adapter), address(midnight)), type(uint96).max / 2, "midnight allowance");
    }

    function testForceDeallocateAfterUnsyncedLoss() public {
        Offer memory boughtOffer = buy(7 days, 1e18);
        bytes32 marketId = _marketId(boughtOffer.market);
        this.realizeDefault(boughtOffer.market, ORACLE_PRICE_SCALE / 4);
        OracleMock(storedCollaterals[0].oracle).setPrice(ORACLE_PRICE_SCALE);
        OracleMock(storedCollaterals[1].oracle).setPrice(ORACLE_PRICE_SCALE);
        assertGt(midnight.lossFactor(marketId), 0, "loss realized");
        deal(address(loanToken), address(this), 0.25e18);

        forceDeallocate(boughtOffer.market, 0.25e18);

        (uint128 credit, uint128 pendingFee,) =
            midnight.updatePositionView(boughtOffer.market, marketId, address(adapter));
        uint256 netCredit = credit - pendingFee;
        assertEq(adapter.marketData(marketId).netCredit, netCredit, "netCredit");
        assertEq(parentVault.allocation(adapter.adapterId()), netCredit, "allocation dropped by sold credit + loss");
        assertGt(midnight.lossFactor(marketId), 0, "fallback remains active");
    }

    function testForceDeallocateRevertsOnWrongLoanToken() public {
        Market memory market = buy(7 days, 1e18).market;
        market.loanToken = address(new ERC20Mock(18));

        vm.expectRevert(IMidnightAdapterBase.LoanAssetMismatch.selector);
        forceDeallocate(market, 0.5e18);
    }

    function testForceDeallocateTakerMustAuthorizeAdapter() public {
        Offer memory boughtOffer = buy(7 days, 1e18);
        deal(address(loanToken), address(this), 0.5e18);
        midnight.setIsAuthorized(address(adapter), false, address(this));

        vm.expectRevert(IMidnight.TakerUnauthorized.selector);
        forceDeallocate(boughtOffer.market, 0.5e18);
    }

    function testForceDeallocateTakerMustHaveShares(bool hasShares) public {
        Offer memory boughtOffer = buy(7 days, 1e18);
        deal(address(loanToken), address(this), 0.5e18);
        parentVault.setBalanceOf(address(this), hasShares ? 1 : 0);

        if (!hasShares) vm.expectRevert(IMidnightAdapterBase.TakerHasNoShares.selector);
        forceDeallocate(boughtOffer.market, 0.5e18);

        assertEq(midnight.credit(_marketId(boughtOffer.market), address(this)), hasShares ? 0.5e18 : 0, "taker credit");
    }

    /// @dev The caller can take for another account only with that account's Midnight authorization.
    function testForceDeallocateCallerMustBeAuthorizedByTaker(bool authorized) public {
        Offer memory boughtOffer = buy(7 days, 1e18);
        bytes32 marketId = _marketId(boughtOffer.market);
        address buyer = makeAddr("buyer");
        parentVault.setBalanceOf(buyer, 1);
        deal(address(loanToken), address(this), 0.5e18);
        vm.startPrank(buyer);
        midnight.setIsAuthorized(address(adapter), true, buyer);
        midnight.setIsAuthorized(address(this), authorized, buyer);
        vm.stopPrank();

        if (!authorized) vm.expectRevert(IMidnightAdapterBase.NotAuthorized.selector);
        parentVault.forceDeallocate(address(adapter), abi.encode(boughtOffer.market, buyer), 0.5e18, address(this));

        assertEq(midnight.credit(marketId, buyer), authorized ? 0.5e18 : 0, "taker credit");
        assertEq(loanToken.balanceOf(address(this)), authorized ? 0 : 0.5e18, "caller paid");
    }

    /// @dev The forced sale is at price zero, which adds nothing to consumed: setConsumed cannot block it.
    function testForceDeallocateIgnoresConsumed() public {
        Offer memory boughtOffer = buy(7 days, 1e18);
        bytes32 marketId = _marketId(boughtOffer.market);
        deal(address(loanToken), address(this), 0.5e18);
        vm.prank(signerAllocator);
        adapter.setConsumed(bytes32(0), type(uint128).max);

        forceDeallocate(boughtOffer.market, 0.5e18);

        assertEq(adapter.marketData(marketId).netCredit, 0.5e18, "netCredit");
        assertEq(midnight.credit(marketId, address(this)), 0.5e18, "caller credit");
        assertEq(midnight.consumed(address(adapter), bytes32(0)), type(uint128).max, "consumed unchanged");
    }

    /// forge-config: default.isolate = false
    /// @dev The forced sell offer is ratified only while the adapter takes it, also later in the same transaction.
    function testForceDeallocateOfferNotTakeableDirectly(bool afterForceDeallocate) public {
        Offer memory boughtOffer = buy(7 days, 1e18);
        deal(address(loanToken), address(this), 0.5e18);
        if (afterForceDeallocate) forceDeallocate(boughtOffer.market, 0.5e18);
        Offer memory offer = Offer({
            market: boughtOffer.market,
            buy: false,
            maker: address(adapter),
            start: 0,
            expiry: type(uint256).max,
            tick: 0,
            group: bytes32(0),
            callback: address(0),
            callbackData: hex"",
            receiverIfMakerIsSeller: address(adapter),
            ratifier: address(adapter),
            reduceOnly: true,
            maxUnits: 0,
            maxAssets: type(uint128).max,
            continuousFeeCap: type(uint256).max
        });

        vm.expectRevert(IMidnightAdapterBase.IncorrectCallbackAddress.selector);
        midnight.take(offer, hex"", 0.1e18, address(this), address(0), address(0), hex"");
    }

    function testForceDeallocateRealVaultWithPenalty() public {
        setUpRealVault();
        Offer memory offer = buyOnRealVault(7 days, 1e18);
        submitAndCall(realVault, abi.encodeCall(IVaultV2.setIsAllocator, (address(adapter), false)));

        skip(1);

        uint256 sharesBefore = realVault.balanceOf(address(this));
        uint256 expectedPenaltyShares = realVault.previewWithdraw(0.01e18);
        deal(address(loanToken), address(this), 0.5e18);
        uint256 penaltyShares = forceDeallocateOnRealVault(offer.market, 0.5e18);

        assertEq(penaltyShares, expectedPenaltyShares, "penalty shares");
        assertEq(realVault.balanceOf(address(this)), sharesBefore - penaltyShares, "penalty charged to onBehalf");
        assertGt(realVault.balanceOf(recipient), 0, "fee shares minted");
        uint128 marketNetCredit = adapter.marketData(_marketId(offer.market)).netCredit;
        assertEq(marketNetCredit, 0.5e18, "netCredit");
        assertEq(loanToken.balanceOf(address(realVault)), 9.5e18, "vault balance");
    }

    /// forge-config: default.isolate = true
    function testForceDeallocateFromMaturity(bool afterMaturity) public {
        setUpRealVault();
        Offer memory offer = buyOnRealVault(7 days, 1e18);
        skip(7 days + (afterMaturity ? 1 : 0));
        deal(address(loanToken), address(this), 1e18);

        forceDeallocateOnRealVault(offer.market, 1e18);

        assertEq(midnight.credit(_marketId(offer.market), address(adapter)), 0, "position sold");
        assertEq(adapter.marketIdsLength(), 0, "market removed");
        assertEq(realVault.allocation(adapter.adapterId()), 0, "allocation cleared");
        assertEq(loanToken.balanceOf(address(realVault)), 10e18, "full credit value returned to vault");
    }

    /// forge-config: default.isolate = true
    /// @dev A sendSharesGate blocking the adapter does not affect exits.
    function testForceDeallocateRealVaultWithGate() public {
        setUpRealVault();
        Offer memory offer = buyOnRealVault(7 days, 1e18);

        address gate = makeAddr("gate");
        vm.etch(gate, hex"01");
        vm.mockCall(gate, abi.encodeWithSelector(ISendSharesGate.canSendShares.selector), abi.encode(true));
        vm.mockCall(
            gate, abi.encodeWithSelector(ISendSharesGate.canSendShares.selector, address(adapter)), abi.encode(false)
        );
        submitAndCall(realVault, abi.encodeCall(IVaultV2.setSendSharesGate, (gate)));

        skip(1);
        deal(address(loanToken), address(this), 0.5e18);

        forceDeallocateOnRealVault(offer.market, 0.5e18);
        assertEq(adapter.marketData(_marketId(offer.market)).netCredit, 0.5e18, "netCredit");
        assertEq(storedDurationAllocations(adapter)[0], 0.5e18, "1 day");
        assertEq(storedDurationAllocations(adapter)[1], 0, "7 days");
    }

    /// forge-config: default.isolate = true
    /// @dev An allocator takes external offers directly: taking a sell offer buys credit, taking a buy offer sells it. Both route through the same onBuy/onSell accounting as the maker flows.
    function testAllocatorTakeRealVault() public {
        setUpRealVault();
        Market memory market = makeBuyOffer(7 days, 1e18, MAX_TICK).market;
        bytes32 marketId = _marketId(market);

        Offer memory sellOffer = makeExternalOffer(market, false, 1e18, MAX_TICK);
        vm.expectRevert(IMidnightAdapterBase.NotAuthorized.selector);
        adapter.take(sellOffer, "", uint256(sellOffer.maxUnits), abi.encode(address(0), address(0), bytes("")));

        // Buy 1e18 credit by taking the external sell offer, funded by the vault.
        vm.prank(signerAllocator);
        adapter.take(sellOffer, "", uint256(sellOffer.maxUnits), abi.encode(address(0), address(0), bytes("")));

        assertEq(realVault.allocation(adapter.adapterId()), 1e18, "allocation after buy");
        assertEq(loanToken.balanceOf(address(realVault)), 9e18, "vault funded the buy");
        assertEq(adapter.realAssets(), 1e18, "adapter realAssets after buy");

        skip(1);

        // Sell 0.5e18 credit by taking an external buy offer, proceeds forwarded to the vault.
        Offer memory buyOffer = makeExternalOffer(market, true, 0.5e18, MAX_TICK);
        vm.prank(signerAllocator);
        adapter.take(buyOffer, "", uint256(buyOffer.maxUnits), "");

        uint128 marketNetCredit = adapter.marketData(marketId).netCredit;
        assertEq(marketNetCredit, 0.5e18, "netCredit after sell");
        assertEq(realVault.allocation(adapter.adapterId()), 0.5e18, "allocation after sell");
        assertEq(loanToken.balanceOf(address(realVault)), 9.5e18, "proceeds back in the vault");
        assertGe(loanToken.allowance(address(adapter), address(realVault)), type(uint96).max / 2, "vault allowance");
        assertGe(loanToken.allowance(address(adapter), address(midnight)), type(uint96).max / 2, "midnight allowance");
    }

    /// forge-config: default.isolate = true
    function testMakerTakeWithoutAccrualInSameTransaction(bool isBuy) public {
        setUpRealVault();
        Offer memory boughtOffer = buyOnRealVault(7 days, 1e18);
        Offer memory offer;
        if (isBuy) {
            offer = makeBuyOffer(7 days, 1e18, MAX_TICK);
            offer.maker = address(adapter);
            offer.ratifier = address(adapter);
            offer.group = bytes32("second buy");
            midnight.supplyCollateral(offer.market, 0, 0.5e18, taker);
            midnight.supplyCollateral(offer.market, 1, 0.5e18, taker);
        } else {
            offer = makeSellOffer(boughtOffer.market, 1e18, MAX_TICK);
        }

        realVault.accrueInterest();
        assertEq(realVault.firstTotalAssets(), 0, "previous transaction does not count");
        bytes memory data = ratify([offer], signerAllocator);
        vm.prank(taker);
        midnight.take(offer, data, offer.maxUnits, taker, isBuy ? taker : address(0), address(0), "");

        assertEq(adapter.realAssets(), isBuy ? 2e18 : 0, "take succeeds without pre-accrual");
    }

    /// forge-config: default.isolate = true
    function testBuyerCallbackDepositUsesPreTradeSharePrice() public {
        setUpRealVault();
        Offer memory boughtOffer = buyOnRealVault(7 days, 1e18);
        Offer memory offer = makeSellOffer(boughtOffer.market, 1e18, MAX_TICK);
        deal(address(loanToken), address(this), 2e18);
        SafeERC20Lib.safeApprove(address(loanToken), address(midnight), type(uint256).max);

        this.takeWithAccrual(offer, ratify([offer], signerAllocator), taker, address(this));

        assertEq(realVault.balanceOf(recipient), 1e18, "deposit at the pre-trade share price");
        assertEq(realVault.totalSupply(), 11e18, "total shares");
        assertEq(realVault.totalAssets(), 11e18, "settled vault assets");
        assertEq(adapter.realAssets(), 0, "position sold");
    }

    function onBuy(bytes32, Market memory, uint256, uint256, uint256, address, bytes memory)
        external
        returns (bytes32)
    {
        assertEq(msg.sender, address(midnight));
        assertEq(adapter.realAssets(), 1e18, "valued as before the trade");
        assertEq(loanToken.balanceOf(address(realVault)), 9e18, "payment has not arrived");
        assertEq(realVault.totalAssets(), 10e18, "vault valuation fixed before the trade");
        realVault.deposit(1e18, recipient);
        return CALLBACK_SUCCESS;
    }

    /// forge-config: default.isolate = true
    function testDepositAfterLossUsesUpdatedAssetsRealVault() public {
        setUpRealVault();
        Offer memory offer = buyOnRealVault(7 days, 1e18);
        bytes32 marketId = _marketId(offer.market);
        OracleMock(storedCollaterals[0].oracle).setPrice(ORACLE_PRICE_SCALE / 2);
        OracleMock(storedCollaterals[1].oracle).setPrice(ORACLE_PRICE_SCALE / 2);
        midnight.liquidate(offer.market, 0, 0, 0, taker, false, address(this), address(0), "");

        assertEq(midnight.credit(marketId, address(adapter)), 1e18, "position not updated");
        assertEq(adapter.marketData(marketId).netCredit, 1e18, "cap accounting not updated");
        assertApproxEqAbs(adapter.realAssets(), 0.5e18, 1, "adapter loss visible");
        assertApproxEqAbs(realVault.totalAssets(), 9.5e18, 1, "vault loss visible");
        uint256 expectedShares = 1e18 * (realVault.totalSupply() + 1) / (realVault.totalAssets() + 1);
        deal(address(loanToken), address(this), 1e18);

        uint256 shares = realVault.deposit(1e18, recipient);

        assertEq(shares, expectedShares, "deposit uses post-loss assets");
        assertGt(shares, 1e18, "more shares than at the pre-loss price");
        assertApproxEqAbs(realVault.totalAssets(), 10.5e18, 1, "assets after deposit");
        assertEq(midnight.credit(marketId, address(adapter)), 1e18, "no position ping needed");
    }

    /// forge-config: default.isolate = true
    /// @dev A market whose oracle permanently reverts can be abandoned from maturity after forceSellable is set.
    function testAbandonMarketWithRevertingOracleFromMaturity() public {
        setUpRealVault();
        Offer memory boughtOffer = buyOnRealVault(7 days, 1e18);
        bytes32 marketId = _marketId(boughtOffer.market);

        skip(7 days);
        vm.mockCallRevert(storedCollaterals[0].oracle, abi.encodeWithSignature("price()"), bytes("dead oracle"));

        vm.expectRevert(bytes("dead oracle"));
        midnight.liquidate(boughtOffer.market, 0, 0, 0, taker, true, address(this), address(0), "");
        assertEq(midnight.lossFactor(marketId), 0, "loss not realized");
        assertEq(realVault.totalAssets(), 10e18, "market still fully valued");
        assertEq(adapter.shortfallAllowance(), type(uint128).max, "sales with shortfall allowed");
        bytes32[] memory marketIds = adapter.ids(boughtOffer.market);
        for (uint256 i = 0; i < marketIds.length; i++) {
            assertEq(realVault.allocation(marketIds[i]), 1e18, "allocation");
        }

        address buyer = makeAddr("buyer");
        Offer memory sellOffer = makeSellOffer(boughtOffer.market, 1e18, 0);
        bytes memory data = ratify([sellOffer], signerAllocator);
        vm.expectRevert(IMidnightAdapterBase.NetSellRateTooHigh.selector);
        this.takeWithAccrual(sellOffer, data, buyer, address(0));

        assertEq(midnight.credit(marketId, address(adapter)), 1e18, "adapter credit unchanged");
        assertEq(midnight.credit(marketId, buyer), 0, "buyer received no credit");
        assertEq(adapter.marketIdsLength(), 1, "market retained");
        assertEq(adapter.realAssets(), 1e18, "adapter realAssets");
        assertEq(realVault.totalAssets(), 10e18, "market still fully valued");
        for (uint256 i = 0; i < marketIds.length; i++) {
            assertEq(realVault.allocation(marketIds[i]), 1e18, "allocation unchanged");
        }

        setForceSellable(marketId);
        this.takeWithAccrual(sellOffer, data, buyer, address(0));

        assertEq(midnight.credit(marketId, address(adapter)), 0, "adapter credit sold");
        assertEq(midnight.credit(marketId, buyer), 1e18, "buyer received credit");
        assertEq(adapter.marketIdsLength(), 0, "market removed");
        assertEq(adapter.realAssets(), 0, "adapter realAssets cleared");
        assertEq(adapter.marketData(marketId).forceSellable, true, "setting retained");
        assertEq(realVault.totalAssets(), 9e18, "loss realized");
        for (uint256 i = 0; i < marketIds.length; i++) {
            assertEq(realVault.allocation(marketIds[i]), 0, "allocation cleared");
        }
    }

    /* WITHDRAW TO VAULT */

    function testWithdrawToVaultOK() public {
        Offer memory boughtOffer = buy(7 days, 1e18);
        bytes32 marketId = _marketId(boughtOffer.market);
        uint128 creditBefore = adapter.marketData(marketId).netCredit;
        uint256 vaultBalanceBefore = loanToken.balanceOf(address(parentVault));

        skip(7 days);

        deal(address(loanToken), address(this), 1e18);
        SafeERC20Lib.safeApprove(address(loanToken), address(midnight), type(uint256).max);
        midnight.repay(boughtOffer.market, 1e18, taker, address(0), "");

        uint256 withdrawAmount = 0.5e18;
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.WithdrawToVault(marketId, withdrawAmount, creditBefore - withdrawAmount);
        withdrawToVault(boughtOffer.market, withdrawAmount);

        uint128 creditAfter = adapter.marketData(marketId).netCredit;
        assertEq(creditAfter, creditBefore - withdrawAmount, "netCredit");
        assertEq(adapter.realAssets(), creditBefore - withdrawAmount, "realAssets");
        assertEq(loanToken.balanceOf(address(parentVault)), vaultBalanceBefore + withdrawAmount, "vault balance");
        assertGe(loanToken.allowance(address(adapter), address(parentVault)), type(uint96).max / 2, "vault allowance");
        assertGe(loanToken.allowance(address(adapter), address(midnight)), type(uint96).max / 2, "midnight allowance");
    }

    function testWithdrawToVaultRestoresLowAllowance() public {
        Offer memory boughtOffer = buy(7 days, 1e18);
        bytes32 marketId = _marketId(boughtOffer.market);
        uint128 creditBefore = adapter.marketData(marketId).netCredit;

        skip(7 days);

        deal(address(loanToken), address(this), 1e18);
        SafeERC20Lib.safeApprove(address(loanToken), address(midnight), type(uint256).max);
        midnight.repay(boughtOffer.market, 1e18, taker, address(0), "");

        vm.prank(address(adapter));
        SafeERC20Lib.safeApprove(address(loanToken), address(parentVault), 0);

        vm.prank(address(adapter));
        SafeERC20Lib.safeApprove(address(loanToken), address(parentVault), 1);

        uint256 withdrawAmount = 0.5e18;
        withdrawToVault(boughtOffer.market, withdrawAmount);

        assertEq(adapter.marketData(marketId).netCredit, creditBefore - withdrawAmount, "netCredit after withdrawal");
        assertGe(loanToken.allowance(address(adapter), address(parentVault)), type(uint96).max / 2, "vault allowance");
    }

    function testWithdrawToVaultAfterLoss() public {
        Offer memory boughtOffer = buy(7 days, 1e18);
        bytes32 marketId = _marketId(boughtOffer.market);

        // The borrower repays 0.7e18 and defaults on the rest.
        deal(address(loanToken), address(this), 0.7e18);
        SafeERC20Lib.safeApprove(address(loanToken), address(midnight), type(uint256).max);
        midnight.repay(boughtOffer.market, 0.7e18, taker, address(0), "");
        OracleMock(storedCollaterals[0].oracle).setPrice(0);
        OracleMock(storedCollaterals[1].oracle).setPrice(0);
        midnight.liquidate(boughtOffer.market, 0, 0, 0, taker, false, address(this), address(0), "");
        skip(7 days);

        withdrawToVault(boughtOffer.market, 0.5e18);

        // 0.5e18 withdrawn, 0.3e18 lost.
        uint128 netCredit = adapter.marketData(marketId).netCredit;
        assertApproxEqAbs(netCredit, 0.2e18, 1, "netCredit");
        assertApproxEqAbs(adapter.realAssets(), 0.2e18, 1, "realAssets");
        assertApproxEqAbs(parentVault.allocation(adapter.adapterId()), 0.2e18, 1, "allocation");
    }

    /* SKIM */

    function testSetSkimRecipientOK() public {
        address newRecipient = makeAddr("newRecipient");
        setSkimRecipient(newRecipient);
        assertEq(adapter.skimRecipient(), newRecipient, "skimRecipient");
    }

    function testSkimUnauthorized(address caller) public {
        setSkimRecipient(recipient);
        vm.assume(caller != recipient);
        vm.prank(caller);
        vm.expectRevert(IMidnightAdapterBase.NotAuthorized.selector);
        adapter.skim(address(rewardToken));
    }

    function testSkimOK() public {
        setSkimRecipient(recipient);

        uint256 balance = 123e18;
        deal(address(rewardToken), address(adapter), balance);

        vm.expectEmit(true, false, false, true, address(adapter));
        emit IMidnightAdapterBase.Skim(address(rewardToken), balance);
        vm.prank(recipient);
        adapter.skim(address(rewardToken));

        assertEq(rewardToken.balanceOf(recipient), balance, "recipient received");
        assertEq(rewardToken.balanceOf(address(adapter)), 0, "adapter drained");
    }

    /* NET CREDIT BOUNDS */

    function testOnBuyNetCreditSumAboveUint128() public {
        Offer memory offer = buyMaxNetCredit();
        bytes32 marketId = _marketId(offer.market);

        OracleMock(storedCollaterals[0].oracle).setPrice(ORACLE_PRICE_SCALE / 4);
        OracleMock(storedCollaterals[1].oracle).setPrice(ORACLE_PRICE_SCALE / 4);
        midnight.liquidate(offer.market, 0, 0, 0, taker, false, address(this), address(0), "");
        (uint128 currentCredit,,) = midnight.updatePositionView(offer.market, marketId, address(adapter));
        OracleMock(storedCollaterals[0].oracle).setPrice(ORACLE_PRICE_SCALE);
        OracleMock(storedCollaterals[1].oracle).setPrice(ORACLE_PRICE_SCALE);

        uint256 boughtNetCredit = 1 << 126;
        uint256 expectedNetCredit = currentCredit + boughtNetCredit;
        assertGt(uint256(adapter.marketData(marketId).netCredit) + boughtNetCredit, type(uint128).max, "wide sum");
        assertLe(expectedNetCredit, type(uint128).max, "final credit fits");

        deal(address(loanToken), address(parentVault), boughtNetCredit);
        offer.maxUnits = uint128(boughtNetCredit);
        offer.group = bytes32("second buy");
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.Buy(marketId, boughtNetCredit, boughtNetCredit, expectedNetCredit, 0);
        take(offer);

        assertEq(adapter.marketData(marketId).netCredit, expectedNetCredit, "market netCredit");
        assertEq(adapter.realAssets(), expectedNetCredit, "realAssets");
        assertEq(parentVault.allocation(adapter.adapterId()), expectedNetCredit, "allocation");
    }

    function testOnSellMaxNetCredit() public {
        Offer memory offer = buyMaxNetCredit();
        bytes32 marketId = _marketId(offer.market);
        uint256 assets = uint256(type(uint128).max) - 1;

        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.Sell(marketId, assets, assets, 1, 0, type(uint128).max);
        sell(offer.market, assets);

        assertEq(adapter.marketData(marketId).netCredit, 1, "market netCredit");
        assertEq(adapter.realAssets(), 1, "realAssets");
        assertEq(parentVault.allocation(adapter.adapterId()), 1, "allocation");
        assertEq(loanToken.balanceOf(address(parentVault)), assets, "vault balance");
    }

    function testForceDeallocateMaxNetCredit() public {
        Offer memory boughtOffer = buyMaxNetCredit();
        bytes32 marketId = _marketId(boughtOffer.market);
        uint256 assets = uint256(type(uint128).max) - 1;
        deal(address(loanToken), address(this), assets);

        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.ForceDeallocate(marketId, assets, 1);
        (, int256 change) = parentVault.forceDeallocate(
            address(adapter), abi.encode(boughtOffer.market, address(this)), assets, address(this)
        );

        assertEq(change, -int256(assets), "change");
        assertEq(adapter.marketData(marketId).netCredit, 1, "market netCredit");
        assertEq(adapter.realAssets(), 1, "realAssets");
        assertEq(parentVault.allocation(adapter.adapterId()), 1, "allocation");
        assertEq(loanToken.balanceOf(address(parentVault)), assets, "vault balance");
    }

    function testWithdrawToVaultMaxNetCredit() public {
        Offer memory offer = buyMaxNetCredit();
        bytes32 marketId = _marketId(offer.market);
        uint256 assets = uint256(type(uint128).max) - 1;
        skip(7 days);

        vm.prank(taker);
        midnight.repay(offer.market, type(uint128).max, taker, address(0), "");
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.WithdrawToVault(marketId, assets, 1);
        withdrawToVault(offer.market, assets);

        assertEq(adapter.marketData(marketId).netCredit, 1, "market netCredit");
        assertEq(adapter.realAssets(), 1, "realAssets");
        assertEq(parentVault.allocation(adapter.adapterId()), 1, "allocation");
        assertEq(loanToken.balanceOf(address(parentVault)), assets, "vault balance");
    }

    function testBuyMaturityOverflow() public {
        vm.warp(uint256(type(uint48).max) - 1 days);
        Offer memory offer = makeBuyOffer(2 days, 1e18, MAX_TICK);
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        midnight.supplyCollateral(offer.market, 1, offer.maxUnits, taker);
        vm.expectRevert(ErrorsLib.CastOverflow.selector);
        take(offer);
    }

    /* SALE SHORTFALL */

    function testFullSaleBelowAmortizedValueReverts() public {
        Offer memory offer = buy(30 days, 100e18, MAX_TICK / 2);
        skip(1 days);
        deal(address(loanToken), taker, 200e18);
        assertGt(adapter.realAssets(), 100e18);

        vm.expectRevert(IMidnightAdapterBase.ShortfallTooHigh.selector);
        sellUnits(offer.market, 200e18, MAX_TICK / 2);

        uint256 tick = TickLib.priceToTick(0.6e18, DEFAULT_TICK_SPACING);
        uint256 proceeds = uint256(200e18).mulDivUp(TickLib.tickToPrice(tick), 1e18);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.Sell(_marketId(offer.market), proceeds, 200e18, 0, 0, type(uint128).max);
        sellUnits(offer.market, 200e18, tick);
        assertEq(adapter.marketIdsLength(), 0);
        assertEq(
            abi.encode(adapter.marketData(_marketId(offer.market))), abi.encode(MarketData(0, 0, 0, 0, false, false, 0))
        );
    }

    function testFullSaleBelowAmortizedValueUsesOtherMarketRate() public {
        (Offer memory offerA, Offer memory offerB) = buyShortfallMarkets();
        bytes32 marketIdA = _marketId(offerA.market);
        bytes32 marketIdB = _marketId(offerB.market);
        MarketData memory dataA = adapter.marketData(marketIdA);
        MarketData memory dataB = adapter.marketData(marketIdB);
        uint256 ttmA = dataA.maturity - block.timestamp;
        uint256 ttmB = dataB.maturity - block.timestamp;
        uint256 amortizedValueA = uint256(dataA.netCredit).mulDivDown(WAD, WAD + dataA.netRate * ttmA);
        uint256 assetsBefore = adapter.realAssets();
        uint256 tick = TickLib.priceToTick(0.45e18, DEFAULT_TICK_SPACING);
        uint256 proceeds = uint256(dataA.netCredit).mulDivUp(TickLib.tickToPrice(tick), WAD);
        uint256 loss = amortizedValueA - proceeds;
        uint256 amortizedValueB = uint256(dataB.netCredit).mulDivDown(WAD, WAD + dataB.netRate * ttmB);
        uint256 capacityB = uint256(dataB.netCredit).zeroFloorSub(amortizedValueB);
        uint256 newRateB =
            (uint256(dataB.netCredit) - (amortizedValueB + loss)).mulDivDown(WAD, (amortizedValueB + loss) * ttmB);
        assertGt(loss, 0, "sale has a shortfall");
        assertLt(loss, capacityB, "market B can absorb the shortfall");

        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.ReduceRate(marketIdB, newRateB);
        sellUnits(offerA.market, dataA.netCredit, tick);

        assertEq(adapter.marketData(marketIdB).netRate, newRateB, "market B rate decreased");
        assertEq(adapter.marketIdsLength(), 1, "market A removed");
        assertEq(adapter.marketIds(0), marketIdB, "market B remains");
        assertApproxEqAbs(
            adapter.realAssets(),
            assetsBefore - proceeds,
            uint256(dataB.netCredit) * ttmB / WAD + 3,
            "only the received assets decrease realAssets"
        );
    }

    struct ShortfallTestState {
        Offer[] offers;
        MarketData[] beforeData;
        uint256[] values;
        uint256[] expectedRates;
        uint256 totalInterest;
        uint256 shortfall;
        uint256 absorbed;
        uint256 reducedMarkets;
    }

    function expectedShortfallReduction(
        uint256 credit,
        uint256 amortizedValue,
        uint256 ttm,
        uint256 shortfall,
        uint256 totalInterest
    ) internal pure returns (uint256 rate, uint256 absorbed) {
        uint256 value = amortizedValue + shortfall.mulDivUp(credit - amortizedValue, totalInterest);
        rate = (credit - value).mulDivDown(WAD, value * ttm);
        uint256 actualValue = credit.mulDivDown(WAD, WAD + rate * ttm);
        assertGe(actualValue, value, "actual value covers target");
        absorbed = actualValue - amortizedValue;
    }

    // also test early stopping when actual amortized value increase > shortfall
    function testShortfallStopsAfterActualAbsorption(uint256 count, uint256 sold, bool largePosition) public {
        count = bound(count, 2, 5);
        sold = bound(sold, largePosition ? 8 : 4, 10);
        ShortfallTestState memory state;
        state.offers = new Offer[](count);
        state.beforeData = new MarketData[](count);
        state.values = new uint256[](count);
        state.expectedRates = new uint256[](count);
        for (uint256 i; i < count; i++) {
            state.offers[i] = buyAtDiscount(allDurations[i], largePosition ? 100e18 : 100);
            state.beforeData[i] = adapter.marketData(_marketId(state.offers[i].market));
            uint256 credit = state.beforeData[i].netCredit - (i == 0 ? sold : 0);
            state.values[i] = credit.mulDivDown(
                WAD, WAD + state.beforeData[i].netRate * (state.beforeData[i].maturity - block.timestamp)
            );
            state.totalInterest += credit - state.values[i];
        }
        uint256 proceeds = sold.mulDivUp(TickLib.tickToPrice(MAX_TICK / 2), WAD);
        state.shortfall = uint256(state.beforeData[0].netCredit)
                .mulDivDown(WAD, WAD + state.beforeData[0].netRate * (state.beforeData[0].maturity - block.timestamp))
            - state.values[0] - proceeds;
        assertGt(state.shortfall, 0, "positive shortfall");
        assertLe(state.shortfall, state.totalInterest, "sufficient interest");
        for (uint256 i; i < count; i++) {
            uint256 credit = state.beforeData[i].netCredit - (i == 0 ? sold : 0);
            state.expectedRates[i] = state.beforeData[i].netRate;
            if (state.absorbed >= state.shortfall || credit == state.values[i]) continue;
            uint256 reduction;
            (state.expectedRates[i], reduction) = expectedShortfallReduction(
                credit,
                state.values[i],
                state.beforeData[i].maturity - block.timestamp,
                state.shortfall,
                state.totalInterest
            );
            if (largePosition) {
                assertLt(
                    state.shortfall.mulDivUp(credit - state.values[i], state.totalInterest),
                    state.shortfall,
                    "target alone does not cover shortfall"
                );
                assertGe(reduction, state.shortfall, "rate rounding covers shortfall");
            }
            state.absorbed += reduction;
            state.reducedMarkets++;
        }
        assertGe(state.absorbed, state.shortfall, "actual absorption covers shortfall");
        vm.recordLogs();
        sellUnits(state.offers[0].market, sold, MAX_TICK / 2);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint256 reductions;
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter == address(adapter) && logs[i].topics[0] == keccak256("ReduceRate(bytes32,uint256)")) {
                reductions++;
            }
        }
        assertEq(reductions, state.reducedMarkets, "no rate updates after absorption");
        for (uint256 i; i < count; i++) {
            assertEq(
                adapter.marketData(_marketId(state.offers[i].market)).netRate, state.expectedRates[i], "reference rate"
            );
        }
    }

    function testProportionalShortfall(uint256 soldPercent, bool thirdMarket) public {
        soldPercent = bound(soldPercent, 1, 90);
        Offer[] memory offers = new Offer[](thirdMarket ? 3 : 2);
        offers[0] = buy(30 days, 100e18, MAX_TICK / 2);
        offers[1] = buy(60 days, 150e18, MAX_TICK / 2);
        if (thirdMarket) offers[2] = buy(90 days, 70e18, MAX_TICK / 3);
        deal(address(loanToken), taker, 1_000e18);
        skip(1 days);
        uint256[3][] memory values = new uint256[3][](offers.length);
        uint256 totalInterest;
        uint256 sold = uint256(adapter.marketData(_marketId(offers[0].market)).netCredit) * soldPercent / 100;
        uint256 tick = TickLib.priceToTick(0.45e18, DEFAULT_TICK_SPACING);
        uint256 proceeds = sold.mulDivUp(TickLib.tickToPrice(tick), WAD);
        uint256 shortfall;
        uint256 tolerance;
        for (uint256 i; i < offers.length; i++) {
            withdrawToVault(offers[i].market, 0);
            MarketData memory data = adapter.marketData(_marketId(offers[i].market));
            uint256 ttm = data.maturity - block.timestamp;
            uint256 credit = data.netCredit;
            if (i == 0) credit -= sold;
            uint256 divisor = WAD + data.netRate * ttm;
            uint256 value = credit.mulDivDown(WAD, divisor);
            if (i == 0) {
                shortfall = uint256(data.netCredit).mulDivDown(WAD, divisor) - value - proceeds;
            }
            values[i] = [credit, value, ttm];
            totalInterest += credit - value;
            tolerance += credit * ttm / WAD + 3;
        }
        uint256 assetsBefore = adapter.realAssets();
        uint256[] memory expectedRates = new uint256[](offers.length);
        for (uint256 i; i < offers.length; i++) {
            uint256 interest = values[i][0] - values[i][1];
            uint256 share = shortfall.mulDivUp(interest, totalInterest);
            assertApproxEqAbs(share, shortfall.mulDivDown(interest, totalInterest), 1, "proportional share");
            uint256 newValue = values[i][1] + share;
            expectedRates[i] = (values[i][0] - newValue).mulDivDown(WAD, newValue * values[i][2]);
            vm.expectEmit(address(adapter));
            emit IMidnightAdapterBase.ReduceRate(_marketId(offers[i].market), expectedRates[i]);
        }
        sellUnits(offers[0].market, sold, tick);
        for (uint256 i; i < offers.length; i++) {
            assertEq(adapter.marketData(_marketId(offers[i].market)).netRate, expectedRates[i], "proportional rate");
        }
        assertApproxEqAbs(adapter.realAssets(), assetsBefore - proceeds, tolerance, "only proceeds leave realAssets");
    }

    function testShortfallSharedAcrossTwoMarkets() public {
        (Offer memory offerA, Offer memory offerB) = buyShortfallMarkets();
        bytes32 marketIdA = _marketId(offerA.market);
        bytes32 marketIdB = _marketId(offerB.market);
        MarketData memory dataA = adapter.marketData(marketIdA);
        MarketData memory dataB = adapter.marketData(marketIdB);
        uint256 ttmA = dataA.maturity - block.timestamp;
        uint256 ttmB = dataB.maturity - block.timestamp;
        uint256 sold = uint256(dataA.netCredit) * 4 / 5;
        uint256 remainingA = dataA.netCredit - sold;
        uint256 tick = TickLib.priceToTick(0.2e18, DEFAULT_TICK_SPACING);
        uint256 proceeds = sold.mulDivUp(TickLib.tickToPrice(tick), WAD);
        uint256 remainingAmortizedValueA = remainingA.mulDivDown(WAD, WAD + dataA.netRate * ttmA);
        uint256 loss =
            uint256(dataA.netCredit).mulDivDown(WAD, WAD + dataA.netRate * ttmA) - remainingAmortizedValueA - proceeds;
        uint256 capacityA = remainingA.zeroFloorSub(remainingAmortizedValueA);
        uint256 amortizedValueB = uint256(dataB.netCredit).mulDivDown(WAD, WAD + dataB.netRate * ttmB);
        uint256 capacityB = uint256(dataB.netCredit).zeroFloorSub(amortizedValueB);
        uint256 amortizedValueAAfterReduction =
            remainingAmortizedValueA + loss.mulDivUp(capacityA, capacityA + capacityB);
        uint256 newRateA =
            (remainingA - amortizedValueAAfterReduction).mulDivDown(WAD, amortizedValueAAfterReduction * ttmA);
        uint256 reductionB = loss.mulDivUp(capacityB, capacityA + capacityB);
        uint256 newRateB = (uint256(dataB.netCredit) - (amortizedValueB + reductionB))
        .mulDivDown(WAD, (amortizedValueB + reductionB) * ttmB);
        assertGt(loss, capacityA, "market A cannot absorb the full shortfall");
        assertLt(reductionB, capacityB, "market B absorbs the rest");

        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.ReduceRate(marketIdA, newRateA);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.ReduceRate(marketIdB, newRateB);
        sellUnits(offerA.market, sold, tick);

        assertEq(adapter.marketData(marketIdA).netRate, newRateA, "market A absorbs its proportional share");
        assertEq(adapter.marketData(marketIdB).netRate, newRateB, "market B absorbs its proportional share");
    }

    function testProportionalShortfallUsesCurrentCreditAfterLoss() public {
        (Offer memory offerA, Offer memory offerB) = buyShortfallMarkets();
        bytes32 marketIdA = _marketId(offerA.market);
        bytes32 marketIdB = _marketId(offerB.market);
        MarketData memory dataA = adapter.marketData(marketIdA);
        MarketData memory dataB = adapter.marketData(marketIdB);

        this.realizeDefault(offerB.market, ORACLE_PRICE_SCALE / 4);
        assertGt(midnight.lossFactor(marketIdB), 0, "market B has bad debt");
        assertEq(adapter.marketData(marketIdB).netCredit, dataB.netCredit, "adapter cache remains unchanged");

        (uint128 creditB, uint128 pendingFeeB,) =
            midnight.updatePositionView(offerB.market, marketIdB, address(adapter));
        uint256 netCreditB = creditB - pendingFeeB;
        assertLt(netCreditB, dataB.netCredit, "loss reduced market B net credit");

        uint256 ttmA = dataA.maturity - block.timestamp;
        uint256 ttmB = dataB.maturity - block.timestamp;
        uint256 sold = uint256(dataA.netCredit) * 4 / 5;
        uint256 remainingA = dataA.netCredit - sold;
        uint256 tick = TickLib.priceToTick(0.2e18, DEFAULT_TICK_SPACING);
        uint256 proceeds = sold.mulDivUp(TickLib.tickToPrice(tick), WAD);
        uint256 remainingAmortizedValueA = remainingA.mulDivDown(WAD, WAD + dataA.netRate * ttmA);
        uint256 loss =
            uint256(dataA.netCredit).mulDivDown(WAD, WAD + dataA.netRate * ttmA) - remainingAmortizedValueA - proceeds;
        uint256 capacityA = remainingA.zeroFloorSub(remainingAmortizedValueA);
        uint256 amortizedValueB = netCreditB.mulDivDown(WAD, WAD + dataB.netRate * ttmB);
        uint256 capacityB = netCreditB.zeroFloorSub(amortizedValueB);
        uint256 amortizedValueAAfterReduction =
            remainingAmortizedValueA + loss.mulDivUp(capacityA, capacityA + capacityB);
        uint256 newRateA =
            (remainingA - amortizedValueAAfterReduction).mulDivDown(WAD, amortizedValueAAfterReduction * ttmA);
        uint256 reductionB = loss.mulDivUp(capacityB, capacityA + capacityB);
        uint256 newRateB =
            (netCreditB - (amortizedValueB + reductionB)).mulDivDown(WAD, (amortizedValueB + reductionB) * ttmB);
        uint256 staleAmortizedValueB = uint256(dataB.netCredit).mulDivDown(WAD, WAD + dataB.netRate * ttmB);
        uint256 staleReductionB = loss.mulDivUp(
            uint256(dataB.netCredit).zeroFloorSub(staleAmortizedValueB),
            capacityA + uint256(dataB.netCredit).zeroFloorSub(staleAmortizedValueB)
        );
        uint256 staleRateB = (uint256(dataB.netCredit) - (staleAmortizedValueB + staleReductionB))
        .mulDivDown(WAD, (staleAmortizedValueB + staleReductionB) * ttmB);
        assertGt(loss, capacityA, "market A cannot absorb the full shortfall");
        assertLt(reductionB, capacityB, "market B absorbs the rest");
        assertNotEq(newRateB, staleRateB, "post-loss net credit changes the rate");

        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.ReduceRate(marketIdA, newRateA);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.ReduceRate(marketIdB, newRateB);
        sellUnits(offerA.market, sold, tick);

        assertEq(adapter.marketData(marketIdB).netRate, newRateB, "market B rate uses post-loss net credit");
    }

    function testShortfallRevertsWhenAllMarketCapacityIsInsufficient() public {
        (Offer memory offerA,) = buyShortfallMarkets();

        uint256 tick = TickLib.priceToTick(0.01e18, DEFAULT_TICK_SPACING);
        uint256 sold = adapter.marketData(_marketId(offerA.market)).netCredit;
        vm.expectRevert(IMidnightAdapterBase.ShortfallTooHigh.selector);
        sellUnits(offerA.market, sold, tick);
    }

    function testShortfallSkipsMaturedAndZeroRateMarkets() public {
        Offer memory offerA = buy(60 days, 100e18, MAX_TICK / 2);
        Offer memory matured = buy(1 days, 100e18, MAX_TICK / 2);
        Offer memory minimum = buy(30 days, 100e18, MAX_TICK);
        Offer memory absorber = buy(90 days, 100e18, MAX_TICK / 2);
        bytes32 marketIdA = _marketId(offerA.market);
        bytes32 maturedId = _marketId(matured.market);
        bytes32 minimumId = _marketId(minimum.market);
        bytes32 absorberId = _marketId(absorber.market);
        uint256 maturedRate = adapter.marketData(maturedId).netRate;
        deal(address(loanToken), taker, 1_000e18);
        skip(2 days);
        withdrawToVault(offerA.market, 0);
        withdrawToVault(absorber.market, 0);

        MarketData memory dataA = adapter.marketData(marketIdA);
        MarketData memory dataAbsorber = adapter.marketData(absorberId);
        uint256 ttmA = dataA.maturity - block.timestamp;
        uint256 ttmAbsorber = dataAbsorber.maturity - block.timestamp;
        uint256 amortizedValue = uint256(dataA.netCredit).mulDivDown(WAD, WAD + dataA.netRate * ttmA);
        uint256 tick = TickLib.priceToTick(0.45e18, DEFAULT_TICK_SPACING);
        uint256 proceeds = uint256(dataA.netCredit).mulDivUp(TickLib.tickToPrice(tick), WAD);
        uint256 loss = amortizedValue - proceeds;
        uint256 amortizedValueAbsorber =
            uint256(dataAbsorber.netCredit).mulDivDown(WAD, WAD + dataAbsorber.netRate * ttmAbsorber);
        uint256 newRate = (uint256(dataAbsorber.netCredit) - (amortizedValueAbsorber + loss))
        .mulDivDown(WAD, (amortizedValueAbsorber + loss) * ttmAbsorber);
        assertEq(adapter.marketData(maturedId).maturity, block.timestamp - 1 days, "market B has matured");
        assertEq(adapter.marketData(minimumId).netRate, 0, "market C has zero rate");

        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.ReduceRate(absorberId, newRate);
        sellUnits(offerA.market, dataA.netCredit, tick);

        assertEq(adapter.marketData(maturedId).netRate, maturedRate, "matured market skipped");
        assertEq(adapter.marketData(minimumId).netRate, 0, "zero-rate market skipped");
        assertEq(adapter.marketData(absorberId).netRate, newRate, "later market absorbs the shortfall");
    }

    function testShortfallAbsorbedByForceSellableMarkets() public {
        (Offer memory offerA, Offer memory forceSellable) = buyShortfallMarkets();
        MarketData memory dataA = adapter.marketData(_marketId(offerA.market));
        MarketData memory forceSellableData = adapter.marketData(_marketId(forceSellable.market));
        uint256 ttmA = dataA.maturity - block.timestamp;
        uint256 ttmForceSellable = forceSellableData.maturity - block.timestamp;
        uint256 amortizedValueA = uint256(dataA.netCredit).mulDivDown(WAD, WAD + dataA.netRate * ttmA);
        uint256 tick = TickLib.priceToTick(0.45e18, DEFAULT_TICK_SPACING);
        uint256 proceeds = uint256(dataA.netCredit).mulDivUp(TickLib.tickToPrice(tick), WAD);
        uint256 shortfall = amortizedValueA - proceeds;
        uint256 amortizedValueForceSellable =
            uint256(forceSellableData.netCredit).mulDivDown(WAD, WAD + forceSellableData.netRate * ttmForceSellable);
        uint256 capacity = uint256(forceSellableData.netCredit).zeroFloorSub(amortizedValueForceSellable);
        assertGt(shortfall, 0, "sale has a shortfall");
        assertLt(shortfall, capacity, "forceSellable market can absorb the shortfall");

        setForceSellable(_marketId(forceSellable.market));
        sellUnits(offerA.market, dataA.netCredit, tick);

        assertLt(
            adapter.marketData(_marketId(forceSellable.market)).netRate,
            forceSellableData.netRate,
            "forceSellable market absorbs the shortfall"
        );
    }

    function testNestedShortfallSaleRevertsWithSaleInProgress() public {
        Offer memory outer = buy(30 days, 100e18, MAX_TICK / 2);
        Offer memory inner = buy(60 days, 100e18, MAX_TICK / 2);
        Offer memory absorber = buy(90 days, 100e18, MAX_TICK / 2);
        skip(1 days);
        withdrawToVault(outer.market, 0);
        withdrawToVault(inner.market, 0);
        withdrawToVault(absorber.market, 0);

        uint256 outerRate = adapter.marketData(_marketId(outer.market)).netRate;
        uint256 absorberRate = adapter.marketData(_marketId(absorber.market)).netRate;
        uint256 outerSold = assertNestedSaleCapacity(outer.market, inner.market, absorber.market);

        SaleCallback callback = new SaleCallback(address(midnight), address(loanToken), address(parentVault));
        deal(address(loanToken), address(callback), 1_000e18);
        uint256 innerNetCredit = adapter.marketData(_marketId(inner.market)).netCredit;
        pushNestedSell(callback, inner.market, IMidnightAdapterBase.OtherSellInProgress.selector);

        callbackSale(makeSellOffer(outer.market, outerSold, MAX_TICK), callback);

        assertEq(adapter.marketData(_marketId(outer.market)).netRate, outerRate, "outer rate is unchanged");
        assertEq(adapter.marketData(_marketId(inner.market)).netCredit, innerNetCredit, "nested sale reverts");
        assertEq(adapter.marketData(_marketId(absorber.market)).netRate, absorberRate, "third rate is unchanged");
    }

    function testShortfallUsesAmortizedValue() public {
        Offer memory offer = buy(30 days, 100e18, MAX_TICK / 2);
        skip(1 days);
        withdrawToVault(offer.market, 0);
        bytes32 marketId = _marketId(offer.market);
        uint256 rate = adapter.marketData(marketId).netRate;
        uint256 assetsBefore = adapter.realAssets();
        uint256 tick = TickLib.priceToTick(0.45e18, DEFAULT_TICK_SPACING);
        uint256 proceeds = uint256(10e18).mulDivUp(TickLib.tickToPrice(tick), 1e18);
        uint256 shortfall = uint256(10e18).mulDivUp(1e18, 1e18 + rate * 29 days) - proceeds;
        assertGt(shortfall, 0);

        sellUnits(offer.market, 10e18, tick);
        assertGe(adapter.realAssets(), assetsBefore - proceeds, "amortized value decreases by the proceeds");
        assertLe(adapter.realAssets() - (assetsBefore - proceeds), 190e18 * 29 days / 1e18 + 2, "rounding");
        assertEq(adapter.marketData(marketId).netCredit, 190e18);
    }

    function testSaleBelowAmortizedValue(uint256 elapsed, uint256 sold, uint256 sellPrice) public {
        Offer memory offer = buy(30 days, 100e18, discountTick);
        skip(bound(elapsed, 1 days, 30 days - 1));
        bytes32 marketId = _marketId(offer.market);
        uint256 netCredit = adapter.marketData(marketId).netCredit;
        sold = bound(sold, 1, netCredit);
        uint256 tick = TickLib.priceToTick(bound(sellPrice, 0.5e18, 1e18), DEFAULT_TICK_SPACING);
        deal(address(loanToken), taker, netCredit);

        withdrawToVault(offer.market, 0);
        uint256 assetsBefore = adapter.realAssets();
        uint256 balanceBefore = loanToken.balanceOf(address(parentVault));
        uint256 ttm = offer.market.maturity - block.timestamp;
        uint256 rate = adapter.marketData(marketId).netRate;
        uint256 proceeds = sold.mulDivUp(TickLib.tickToPrice(tick), 1e18);
        uint256 remainingValue = (netCredit - sold).mulDivDown(1e18, 1e18 + rate * ttm);
        uint256 shortfall = (assetsBefore - remainingValue).zeroFloorSub(proceeds);
        uint256 newAmortizedValue = remainingValue + shortfall;
        bool interestExhausted = shortfall > 0 && newAmortizedValue > netCredit - sold;

        if (interestExhausted) {
            vm.expectRevert(IMidnightAdapterBase.ShortfallTooHigh.selector);
        }
        sellUnits(offer.market, sold, tick);

        if (interestExhausted) {
            assertEq(adapter.realAssets(), assetsBefore);
            assertEq(loanToken.balanceOf(address(parentVault)), balanceBefore);
        } else {
            assertEq(loanToken.balanceOf(address(parentVault)), balanceBefore + proceeds);
            uint256 expected = shortfall == 0 ? remainingValue : assetsBefore - proceeds;
            assertGe(adapter.realAssets(), expected);
            assertLe(adapter.realAssets() - expected, shortfall == 0 ? 0 : (netCredit - sold) * ttm / 1e18 + 2);
        }
    }

    function testOperationEvents() public {
        Offer memory offer = makeBuyOffer(30 days, 100e18, MAX_TICK);
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        midnight.supplyCollateral(offer.market, 1, offer.maxUnits, taker);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.Buy(_marketId(offer.market), 100e18, 100e18, 100e18, 0);
        take(offer);

        skip(12 hours);
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.WithdrawToVault(_marketId(offer.market), 0, 100e18);
        withdrawToVault(offer.market, 0);

        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.Sell(_marketId(offer.market), 90e18, 90e18, 10e18, 0, type(uint128).max);
        sellUnits(offer.market, 90e18, MAX_TICK);

        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.Sell(_marketId(offer.market), 0.02e18, 0.02e18, 9.98e18, 0, type(uint128).max);
        sellUnits(offer.market, 0.02e18, MAX_TICK);
    }

    function testBuyEventNetCreditDoesNotIncludeNestedWithdrawal() public {
        Offer memory initial = buy(30 days, 100e18);
        bytes32 marketId = _marketId(initial.market);
        uint256 preBuyNetCredit = adapter.marketData(marketId).netCredit;
        deal(address(loanToken), address(this), 75e18);
        SafeERC20Lib.safeApprove(address(loanToken), address(midnight), 75e18);
        midnight.repay(initial.market, 75e18, taker, address(0), "");
        NestedWithdrawAdapter fundingAdapter = new NestedWithdrawAdapter(parentVault, adapter, initial.market, 75e18);
        deal(address(loanToken), address(fundingAdapter), 50e18);
        parentVault.allocate(address(fundingAdapter), hex"", 50e18);

        Offer memory offer = makeBuyOffer(30 days, 50e18, MAX_TICK);
        offer.market = initial.market;
        offer.group = bytes32(vm.randomUint());
        offer.callbackData = abi.encode(address(fundingAdapter), address(0), bytes(""));
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        midnight.supplyCollateral(offer.market, 1, offer.maxUnits, taker);

        vm.recordLogs();
        take(offer);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bool foundBuy;
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter == address(adapter) && logs[i].topics[0] == IMidnightAdapterBase.Buy.selector) {
                (,, uint256 newNetCredit,) = abi.decode(logs[i].data, (uint256, uint256, uint256, uint256));
                assertGe(newNetCredit, preBuyNetCredit);
                foundBuy = true;
                break;
            }
        }
        assertTrue(foundBuy, "Buy event not found");
    }

    /* STORAGE */

    function testStoragePacking() public {
        setUpMaxTtm(type(uint128).max);
        setMinNetBuyRate(type(uint128).max);
        setMaxNetSellRate(type(uint128).max);
        setShortfallAllowance(type(uint128).max);

        vm.record();
        assertEq(adapter.maxTtm(), type(uint128).max);
        assertEq(adapter.minNetBuyRate(), type(uint128).max);
        assertEq(adapter.maxNetSellRate(), type(uint128).max);
        assertEq(adapter.shortfallAllowance(), type(uint128).max);
        (bytes32[] memory reads,) = vm.accesses(address(adapter));
        assertEq(reads.length, 4);
        assertEq(reads[0], reads[1], "maxTtm and minNetBuyRate share one slot");
        assertEq(reads[2], reads[3], "maxNetSellRate and shortfallAllowance share one slot");
    }

    function testMarketDataPacking(bool forceSellable, bool forceRemoved) public {
        Offer memory offer = buy(30 days, 1e18);
        bytes32 marketId = _marketId(offer.market);
        if (forceSellable) setForceSellable(marketId);
        setMinNetForceSellPrice(marketId, type(uint256).max);
        if (forceRemoved) forceRemove(marketId);

        vm.record();
        MarketData memory data = adapter.marketData(marketId);
        assertEq(data.netCredit, forceRemoved ? 0 : 1e18, "netCredit");
        (bytes32[] memory reads,) = vm.accesses(address(adapter));
        assertEq(reads.length, 2, "two cache slots");
        uint256 packed = uint256(vm.load(address(adapter), reads[0]));
        assertEq(uint128(packed), data.netCredit, "packed net credit");
        assertEq(uint64(packed >> 128), data.netRate, "packed net rate");
        assertEq(uint8(packed >> 240), forceSellable ? 1 : 0, "force sellable shares first slot");
        assertEq(uint8(packed >> 248), forceRemoved ? 1 : 0, "force removed shares first slot");
        assertEq(uint256(vm.load(address(adapter), reads[1])), type(uint256).max, "full-width minimum price");
    }

    function testRealAssetsReadsOneMarketDataSlotPerMarket() public {
        uint256 marketCount = 4;
        for (uint256 i; i < marketCount; i++) {
            buy(1 days + i, 1e18);
        }

        vm.record();
        adapter.realAssets();
        (bytes32[] memory reads,) = vm.accesses(address(adapter));
        bytes32 marketIdsLengthSlot = bytes32(uint256(5));
        uint256 marketIdsDataSlot = uint256(keccak256(abi.encode(uint256(5))));
        uint256 marketDataReads;
        for (uint256 i; i < reads.length; i++) {
            if (reads[i] == marketIdsLengthSlot) continue;
            bool isMarketId;
            for (uint256 j; j < marketCount; j++) {
                if (reads[i] == bytes32(marketIdsDataSlot + j)) {
                    isMarketId = true;
                    break;
                }
            }
            if (!isMarketId) marketDataReads++;
        }
        assertEq(marketDataReads, marketCount, "one MarketData slot per market");
    }

    /* HELPERS */

    function assertNestedSaleCapacity(Market memory outer, Market memory inner, Market memory absorber)
        internal
        view
        returns (uint256 outerSold)
    {
        MarketData memory outerData = adapter.marketData(_marketId(outer));
        MarketData memory innerData = adapter.marketData(_marketId(inner));
        MarketData memory absorberData = adapter.marketData(_marketId(absorber));
        outerSold = uint256(outerData.netCredit) / 10;
        uint256 outerTtm = outerData.maturity - block.timestamp;
        uint256 innerTtm = innerData.maturity - block.timestamp;
        uint256 absorberTtm = absorberData.maturity - block.timestamp;
        uint256 innerTick = TickLib.priceToTick(0.4e18, DEFAULT_TICK_SPACING);
        uint256 innerLoss = uint256(innerData.netCredit).mulDivDown(WAD, WAD + innerData.netRate * innerTtm)
            - uint256(innerData.netCredit).mulDivUp(TickLib.tickToPrice(innerTick), WAD);
        uint256 remainingOuter = uint256(outerData.netCredit) - outerSold;
        uint256 outerAmortizedValue = remainingOuter.mulDivDown(WAD, WAD + outerData.netRate * outerTtm);
        uint256 outerCapacity = remainingOuter.zeroFloorSub(outerAmortizedValue);
        uint256 absorberAmortizedValue =
            uint256(absorberData.netCredit).mulDivDown(WAD, WAD + absorberData.netRate * absorberTtm);
        uint256 absorberCapacity = uint256(absorberData.netCredit).zeroFloorSub(absorberAmortizedValue);
        assertEq(adapter.marketIds(0), _marketId(outer), "outer market is first");
        assertGt(innerLoss, 0, "nested sale has a shortfall");
        assertLt(innerLoss, outerCapacity, "outer market could absorb the inner loss");
        assertLt(innerLoss, absorberCapacity, "third market can absorb the inner loss");
    }

    function pushNestedSell(SaleCallback callback, Market memory market, bytes4 expectedRevert) internal {
        uint256 tick = TickLib.priceToTick(0.4e18, DEFAULT_TICK_SPACING);
        Offer memory sellOffer = makeSellOffer(market, adapter.marketData(_marketId(market)).netCredit, tick);
        callback.push(
            address(midnight),
            abi.encodeCall(
                IMidnight.take,
                (
                    sellOffer,
                    ratify([sellOffer], signerAllocator),
                    sellOffer.maxUnits,
                    address(callback),
                    address(0),
                    address(0),
                    ""
                )
            ),
            expectedRevert
        );
    }

    function buyShortfallMarkets() internal returns (Offer memory offerA, Offer memory offerB) {
        offerA = buy(30 days, 100e18, MAX_TICK / 2);
        offerB = buy(60 days, 100e18, MAX_TICK / 2);
        deal(address(loanToken), taker, 1_000e18);
        skip(1 days);
        withdrawToVault(offerA.market, 0);
        withdrawToVault(offerB.market, 0);
    }

    function setUpEnterGateRealVault(bool configureGateFactory)
        internal
        returns (IKRCompatibleEnterGateFactory gateFactory, IWhitelistEnterSubGate gate)
    {
        setUpRealVault();
        gate = IWhitelistEnterSubGate(
            deployCode(
                "WhitelistEnterSubGate.sol:WhitelistEnterSubGate:default",
                abi.encode(address(this), address(this), false, false)
            )
        );
        gate.setIsWhitelister(true, address(this), true);
        gate.setIsWhitelister(false, address(this), true);
        gateFactory = new IKRCompatibleEnterGateFactory();
        factory = new MidnightAdapterFactory(address(midnight));
        adapter = IMidnightAdapter(
            factory.createMidnightAdapter(
                address(realVault), allDurations, configureGateFactory ? address(gateFactory) : address(0), bytes32(0)
            )
        );
        disableDurationCaps(adapter);
        setUpMaxTtm(type(uint32).max);
        setUpMaxMarkets(adapter, adapter.MAX_MAX_MARKETS());
        submitAndCall(realVault, abi.encodeCall(IVaultV2.addAdapter, (address(adapter))));
        submitAndCall(realVault, abi.encodeCall(IVaultV2.setIsAllocator, (address(adapter), true)));
        submitAndCall(realVault, abi.encodeCall(IVaultV2.setForceDeallocatePenalty, (address(adapter), 0.02e18)));
        addSubRatifier(adapter, address(priceRatifier));
        bytes memory idData = abi.encode("this", address(adapter));
        submitAndCall(realVault, abi.encodeCall(IVaultV2.increaseAbsoluteCap, (idData, type(uint128).max)));
        submitAndCall(realVault, abi.encodeCall(IVaultV2.increaseRelativeCap, (idData, 1e18)));
        storedOffer.maker = address(adapter);
        storedOffer.ratifier = address(adapter);
        storedOffer.callback = address(adapter);
    }

    function createIKRCompatibleEnterGate(IKRCompatibleEnterGateFactory gateFactory, IWhitelistEnterSubGate gate)
        internal
        returns (address)
    {
        address wrapper = gateFactory.createIKRCompatibleEnterGate(
            address(gate), true, bytes32(uint256(vm.getNonce(address(gateFactory))))
        );
        vm.prank(IKRCompatibleEnterGate(wrapper).roleSetter());
        IKRCompatibleEnterGate(wrapper).addAdmitterFactory(address(factory));
        gate.setIsWhitelisted(true, address(adapter), true);
        gate.setIsWhitelisted(false, taker, true);
        gate.setIsWhitelisted(false, makeAddr("externalSeller"), true);
        return wrapper;
    }

    function makeEnterGateBuyOffer(address gate, bool adapterIsMaker) internal returns (Offer memory offer) {
        offer = makeBuyOffer(7 days, 1e18, MAX_TICK);
        offer.market.enterGate = gate;
        increaseFamilyCap(realVault, offer.market);
        if (adapterIsMaker) {
            midnight.supplyCollateral(offer.market, 0, 0.5e18, taker);
            midnight.supplyCollateral(offer.market, 1, 0.5e18, taker);
        } else {
            offer = makeExternalOffer(offer.market, false, 1e18, MAX_TICK);
        }
    }

    function takeEnterGateOffer(Offer memory offer, bool adapterIsMaker) internal {
        if (adapterIsMaker) {
            take(offer);
        } else {
            vm.prank(signerAllocator);
            adapter.take(offer, "", offer.maxUnits, abi.encode(address(0), address(0), hex""));
        }
    }

    function setUpReceiveSharesGate(address account) internal returns (IWhitelistReceiveSharesGate gate) {
        gate = IWhitelistReceiveSharesGate(
            deployCode("WhitelistReceiveSharesGate.sol:WhitelistReceiveSharesGate", abi.encode(address(this)))
        );
        gate.setIsWhitelister(address(this), true);
        gate.setIsWhitelisted(account, true);
        submitAndCall(realVault, abi.encodeCall(IVaultV2.setReceiveSharesGate, (address(gate))));
    }

    /// @dev Buys exactly `units` of net credit at discountTick, so the market has interest to accrue.
    function buyAtDiscount(uint256 duration, uint256 units) internal returns (Offer memory offer) {
        offer = makeBuyOffer(duration, 0, discountTick);
        offer.maxUnits = uint128(units);
        midnight.supplyCollateral(offer.market, 0, units, taker);
        midnight.supplyCollateral(offer.market, 1, units, taker);
        take(offer);
    }

    /// @dev Sells an even number of units at half price so that the shortfall is exactly `shortfall`.
    function sellWithShortfall(Market memory market, uint256 shortfall) external {
        MarketData memory data = adapter.marketData(_marketId(market));
        uint256 unitValue = 1e36 / (1e18 + data.netRate * (market.maturity - block.timestamp));
        sellUnits(market, 2 * shortfall.mulDivDown(1e18, 2 * (unitValue - 0.5e18)), MAX_TICK / 2);
    }

    function buyAdditionalCredit(Market memory market, uint256 assets) internal {
        Offer memory offer = makeBuyOffer(market.maturity - block.timestamp, assets, MAX_TICK);
        offer.group = bytes32(vm.randomUint());
        midnight.supplyCollateral(market, 0, assets, taker);
        midnight.supplyCollateral(market, 1, assets, taker);
        take(offer);
    }

    function durationIdData(IMidnightAdapter target, uint256 duration) internal pure returns (bytes memory) {
        return abi.encode("this/duration", address(target), duration);
    }

    function disableDurationCaps(IMidnightAdapter target) internal {
        IVaultV2 vault = IVaultV2(target.parentVault());
        for (uint256 i; i < allDurations.length; i++) {
            bytes memory idData = durationIdData(target, allDurations[i]);
            if (address(vault) == address(realVault)) {
                submitAndCall(vault, abi.encodeCall(IVaultV2.increaseRelativeCap, (idData, 1e18)));
                submitAndCall(vault, abi.encodeCall(IVaultV2.increaseAbsoluteCap, (idData, type(uint128).max)));
            } else {
                VaultV2Mock(address(vault)).setRelativeCap(keccak256(idData), 1e18);
                VaultV2Mock(address(vault)).setAbsoluteCap(keccak256(idData), type(uint128).max);
            }
        }
    }

    function decreaseDurationCap(uint256 index, uint256 cap) internal {
        bytes memory idData = durationIdData(adapter, allDurations[index]);
        if (adapter.parentVault() == address(realVault)) {
            vm.prank(curator);
            realVault.decreaseRelativeCap(idData, cap);
        } else {
            VaultV2Mock(adapter.parentVault()).setRelativeCap(keccak256(idData), cap);
        }
    }

    function decreaseDurationAbsoluteCap(uint256 index, uint256 cap) internal {
        bytes memory idData = durationIdData(adapter, allDurations[index]);
        if (adapter.parentVault() == address(realVault)) {
            vm.prank(curator);
            realVault.decreaseAbsoluteCap(idData, cap);
        } else {
            VaultV2Mock(adapter.parentVault()).setAbsoluteCap(keccak256(idData), cap);
        }
    }

    function setUpMaxMarkets(IMidnightAdapter target, uint256 maxMarkets) internal {
        vm.prank(curator);
        target.submit(abi.encodeCall(IMidnightAdapterBase.increaseMaxMarkets, (maxMarkets)));
        target.increaseMaxMarkets(maxMarkets);
    }

    function setUpMaxTtm(uint256 maxTtm) internal {
        if (maxTtm < adapter.maxTtm()) {
            vm.prank(curator);
            adapter.decreaseMaxTtm(maxTtm);
        } else {
            vm.prank(curator);
            adapter.submit(abi.encodeCall(IMidnightAdapterBase.increaseMaxTtm, (maxTtm)));
            adapter.increaseMaxTtm(maxTtm);
        }
    }

    function makeBuyOffer(uint256 duration, uint256 assets, uint256 tick) internal view returns (Offer memory offer) {
        offer = storedOffer;
        offer.market.maturity = vm.getBlockTimestamp() + duration;
        offer.buy = true;
        offer.tick = tick;
        offer.group = bytes32(duration);
        offer.maxUnits = uint128(assets * 1e18 / TickLib.tickToPrice(tick));
        offer.expiry = vm.getBlockTimestamp();
        offer.callback = address(adapter);
        offer.callbackData = abi.encode(address(0), address(0), bytes(""));
    }

    function setSkimRecipient(address newSkimRecipient) internal {
        vm.prank(curator);
        adapter.submit(abi.encodeCall(IMidnightAdapterBase.setSkimRecipient, (newSkimRecipient)));
        vm.expectEmit(true, false, false, false, address(adapter));
        emit IMidnightAdapterBase.SetSkimRecipient(newSkimRecipient);
        adapter.setSkimRecipient(newSkimRecipient);
    }

    function submitTimelock(bytes4 selector, uint256 duration) internal {
        vm.prank(curator);
        adapter.submit(abi.encodeCall(IMidnightAdapterBase.increaseTimelock, (selector, duration)));
        adapter.increaseTimelock(selector, duration);
    }

    function addSubRatifier(IMidnightAdapter _adapter, address subRatifier) internal {
        vm.prank(signerAllocator);
        _adapter.setIsSubRatifier(subRatifier, true);
    }

    function setShortfallAllowance(uint256 newShortfallAllowance) internal {
        uint256 oldShortfallAllowance = adapter.shortfallAllowance();
        if (newShortfallAllowance >= oldShortfallAllowance) {
            uint256 allowanceIncrease = newShortfallAllowance - oldShortfallAllowance;
            vm.prank(curator);
            adapter.submit(abi.encodeCall(IMidnightAdapterBase.increaseShortfallAllowance, (allowanceIncrease)));
            adapter.increaseShortfallAllowance(allowanceIncrease);
        } else {
            vm.prank(curator);
            adapter.decreaseShortfallAllowance(oldShortfallAllowance - newShortfallAllowance);
        }
    }

    function setForceSellable(bytes32 marketId) internal {
        vm.prank(curator);
        adapter.submit(abi.encodeCall(IMidnightAdapterBase.setForceSellable, (marketId)));
        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.SetForceSellable(marketId);
        adapter.setForceSellable(marketId);
    }

    function unsetForceSellable(bytes32 marketId) internal {
        vm.prank(curator);
        adapter.unsetForceSellable(marketId);
    }

    function forceRemove(bytes32 marketId) internal {
        vm.prank(curator);
        adapter.submit(abi.encodeCall(IMidnightAdapterBase.forceRemove, (marketId)));
        adapter.forceRemove(marketId);
    }

    function setMinNetBuyRate(uint256 newMinNetBuyRate) internal {
        if (newMinNetBuyRate <= adapter.minNetBuyRate()) {
            vm.prank(curator);
            adapter.submit(abi.encodeCall(IMidnightAdapterBase.decreaseMinNetBuyRate, (newMinNetBuyRate)));
            adapter.decreaseMinNetBuyRate(newMinNetBuyRate);
        } else {
            vm.prank(curator);
            adapter.increaseMinNetBuyRate(newMinNetBuyRate);
        }
    }

    function setMaxNetSellRate(uint256 newMaxNetSellRate) internal {
        if (newMaxNetSellRate >= adapter.maxNetSellRate()) {
            vm.prank(curator);
            adapter.submit(abi.encodeCall(IMidnightAdapterBase.increaseMaxNetSellRate, (newMaxNetSellRate)));
            adapter.increaseMaxNetSellRate(newMaxNetSellRate);
        } else {
            vm.prank(curator);
            adapter.decreaseMaxNetSellRate(newMaxNetSellRate);
        }
    }

    function setMinNetForceSellPrice(bytes32 marketId, uint256 newMinNetForceSellPrice) internal {
        vm.prank(curator);
        adapter.setMinNetForceSellPrice(marketId, newMinNetForceSellPrice);
    }

    function take(Offer memory offer) internal {
        this.takeWithAccrual(offer, "", taker, address(0));
    }

    /// @dev Keeps accrual and take in one transaction when tests run with isolation.
    function takeWithAccrual(Offer memory offer, bytes memory data, address account, address callback) external {
        if (data.length == 0) data = ratify([offer], signerAllocator);
        IVaultV2(IMidnightAdapter(offer.maker).parentVault()).accrueInterest();
        vm.prank(account);
        midnight.take(offer, data, offer.maxUnits, account, offer.buy ? account : address(0), callback, "");
    }

    function buy(uint256 duration, uint256 assets) internal returns (Offer memory) {
        return buy(duration, assets, MAX_TICK);
    }

    function buy(uint256 duration, uint256 assets, uint256 tick) internal returns (Offer memory offer) {
        offer = makeBuyOffer(duration, assets, tick);
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        midnight.supplyCollateral(offer.market, 1, offer.maxUnits, taker);
        take(offer);
    }

    function buyMaxNetCredit() internal returns (Offer memory) {
        uint256 assets = type(uint128).max;
        deal(address(loanToken), address(parentVault), assets);
        deal(storedCollaterals[0].token, address(this), assets);
        deal(storedCollaterals[1].token, address(this), assets);
        return buy(7 days, assets);
    }

    function makeSellOffer(Market memory market, uint256 units, uint256 tick)
        internal
        view
        returns (Offer memory offer)
    {
        offer = storedOffer;
        offer.market = market;
        offer.buy = false;
        offer.reduceOnly = true;
        offer.tick = tick;
        offer.maxUnits = uint128(units);
        offer.expiry = vm.getBlockTimestamp();
        offer.maker = address(adapter);
        offer.callback = address(adapter);
        offer.ratifier = address(adapter);
        offer.receiverIfMakerIsSeller = address(adapter);
        offer.group = bytes32(vm.randomUint());
        offer.callbackData = hex"";
    }

    function sell(Market memory market, uint256 assets) internal {
        Offer memory offer = makeSellOffer(market, 0, MAX_TICK);
        offer.maxUnits =
            uint128(TakeAmountsLib.sellerAssetsToUnits(address(midnight), _marketId(market), offer, assets));
        this.takeWithAccrual(offer, "", taker, address(0));
    }

    function sellUnits(Market memory market, uint256 units, uint256 tick) internal {
        Offer memory offer = makeSellOffer(market, units, tick);
        this.takeWithAccrual(offer, "", taker, address(0));
    }

    /// @dev Builds an external offer at `tick`, ratified by this contract. Buy offers get a funded maker, sell offers get a collateralized one.
    function makeExternalOffer(Market memory market, bool isBuy, uint256 assets, uint256 tick)
        internal
        returns (Offer memory offer)
    {
        address maker = makeAddr(isBuy ? "externalBuyer" : "externalSeller");
        vm.prank(maker);
        midnight.setIsAuthorized(address(this), true, maker);

        offer = storedOffer;
        offer.market = market;
        offer.buy = isBuy;
        offer.maker = maker;
        offer.tick = tick;
        offer.maxUnits = uint128(assets * 1e18 / TickLib.tickToPrice(tick));
        offer.expiry = block.timestamp;
        offer.callback = address(0);
        offer.receiverIfMakerIsSeller = isBuy ? address(0) : maker;
        offer.ratifier = address(this);
        offer.group = bytes32(vm.randomUint());

        if (isBuy) {
            deal(address(loanToken), maker, assets);
            vm.prank(maker);
            SafeERC20Lib.safeApprove(address(loanToken), address(midnight), type(uint256).max);
        } else {
            midnight.supplyCollateral(market, 0, assets / 2, maker);
            midnight.supplyCollateral(market, 1, assets / 2, maker);
        }
    }

    /// @dev Ratifier for external offers built by makeExternalOffer.
    function isRatified(Offer memory, bytes memory, address) external pure returns (bytes32) {
        return CALLBACK_SUCCESS;
    }

    function withdrawToVault(Market memory market, uint256 assets) internal {
        IVaultV2 vault = address(realVault) != address(0) ? realVault : IVaultV2(address(parentVault));
        vm.prank(signerAllocator);
        vault.deallocate(address(adapter), abi.encode(market), assets);
    }

    function forceDeallocate(Market memory market, uint256 assets) internal {
        parentVault.forceDeallocate(address(adapter), abi.encode(market, address(this)), assets, address(this));
    }

    function setUpRealVault() internal {
        realVault = IVaultV2(deployCode("out/VaultV2.sol/VaultV2.json", abi.encode(owner, address(loanToken))));
        vm.prank(owner);
        realVault.setCurator(curator);
        adapter =
            IMidnightAdapter(factory.createMidnightAdapter(address(realVault), allDurations, address(0), bytes32(0)));
        disableDurationCaps(adapter);
        setUpMaxTtm(type(uint32).max);
        setUpMaxMarkets(adapter, adapter.MAX_MAX_MARKETS());
        setMaxNetSellRate(type(uint64).max);
        setShortfallAllowance(type(uint128).max);

        submitAndCall(realVault, abi.encodeCall(IVaultV2.addAdapter, (address(adapter))));
        submitAndCall(realVault, abi.encodeCall(IVaultV2.setIsAllocator, (address(adapter), true)));
        submitAndCall(realVault, abi.encodeCall(IVaultV2.setIsAllocator, (signerAllocator, true)));
        addSubRatifier(adapter, address(priceRatifier));
        submitAndCall(realVault, abi.encodeCall(IVaultV2.setForceDeallocatePenalty, (address(adapter), 0.02e18)));
        submitAndCall(realVault, abi.encodeCall(IVaultV2.setPerformanceFeeRecipient, (recipient)));
        submitAndCall(realVault, abi.encodeCall(IVaultV2.setManagementFeeRecipient, (recipient)));
        submitAndCall(realVault, abi.encodeCall(IVaultV2.setPerformanceFee, (0.1e18)));
        submitAndCall(realVault, abi.encodeCall(IVaultV2.setManagementFee, (1e9)));
        vm.prank(signerAllocator);
        realVault.setMaxRate(1e18 / uint256(365 days));

        bytes[] memory idDatas = new bytes[](4);
        idDatas[0] = abi.encode("this", address(adapter));
        idDatas[1] = abi.encode("collateralToken", storedCollaterals[0].token);
        idDatas[2] = abi.encode("collateralToken", storedCollaterals[1].token);
        idDatas[3] = familyIdData(storedOffer.market);
        for (uint256 i = 0; i < idDatas.length; i++) {
            submitAndCall(realVault, abi.encodeCall(IVaultV2.increaseAbsoluteCap, (idDatas[i], type(uint128).max)));
            submitAndCall(realVault, abi.encodeCall(IVaultV2.increaseRelativeCap, (idDatas[i], 1e18)));
        }

        deal(address(loanToken), address(this), 10e18);
        SafeERC20Lib.safeApprove(address(loanToken), address(realVault), type(uint256).max);
        realVault.deposit(10e18, address(this));
        midnight.setIsAuthorized(address(adapter), true, address(this));
        SafeERC20Lib.safeApprove(address(loanToken), address(adapter), type(uint256).max);
    }

    function familyIdData(Market memory market) internal pure returns (bytes memory) {
        return abi.encode(
            "collateralParams/rcfThreshold/liquidatorGate/enterGate",
            market.collateralParams,
            market.rcfThreshold,
            market.liquidatorGate,
            market.enterGate
        );
    }

    function increaseFamilyCap(IVaultV2 vault, Market memory market) internal {
        bytes memory idData = familyIdData(market);
        if (vault.absoluteCap(keccak256(idData)) != 0) return;

        submitAndCall(vault, abi.encodeCall(IVaultV2.increaseAbsoluteCap, (idData, type(uint128).max)));
        submitAndCall(vault, abi.encodeCall(IVaultV2.increaseRelativeCap, (idData, 1e18)));
    }

    function buyOnRealVault(uint256 duration, uint256 assets) internal returns (Offer memory offer) {
        offer = makeBuyOffer(duration, assets, MAX_TICK);
        offer.maker = address(adapter);
        offer.callback = address(adapter);
        offer.ratifier = address(adapter);
        midnight.supplyCollateral(offer.market, 0, assets / 2, taker);
        midnight.supplyCollateral(offer.market, 1, assets / 2, taker);
        take(offer);
    }

    function forceDeallocateOnRealVault(Market memory market, uint256 assets) internal returns (uint256) {
        return realVault.forceDeallocate(address(adapter), abi.encode(market, address(this)), assets, address(this));
    }

    function submitAndCall(IVaultV2 vault, bytes memory call_) internal {
        vm.prank(curator);
        vault.submit(call_);
        (bool success, bytes memory returnData) = address(vault).call(call_);
        if (!success) {
            assembly ("memory-safe") {
                revert(add(32, returnData), mload(returnData))
            }
        }
    }

    function setMidnightCredit(bytes32 marketId, address account, uint256 credit) internal {
        stdstore.target(address(midnight))
            .sig("credit(bytes32,address)")
            .with_key(marketId)
            .with_key(account)
            .checked_write(credit);
    }

    function assertCurrentNetCredit(Market memory market, uint256 rate) internal view {
        bytes32 marketId = _marketId(market);
        (uint128 credit, uint128 pendingFee,) = midnight.updatePositionView(market, marketId, address(adapter));
        uint256 netCredit = credit - pendingFee;
        uint256 timeToMaturity = market.maturity.zeroFloorSub(vm.getBlockTimestamp());
        assertEq(
            adapter.realAssets(),
            netCredit.mulDivDown(1e18, 1e18 + rate * timeToMaturity),
            "real maturity still determines the rate"
        );
    }

    function assertMarketIndex(bytes32 marketId, uint256 expected) internal view {
        assertEq(adapter.marketIds(expected), marketId, "market at expected index");
        assertEq(adapter.marketData(marketId).index, expected, "backpointer");
    }

    function checkMarkets(bytes32[] memory expected) internal view {
        uint256 length = adapter.marketIdsLength();
        assertEq(length, expected.length, "marketIdsLength");
        for (uint256 i = 0; i < expected.length; i++) {
            bool found;
            for (uint256 j = 0; j < length; j++) {
                found = found || adapter.marketIds(j) == expected[i];
            }
            assertTrue(found, "missing market");
        }
    }

    function assertMarkets(bytes32[1] memory m) internal view {
        bytes32[] memory arr = new bytes32[](1);
        arr[0] = m[0];
        checkMarkets(arr);
    }

    function assertMarkets(bytes32[2] memory m) internal view {
        bytes32[] memory arr = new bytes32[](2);
        arr[0] = m[0];
        arr[1] = m[1];
        checkMarkets(arr);
    }

    function assertMarkets(bytes32[3] memory m) internal view {
        bytes32[] memory arr = new bytes32[](3);
        arr[0] = m[0];
        arr[1] = m[1];
        arr[2] = m[2];
        checkMarkets(arr);
    }

    function _marketId(Market memory market) internal pure returns (bytes32) {
        return IdLib.toId(market);
    }

    function ratify(Offer[1] memory offers, address signer) internal returns (bytes memory) {
        return ratifierData(root(offers), signer, 0, proof(offers));
    }

    function proof(Offer[1] memory) internal pure returns (bytes32[] memory) {
        return new bytes32[](0);
    }

    // assumes the offer is the first one!
    function proof(Offer[2] memory offers) internal pure returns (bytes32[] memory) {
        bytes32[] memory path = new bytes32[](1);
        path[0] = HashLib.hashPriceRatifierV1Offer(offers[1], address(0));
        return path;
    }

    function root(Offer memory offer) internal pure returns (bytes32) {
        return HashLib.hashPriceRatifierV1Offer(offer, address(0));
    }

    function root(Offer[1] memory offers) internal pure returns (bytes32) {
        return HashLib.hashPriceRatifierV1Offer(offers[0], address(0));
    }

    function root(Offer[2] memory offers) internal pure returns (bytes32) {
        return HashLib.hashNode(
            HashLib.hashPriceRatifierV1Offer(offers[0], address(0)),
            HashLib.hashPriceRatifierV1Offer(offers[1], address(0))
        );
    }

    function ratifierData(bytes32 _root, address signer) internal returns (bytes memory) {
        bytes32[] memory emptyProof = new bytes32[](0);
        return ratifierData(_root, signer, 0, emptyProof);
    }

    function ratifierData(bytes32 _root, address signer, uint256 leafIndex, bytes32[] memory _proof)
        internal
        returns (bytes memory)
    {
        vm.prank(signer);
        priceRatifier.setIsRootRatified(address(adapter), _root, true, signer);
        return abi.encode(address(priceRatifier), abi.encode(_root, leafIndex, _proof, address(0)));
    }

    function freshPosition(uint256 tick) internal returns (Offer memory offer) {
        setUpRealVault();
        storedOffer.maker = address(adapter);
        storedOffer.ratifier = address(adapter);
        offer = makeBuyOffer(7 days, 8e18, tick);
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits / 2, taker);
        midnight.supplyCollateral(offer.market, 1, offer.maxUnits - offer.maxUnits / 2, taker);
        directTake(offer);
        deal(address(loanToken), taker, 100e18);
    }

    function directTake(Offer memory offer) internal {
        this.ratifyAndDirectTake(offer);
    }

    function ratifyAndDirectTake(Offer memory offer) external {
        bytes memory data = ratify([offer], signerAllocator);
        vm.prank(taker);
        midnight.take(offer, data, offer.maxUnits, taker, offer.buy ? taker : address(0), address(0), "");
    }

    function newCallback() internal returns (SaleCallback callback) {
        callback = new SaleCallback(address(midnight), address(loanToken), address(realVault));
        deal(address(loanToken), address(callback), 100e18);
    }

    function callbackSale(Offer memory offer, SaleCallback callback) internal {
        this.ratifyAndCallbackSale(offer, callback);
    }

    function ratifyAndCallbackSale(Offer memory offer, SaleCallback callback) external {
        midnight.take(
            offer,
            ratify([offer], signerAllocator),
            offer.maxUnits,
            address(callback),
            address(0),
            address(callback),
            ""
        );
    }

    function accruedCallbackSale(Offer memory offer, SaleCallback callback) external {
        realVault.accrueInterest();
        callbackSale(offer, callback);
    }

    function realizeDefault(Market memory market, uint256 price) external {
        OracleMock(storedCollaterals[0].oracle).setPrice(price);
        OracleMock(storedCollaterals[1].oracle).setPrice(price);
        midnight.liquidate(market, 0, 0, 0, taker, false, address(this), address(0), "");
    }

    function backing() internal view returns (uint256) {
        return loanToken.balanceOf(address(realVault)) + adapter.realAssets();
    }

    /* BACKING ACROSS SALES AND BUYS IN ONE TRANSACTION */

    /// forge-config: default.isolate = true
    function testBackingDirectParSale() public {
        Offer memory initial = freshPosition(MAX_TICK);
        assertEq(realVault.firstTotalAssets(), 0);
        directTake(makeSellOffer(initial.market, 4e18, MAX_TICK));
        assertEq(realVault._totalAssets(), 10e18);
        assertEq(backing(), 10e18);
    }

    /// forge-config: default.isolate = true
    function testBackingDirectSaleAfterDefault() public {
        Offer memory initial = freshPosition(MAX_TICK);
        bytes32 marketId = _marketId(initial.market);
        this.realizeDefault(initial.market, ORACLE_PRICE_SCALE / 2);
        assertGt(midnight.lossFactor(marketId), 0, "bad debt");
        uint256 expected = realVault.totalAssets();
        assertApproxEqAbs(expected, 6e18, 1);
        directTake(makeSellOffer(initial.market, 2e18, MAX_TICK));
        assertEq(realVault._totalAssets(), 10e18);
        assertEq(realVault.totalAssets(), expected);
        assertEq(backing(), expected);
        MarketData memory marketData = adapter.marketData(marketId);
        uint256 ttm = uint256(marketData.maturity).zeroFloorSub(block.timestamp);
        uint256 expectedRealAssets = uint256(marketData.netCredit).mulDivDown(1e18, 1e18 + marketData.netRate * ttm);
        assertEq(adapter.realAssets(), expectedRealAssets, "discounted stored netCredit");
    }

    /// forge-config: default.isolate = true
    function testBackingDirectBuyAfterDefault() public {
        Offer memory initial = freshPosition(MAX_TICK);
        this.realizeDefault(initial.market, ORACLE_PRICE_SCALE / 2);
        uint256 expected = realVault.totalAssets();
        Offer memory offer = makeBuyOffer(7 days, 1e18, MAX_TICK);
        offer.group = bytes32("second purchase");
        midnight.supplyCollateral(initial.market, 0, 2e18, taker);
        directTake(offer);
        assertEq(realVault._totalAssets(), expected);
        assertEq(backing(), expected);
    }

    /// forge-config: default.isolate = true
    function testBackingUncoveredSaleAfterDefaultReverts() public {
        Offer memory initial = freshPosition(MAX_TICK);
        setShortfallAllowance(0);
        this.realizeDefault(initial.market, ORACLE_PRICE_SCALE / 2);
        Offer memory offer = makeSellOffer(initial.market, 2e18, MAX_TICK / 2);
        vm.expectRevert(IMidnightAdapterBase.ShortfallAllowanceExceeded.selector);
        directTake(offer);
    }

    /// forge-config: default.isolate = true
    function testBackingAllowedDiscountedSale() public {
        Offer memory initial = freshPosition(TickLib.priceToTick(0.9e18, DEFAULT_TICK_SPACING));
        skip(2 days);
        deal(address(loanToken), address(realVault), 10e18 - adapter.realAssets());
        directTake(makeSellOffer(initial.market, 0.08e18, MAX_TICK / 2));
        assertEq(realVault._totalAssets(), 10e18);
        assertGe(backing(), 10e18);
    }

    /// forge-config: default.isolate = true
    function testBackingCallbackFirstValuationAfterDefaultBlocked() public {
        Offer memory initial = freshPosition(MAX_TICK);
        this.realizeDefault(initial.market, ORACLE_PRICE_SCALE / 2);
        uint256 expected = realVault.totalAssets();
        SaleCallback callback = newCallback();
        callback.push(
            address(adapter), abi.encodeCall(IAdapter.realAssets, ()), IMidnightAdapterBase.OtherSellInProgress.selector
        );
        callback.push(
            address(realVault),
            abi.encodeCall(IVaultV2.accrueInterest, ()),
            IMidnightAdapterBase.OtherSellInProgress.selector
        );
        callback.push(
            address(realVault),
            abi.encodeCall(realVault.deposit, (1e18, recipient)),
            IMidnightAdapterBase.OtherSellInProgress.selector
        );
        callbackSale(makeSellOffer(initial.market, 2e18, MAX_TICK), callback);
        assertEq(realVault._totalAssets(), 10e18);
        assertEq(realVault.totalAssets(), expected);
        assertEq(backing(), expected);
        assertEq(realVault.balanceOf(recipient), 0);
    }

    /// forge-config: default.isolate = true
    function testBackingCallbackValuationWithoutLoss() public {
        Offer memory initial = freshPosition(MAX_TICK);
        SaleCallback callback = newCallback();
        callback.push(address(adapter), abi.encodeCall(IAdapter.realAssets, ()), bytes4(0));
        callback.push(address(realVault), abi.encodeCall(IVaultV2.accrueInterest, ()), bytes4(0));
        callback.push(address(realVault), abi.encodeCall(realVault.deposit, (1e18, recipient)), bytes4(0));
        callbackSale(makeSellOffer(initial.market, 4e18, MAX_TICK), callback);
        assertEq(realVault._totalAssets(), 11e18);
        assertEq(backing(), 11e18);
        assertEq(realVault.balanceOf(recipient), 1e18);
    }

    /// forge-config: default.isolate = true
    function testBackingPreaccruedCallbackDepositWorks() public {
        Offer memory initial = freshPosition(MAX_TICK);
        SaleCallback callback = newCallback();
        callback.push(address(realVault), abi.encodeCall(realVault.deposit, (1e18, recipient)), bytes4(0));
        this.accruedCallbackSale(makeSellOffer(initial.market, 4e18, MAX_TICK), callback);
        assertEq(realVault._totalAssets(), 11e18);
        assertEq(backing(), 11e18);
        assertEq(realVault.balanceOf(recipient), 1e18);
    }

    /// forge-config: default.isolate = true
    function testBackingDefaultDuringParSale() public {
        Offer memory initial = freshPosition(MAX_TICK);
        SaleCallback callback = newCallback();
        callback.push(
            address(this), abi.encodeCall(this.realizeDefault, (initial.market, ORACLE_PRICE_SCALE / 2)), bytes4(0)
        );
        callbackSale(makeSellOffer(initial.market, 4e18, MAX_TICK), callback);
        assertApproxEqAbs(backing(), 8e18, 1);
        assertEq(realVault._totalAssets(), 10e18);
        assertEq(realVault.totalAssets(), backing());
    }

    /// forge-config: default.isolate = true
    function testBackingDefaultDuringDiscountedSaleReverts() public {
        Offer memory initial = freshPosition(MAX_TICK);
        setShortfallAllowance(0);
        SaleCallback callback = newCallback();
        callback.push(
            address(this), abi.encodeCall(this.realizeDefault, (initial.market, ORACLE_PRICE_SCALE / 2)), bytes4(0)
        );
        Offer memory offer = makeSellOffer(initial.market, 4e18, MAX_TICK / 2);
        vm.expectRevert(IMidnightAdapterBase.ShortfallAllowanceExceeded.selector);
        callbackSale(offer, callback);
    }

    /// forge-config: default.isolate = true
    function testBackingFullSaleThenCompleteDefault() public {
        Offer memory initial = freshPosition(MAX_TICK);
        SaleCallback callback = newCallback();
        callback.push(address(this), abi.encodeCall(this.realizeDefault, (initial.market, 0)), bytes4(0));
        callbackSale(makeSellOffer(initial.market, 8e18, MAX_TICK), callback);
        assertEq(backing(), 10e18);
        assertEq(realVault._totalAssets(), 10e18);
        assertEq(adapter.marketIdsLength(), 0);
    }

    /// forge-config: default.isolate = true
    function testBackingDefaultAndPositionUpdateDuringSale() public {
        Offer memory initial = freshPosition(MAX_TICK);
        SaleCallback callback = newCallback();
        callback.push(
            address(this), abi.encodeCall(this.realizeDefault, (initial.market, ORACLE_PRICE_SCALE / 2)), bytes4(0)
        );
        callback.push(
            address(midnight), abi.encodeCall(IMidnight.updatePosition, (initial.market, address(adapter))), bytes4(0)
        );
        callbackSale(makeSellOffer(initial.market, 4e18, MAX_TICK), callback);
        assertApproxEqAbs(backing(), 8e18, 1);
        assertEq(realVault._totalAssets(), 10e18);
        assertEq(realVault.totalAssets(), backing());
    }

    /// forge-config: default.isolate = true
    function testBackingSameMarketMutationsBlocked() public {
        Offer memory initial = freshPosition(MAX_TICK);
        SaleCallback callback = newCallback();
        realVault.transfer(address(callback), 1);
        submitAndCall(realVault, abi.encodeCall(IVaultV2.setIsAllocator, (address(callback), true)));
        Offer memory innerBuy = makeBuyOffer(7 days, 1e18, MAX_TICK);
        innerBuy.group = bytes32("nested purchase");
        callback.push(
            address(midnight),
            abi.encodeCall(
                IMidnight.take,
                (
                    innerBuy,
                    ratify([innerBuy], signerAllocator),
                    innerBuy.maxUnits,
                    address(callback),
                    address(callback),
                    address(0),
                    ""
                )
            ),
            IMidnightAdapterBase.SellInProgress.selector
        );
        Offer memory innerSell = makeSellOffer(initial.market, 1e18, MAX_TICK);
        callback.push(
            address(midnight),
            abi.encodeCall(
                IMidnight.take,
                (
                    innerSell,
                    ratify([innerSell], signerAllocator),
                    innerSell.maxUnits,
                    address(callback),
                    address(0),
                    address(0),
                    ""
                )
            ),
            IMidnightAdapterBase.SellInProgress.selector
        );
        callback.push(
            address(realVault),
            abi.encodeCall(IVaultV2.deallocate, (address(adapter), abi.encode(initial.market), 0)),
            IMidnightAdapterBase.SellInProgress.selector
        );
        callback.push(
            address(realVault),
            abi.encodeCall(
                IVaultV2.forceDeallocate,
                (address(adapter), abi.encode(initial.market, address(callback)), 1e15, address(callback))
            ),
            IMidnightAdapterBase.SellInProgress.selector
        );
        Offer memory externalBuy = makeExternalOffer(initial.market, true, 1e18, MAX_TICK);
        callback.push(
            address(adapter),
            abi.encodeCall(IMidnightAdapterBase.take, (externalBuy, "", externalBuy.maxUnits, "")),
            IMidnightAdapterBase.SellInProgress.selector
        );
        callbackSale(makeSellOffer(initial.market, 4e18, MAX_TICK), callback);
        assertEq(realVault._totalAssets(), 10e18);
        assertEq(backing(), 10e18);
    }

    /// forge-config: default.isolate = true
    function testBackingCrossMarketSnapshotBlocked() public {
        Offer memory initial = freshPosition(MAX_TICK);
        this.realizeDefault(initial.market, ORACLE_PRICE_SCALE / 2);
        uint256 expected = realVault.totalAssets();
        SaleCallback callback = newCallback();
        Offer memory inner = makeBuyOffer(6 days, 1e18, MAX_TICK);
        callback.push(
            address(midnight),
            abi.encodeCall(
                IMidnight.take,
                (
                    inner,
                    ratify([inner], signerAllocator),
                    inner.maxUnits,
                    address(callback),
                    address(callback),
                    address(0),
                    ""
                )
            ),
            IMidnightAdapterBase.OtherSellInProgress.selector
        );
        callbackSale(makeSellOffer(initial.market, 2e18, MAX_TICK), callback);
        assertEq(realVault._totalAssets(), 10e18);
        assertEq(realVault.totalAssets(), expected);
        assertEq(backing(), expected);
    }

    /// forge-config: default.isolate = true
    function testBackingCrossMarketBuy(bool accrued) public {
        Offer memory initial = freshPosition(MAX_TICK);
        SaleCallback callback = newCallback();
        Offer memory inner = makeBuyOffer(6 days, 1e18, MAX_TICK);
        midnight.supplyCollateral(inner.market, 0, 2e18, address(callback));
        callback.push(
            address(midnight),
            abi.encodeCall(
                IMidnight.take,
                (
                    inner,
                    ratify([inner], signerAllocator),
                    inner.maxUnits,
                    address(callback),
                    address(callback),
                    address(0),
                    ""
                )
            ),
            bytes4(0)
        );
        if (accrued) {
            this.accruedCallbackSale(makeSellOffer(initial.market, 4e18, MAX_TICK), callback);
        } else {
            callbackSale(makeSellOffer(initial.market, 4e18, MAX_TICK), callback);
        }
        assertEq(realVault._totalAssets(), 10e18);
        assertEq(backing(), 10e18);
        assertEq(adapter.marketData(_marketId(initial.market)).netCredit, 4e18);
        assertEq(adapter.marketData(_marketId(inner.market)).netCredit, 1e18);
    }

    /// forge-config: default.isolate = true
    function testBackingCrossMarketFullSaleDuringSale(bool accrued) public {
        Offer memory initial = freshPosition(MAX_TICK);
        Offer memory second = makeBuyOffer(6 days, 1e18, MAX_TICK);
        midnight.supplyCollateral(second.market, 0, 2e18, taker);
        directTake(second);
        SaleCallback callback = newCallback();
        Offer memory inner = makeSellOffer(second.market, 1e18, MAX_TICK);
        callback.push(
            address(midnight),
            abi.encodeCall(
                IMidnight.take,
                (inner, ratify([inner], signerAllocator), inner.maxUnits, address(callback), address(0), address(0), "")
            ),
            bytes4(0)
        );
        if (accrued) {
            this.accruedCallbackSale(makeSellOffer(initial.market, 8e18, MAX_TICK), callback);
        } else {
            callbackSale(makeSellOffer(initial.market, 8e18, MAX_TICK), callback);
        }
        assertEq(realVault._totalAssets(), 10e18);
        assertEq(backing(), 10e18);
        assertEq(adapter.marketIdsLength(), 0);
        assertEq(adapter.marketData(_marketId(initial.market)).netCredit, 0);
        assertEq(adapter.marketData(_marketId(second.market)).netCredit, 0);
    }

    /// forge-config: default.isolate = true
    function testBackingDefaultDuringSaleBlocksOnlyUnassistedReads() public {
        Offer memory initial = freshPosition(MAX_TICK);
        SaleCallback callback = newCallback();
        callback.push(
            address(this), abi.encodeCall(this.realizeDefault, (initial.market, ORACLE_PRICE_SCALE / 2)), bytes4(0)
        );
        callback.push(
            address(adapter), abi.encodeCall(IAdapter.realAssets, ()), IMidnightAdapterBase.OtherSellInProgress.selector
        );
        callback.push(
            address(realVault),
            abi.encodeCall(IVaultV2.accrueInterest, ()),
            IMidnightAdapterBase.OtherSellInProgress.selector
        );
        callback.push(
            address(realVault),
            abi.encodeCall(realVault.deposit, (1e18, recipient)),
            IMidnightAdapterBase.OtherSellInProgress.selector
        );
        this.saleThenDeposit(makeSellOffer(initial.market, 4e18, MAX_TICK), callback);
        assertApproxEqAbs(backing(), 9e18, 1);
        assertEq(realVault._totalAssets(), backing());
    }

    function saleThenDeposit(Offer memory offer, SaleCallback callback) external {
        callbackSale(offer, callback);
        assertFalse(midnight.liquidationLocked(_marketId(offer.market), address(adapter)));
        assertEq(realVault.firstTotalAssets(), 0);
        assertEq(realVault.totalAssets(), backing());
        deal(address(loanToken), address(this), 1e18);
        realVault.deposit(1e18, recipient);
    }

    /// forge-config: default.isolate = true
    function testBackingPartialSaleThenCompleteDefault() public {
        Offer memory initial = freshPosition(MAX_TICK);
        SaleCallback callback = newCallback();
        callback.push(address(this), abi.encodeCall(this.realizeDefault, (initial.market, 0)), bytes4(0));
        callback.push(
            address(adapter), abi.encodeCall(IAdapter.realAssets, ()), IMidnightAdapterBase.OtherSellInProgress.selector
        );
        callback.push(
            address(realVault),
            abi.encodeCall(IVaultV2.accrueInterest, ()),
            IMidnightAdapterBase.OtherSellInProgress.selector
        );
        callbackSale(makeSellOffer(initial.market, 4e18, MAX_TICK), callback);
        assertEq(realVault._totalAssets(), 10e18);
        assertEq(realVault.totalAssets(), 6e18);
        assertEq(backing(), 6e18);
        assertEq(adapter.marketIdsLength(), 0);
    }

    /// forge-config: default.isolate = true
    function testBackingSaleThenDefault() public {
        Offer memory initial = freshPosition(MAX_TICK);
        this.saleThenDefault(makeSellOffer(initial.market, 4e18, MAX_TICK));
    }

    function saleThenDefault(Offer memory offer) external {
        directTake(offer);
        assertEq(realVault.firstTotalAssets(), 0);
        assertEq(adapter.realAssets(), 4e18);
        this.realizeDefault(offer.market, 0);
        assertEq(adapter.realAssets(), 0, "temporary valuation cleared in the same transaction");
        realVault.accrueInterest();
        assertEq(realVault.firstTotalAssets(), 6e18);
        assertEq(realVault.totalAssets(), 6e18);
    }

    /// forge-config: default.isolate = true
    function testBackingSaleDoesNotAccrue(bool takerSale) public {
        Offer memory initial = freshPosition(MAX_TICK);
        Offer memory offer = takerSale
            ? makeExternalOffer(initial.market, true, 4e18, MAX_TICK)
            : makeSellOffer(initial.market, 4e18, MAX_TICK);
        this.saleWithoutAccrual(offer, takerSale);
        assertEq(backing(), 10e18);
    }

    function saleWithoutAccrual(Offer memory offer, bool takerSale) external {
        assertEq(realVault.firstTotalAssets(), 0);
        uint256 storedAssets = realVault._totalAssets();
        uint256 lastUpdate = realVault.lastUpdate();
        if (takerSale) {
            vm.prank(signerAllocator);
            adapter.take(offer, "", offer.maxUnits, "");
        } else {
            directTake(offer);
        }
        assertEq(realVault.firstTotalAssets(), 0, "sale does not establish a snapshot");
        assertEq(realVault._totalAssets(), storedAssets, "sale does not change stored assets");
        assertEq(realVault.lastUpdate(), lastUpdate, "sale does not advance accrual");
    }

    /// forge-config: default.isolate = true
    function testBackingSequentialSalesInSameTransaction() public {
        Offer memory initial = freshPosition(MAX_TICK);
        this.sequentialSales(initial.market);
    }

    function sequentialSales(Market memory market) external {
        directTake(makeSellOffer(market, 2e18, MAX_TICK));
        directTake(makeSellOffer(market, 2e18, MAX_TICK));
        assertEq(realVault._totalAssets(), 10e18);
        assertEq(backing(), 10e18);
    }

    uint256 internal expectedSaleBaseline;

    function recordSaleBaseline(Market memory market, uint256 soldNet, uint256 oldNet, uint256 remainingInterest)
        external
    {
        (uint128 credit, uint128 pendingFee,) = midnight.updatePositionView(market, _marketId(market), address(adapter));
        uint256 reconstructed = credit - pendingFee + soldNet;
        uint256 value = reconstructed - remainingInterest.mulDivUp(reconstructed, oldNet);
        uint256 cap = uint256(realVault._totalAssets())
            + uint256(realVault._totalAssets())
                .mulDivDown((block.timestamp - realVault.lastUpdate()) * realVault.maxRate(), 1e18);
        expectedSaleBaseline = MathLib.min(loanToken.balanceOf(address(realVault)) + value, cap);
    }

    /// forge-config: default.isolate = true
    function testBackingFuzzDefaultDuringSale(uint256 elapsed, uint256 fee, uint256 sold, bool updatePosition) public {
        midnight.setDefaultContinuousFee(address(loanToken), bound(fee, 0, MAX_CONTINUOUS_FEE));
        Offer memory initial = freshPosition(TickLib.priceToTick(0.9e18, DEFAULT_TICK_SPACING));
        skip(bound(elapsed, 0, 7 days));
        if (block.timestamp >= initial.market.maturity) setForceSellable(_marketId(initial.market));
        (uint128 credit, uint128 pendingFee,) =
            midnight.updatePositionView(initial.market, _marketId(initial.market), address(adapter));
        sold = bound(sold, 1, credit);
        uint256 soldNet = sold - uint256(pendingFee).mulDivUp(sold, credit);
        uint256 oldNet = credit - pendingFee;
        uint256 remainingInterest = oldNet - adapter.realAssets();
        SaleCallback callback = newCallback();
        callback.push(
            address(this), abi.encodeCall(this.realizeDefault, (initial.market, ORACLE_PRICE_SCALE / 2)), bytes4(0)
        );
        if (updatePosition) {
            callback.push(
                address(midnight),
                abi.encodeCall(IMidnight.updatePosition, (initial.market, address(adapter))),
                bytes4(0)
            );
        }
        callback.push(
            address(this),
            abi.encodeCall(this.recordSaleBaseline, (initial.market, soldNet, oldNet, remainingInterest)),
            bytes4(0)
        );
        uint256 storedAssets = realVault._totalAssets();
        callbackSale(makeSellOffer(initial.market, sold, MAX_TICK), callback);
        assertEq(realVault._totalAssets(), storedAssets, "sale does not accrue");
        assertGe(realVault.totalAssets(), expectedSaleBaseline);
        assertGe(backing(), expectedSaleBaseline);
    }

    /// forge-config: default.isolate = true
    function testBackingFuzzSaleBaseline(uint256 elapsed, uint256 fee, uint256 sold, bool loss) public {
        fee = bound(fee, 0, MAX_CONTINUOUS_FEE);
        midnight.setDefaultContinuousFee(address(loanToken), fee);
        Offer memory initial = freshPosition(TickLib.priceToTick(0.9e18, DEFAULT_TICK_SPACING));
        skip(bound(elapsed, 0, 7 days));
        if (block.timestamp >= initial.market.maturity) setForceSellable(_marketId(initial.market));
        if (loss) this.realizeDefault(initial.market, ORACLE_PRICE_SCALE / 2);
        (uint128 credit,,) = midnight.updatePositionView(initial.market, _marketId(initial.market), address(adapter));
        sold = bound(sold, 1, credit);
        uint256 expected = realVault.totalAssets();
        uint256 storedAssets = realVault._totalAssets();
        directTake(makeSellOffer(initial.market, sold, MAX_TICK));
        assertEq(realVault._totalAssets(), storedAssets, "sale does not accrue");
        assertGe(realVault.totalAssets(), expected, "pre-sale baseline preserved");
        assertGe(backing(), expected, "covered sale");
    }

    /// forge-config: default.isolate = true
    function testBackingFuzzBuyAfterDefault(uint256 elapsed, uint256 fee, uint256 assets) public {
        fee = bound(fee, 0, MAX_CONTINUOUS_FEE);
        midnight.setDefaultContinuousFee(address(loanToken), fee);
        Offer memory initial = freshPosition(TickLib.priceToTick(0.9e18, DEFAULT_TICK_SPACING));
        elapsed = bound(elapsed, 0, 7 days - 1);
        skip(elapsed);
        this.realizeDefault(initial.market, ORACLE_PRICE_SCALE / 2);
        uint256 expected = realVault.totalAssets();
        Offer memory offer = makeBuyOffer(7 days - elapsed, bound(assets, 1e12, 1e18), initial.tick);
        offer.group = bytes32("purchase after default");
        midnight.supplyCollateral(initial.market, 0, offer.maxUnits * 2 + 1e18, taker);
        directTake(offer);
        assertEq(realVault._totalAssets(), expected, "newly bought credit excluded");
        assertGe(backing() + 1, expected, "rounding only");
    }

    /// forge-config: default.isolate = true
    function testBackingSelfFunding(bool fullWithdrawal) public {
        Offer memory initial = freshPosition(MAX_TICK);
        vm.prank(taker);
        midnight.repay(initial.market, 8e18, taker, address(0), "");

        uint256 withdrawnAssets = fullWithdrawal ? 8e18 : 3e18;
        Offer memory offer = makeBuyOffer(6 days, withdrawnAssets, MAX_TICK);
        offer.group = bytes32("self-funded purchase");
        offer.callbackData = abi.encode(address(adapter), address(0), abi.encode(initial.market));
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);

        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.WithdrawToVault(_marketId(initial.market), withdrawnAssets, 8e18 - withdrawnAssets);
        directTake(offer);

        assertEq(adapter.marketData(_marketId(initial.market)).netCredit, 8e18 - withdrawnAssets);
        assertEq(adapter.marketData(_marketId(offer.market)).netCredit, offer.maxUnits);
        assertEq(adapter.marketIdsLength(), fullWithdrawal ? 1 : 2);
        assertEq(midnight.withdrawable(_marketId(initial.market)), 8e18 - withdrawnAssets);
        assertEq(realVault.allocation(adapter.adapterId()), 8e18);
        assertEq(loanToken.balanceOf(address(realVault)), 2e18);
        assertEq(loanToken.balanceOf(address(adapter)), 0);
        assertEq(realVault._totalAssets(), 10e18);
        assertEq(backing(), 10e18);
    }

    /// forge-config: default.isolate = true
    function testBackingSelfFundingTake(bool fullWithdrawal) public {
        Offer memory initial = freshPosition(MAX_TICK);
        vm.prank(taker);
        midnight.repay(initial.market, 8e18, taker, address(0), "");

        uint256 withdrawnAssets = fullWithdrawal ? 8e18 : 3e18;
        Market memory market = makeBuyOffer(6 days, 0, MAX_TICK).market;
        Offer memory offer = makeExternalOffer(market, false, withdrawnAssets, MAX_TICK);

        vm.expectEmit(address(adapter));
        emit IMidnightAdapterBase.WithdrawToVault(_marketId(initial.market), withdrawnAssets, 8e18 - withdrawnAssets);
        vm.prank(signerAllocator);
        adapter.take(offer, "", offer.maxUnits, abi.encode(address(adapter), address(0), abi.encode(initial.market)));

        assertEq(adapter.marketData(_marketId(initial.market)).netCredit, 8e18 - withdrawnAssets);
        assertEq(adapter.marketData(_marketId(market)).netCredit, offer.maxUnits);
        assertEq(adapter.marketIdsLength(), fullWithdrawal ? 1 : 2);
        assertEq(midnight.withdrawable(_marketId(initial.market)), 8e18 - withdrawnAssets);
        assertEq(realVault.allocation(adapter.adapterId()), 8e18);
        assertEq(loanToken.balanceOf(address(realVault)), 2e18);
        assertEq(loanToken.balanceOf(address(adapter)), 0);
        assertEq(realVault._totalAssets(), 10e18);
        assertEq(backing(), 10e18);
    }

    /// forge-config: default.isolate = true
    function testBackingSelfFundingAfterLoss() public {
        Offer memory initial = freshPosition(MAX_TICK);
        vm.prank(taker);
        midnight.repay(initial.market, 4e18, taker, address(0), "");
        this.realizeDefault(initial.market, 0);
        OracleMock(storedCollaterals[0].oracle).setPrice(ORACLE_PRICE_SCALE);
        OracleMock(storedCollaterals[1].oracle).setPrice(ORACLE_PRICE_SCALE);
        uint256 expected = realVault.totalAssets();
        assertApproxEqAbs(expected, 6e18, 1);

        Offer memory offer = makeBuyOffer(6 days, 3e18, MAX_TICK);
        offer.group = bytes32("self-funded purchase");
        offer.callbackData = abi.encode(address(adapter), address(0), abi.encode(initial.market));
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        directTake(offer);

        assertEq(adapter.marketData(_marketId(initial.market)).netCredit, expected - 5e18);
        assertEq(adapter.marketData(_marketId(offer.market)).netCredit, 3e18);
        assertEq(midnight.withdrawable(_marketId(initial.market)), 1e18);
        assertEq(realVault.allocation(adapter.adapterId()), expected - 2e18);
        assertEq(loanToken.balanceOf(address(realVault)), 2e18);
        assertEq(realVault._totalAssets(), expected);
        assertEq(backing(), expected);
    }

    /// forge-config: default.isolate = true
    function testBackingSelfFundingIgnoresIdleAssets() public {
        Offer memory initial = freshPosition(MAX_TICK);
        vm.prank(taker);
        midnight.repay(initial.market, 8e18, taker, address(0), "");

        Offer memory offer = makeBuyOffer(6 days, 1e18, MAX_TICK);
        offer.callbackData = abi.encode(address(adapter), address(0), abi.encode(initial.market));
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);
        directTake(offer);

        assertEq(adapter.marketData(_marketId(initial.market)).netCredit, 7e18);
        assertEq(adapter.marketData(_marketId(offer.market)).netCredit, 1e18);
        assertEq(loanToken.balanceOf(address(realVault)), 2e18);
        assertEq(realVault._totalAssets(), 10e18);
        assertEq(backing(), 10e18);
    }

    /// forge-config: default.isolate = true
    function testBackingSelfFundingInsufficientLiquidityReverts() public {
        Offer memory initial = freshPosition(MAX_TICK);
        Offer memory offer = makeBuyOffer(6 days, 3e18, MAX_TICK);
        offer.callbackData = abi.encode(address(adapter), address(0), abi.encode(initial.market));
        midnight.supplyCollateral(offer.market, 0, offer.maxUnits, taker);

        vm.expectRevert(stdError.arithmeticError);
        directTake(offer);

        assertEq(adapter.marketData(_marketId(initial.market)).netCredit, 8e18);
        assertEq(adapter.marketData(_marketId(offer.market)).netCredit, 0);
        assertEq(realVault.allocation(adapter.adapterId()), 8e18);
        assertEq(loanToken.balanceOf(address(realVault)), 2e18);
        assertEq(backing(), 10e18);
    }

    /// forge-config: default.isolate = true
    function testBackingSelfFundingDuringSale(bool accrued, bool fundingLocked) public {
        Offer memory initial = freshPosition(MAX_TICK);
        Market memory fundingMarket = initial.market;
        if (!fundingLocked) {
            Offer memory second = makeBuyOffer(6 days, 2e18, MAX_TICK);
            midnight.supplyCollateral(second.market, 0, second.maxUnits, taker);
            directTake(second);
            fundingMarket = second.market;
        }
        vm.prank(taker);
        midnight.repay(fundingMarket, fundingLocked ? 3e18 : 2e18, taker, address(0), "");

        SaleCallback callback = newCallback();
        Offer memory inner = makeBuyOffer(5 days, fundingLocked ? 3e18 : 2e18, MAX_TICK);
        inner.callbackData = abi.encode(address(adapter), address(0), abi.encode(fundingMarket));
        midnight.supplyCollateral(inner.market, 0, inner.maxUnits, address(callback));
        bool succeeds = !fundingLocked;
        callback.push(
            address(midnight),
            abi.encodeCall(
                IMidnight.take,
                (
                    inner,
                    ratify([inner], signerAllocator),
                    inner.maxUnits,
                    address(callback),
                    address(callback),
                    address(0),
                    ""
                )
            ),
            succeeds ? bytes4(0) : IMidnightAdapterBase.SellInProgress.selector
        );
        if (accrued) {
            this.accruedCallbackSale(makeSellOffer(initial.market, 4e18, MAX_TICK), callback);
        } else {
            callbackSale(makeSellOffer(initial.market, 4e18, MAX_TICK), callback);
        }

        assertEq(adapter.marketData(_marketId(initial.market)).netCredit, 4e18);
        assertEq(adapter.marketData(_marketId(inner.market)).netCredit, succeeds ? inner.maxUnits : 0);
        assertEq(midnight.withdrawable(_marketId(fundingMarket)), succeeds ? 0 : 3e18);
        assertEq(realVault.allocation(adapter.adapterId()), fundingLocked ? 4e18 : 6e18);
        assertEq(realVault._totalAssets(), 10e18);
        assertEq(backing(), 10e18);
    }
}
