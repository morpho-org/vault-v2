// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity ^0.8.0;

import "./MorphoMarketV1IntegrationTest.sol";
import {IMorphoFlashLoanCallback} from "../../lib/morpho-blue/src/interfaces/IMorphoCallbacks.sol";
import {IMidnight, Market, Offer, CollateralParams} from "../../lib/midnight/src/interfaces/IMidnight.sol";
import {IdLib} from "../../lib/midnight/src/libraries/IdLib.sol";
import {MAX_TICK} from "../../lib/midnight/src/libraries/TickLib.sol";
import {HashLib} from "../../lib/midnight/src/ratifiers/libraries/HashLib.sol";
import {IMidnightAdapter, IMidnightAdapterBase} from "../../src/adapters/midnight/interfaces/IMidnightAdapter.sol";
import {IMidnightAdapterFactory} from "../../src/adapters/midnight/interfaces/IMidnightAdapterFactory.sol";
import {
    IMidnightAdapterBoundV1
} from "../../src/adapters/midnight/buyerAssetsBounds/interfaces/IMidnightAdapterBoundV1.sol";
import {
    IMidnightAdapterPriceRatifierV1
} from "../../src/adapters/midnight/ratifiers/interfaces/IMidnightAdapterPriceRatifierV1.sol";

contract MidnightAdapterBlueBoundTest is MorphoMarketV1IntegrationTest, IMorphoFlashLoanCallback {
    using MorphoBalancesLib for IMorpho;

    address internal immutable borrower = makeAddr("borrower");
    address internal immutable otherSupplier = makeAddr("otherSupplier");
    address internal immutable taker = makeAddr("taker");

    IMidnight internal midnight;
    IMidnightAdapterFactory internal midnightFactory;
    IMidnightAdapter internal midnightAdapter;
    IMidnightAdapterPriceRatifierV1 internal priceSubRatifier;
    IMidnightAdapterBoundV1 internal boundV1;
    address internal vaultV1AdapterFactory;
    address internal morphoOwnerAddr;

    uint256 internal constant ALLOCATED = 1e18;

    function setUp() public override {
        vm.setEvmVersion("osaka");
        super.setUp();

        morphoOwnerAddr = morpho.owner();

        vm.startPrank(owner);
        midnight = IMidnight(deployCode("Midnight.sol:Midnight"));
        midnight.enableLltv(1e18);
        midnight.enableLiquidationCursor(0.25e18);
        vm.stopPrank();

        midnightFactory = IMidnightAdapterFactory(
            deployCode("MidnightAdapterFactory.sol:MidnightAdapterFactory", abi.encode(address(midnight)))
        );
        midnightAdapter = IMidnightAdapter(
            midnightFactory.createMidnightAdapter(address(vault), new uint256[](0), address(0), bytes32(0))
        );
        vaultV1AdapterFactory = deployCode("MorphoVaultV1AdapterFactory.sol:MorphoVaultV1AdapterFactory");
        boundV1 = IMidnightAdapterBoundV1(
            deployCode(
                "MidnightAdapterBoundV1.sol:MidnightAdapterBoundV1", abi.encode(address(factory), vaultV1AdapterFactory)
            )
        );
        priceSubRatifier = IMidnightAdapterPriceRatifierV1(
            deployCode("MidnightAdapterPriceRatifierV1.sol:MidnightAdapterPriceRatifierV1")
        );

        _submitAndCall(
            address(midnightAdapter), abi.encodeCall(IMidnightAdapterBase.increaseMaxTtm, (type(uint32).max))
        );
        _submitAndCall(
            address(midnightAdapter),
            abi.encodeCall(IMidnightAdapterBase.increaseMaxMarkets, (midnightAdapter.MAX_MAX_MARKETS()))
        );
        _submitAndCall(address(vault), abi.encodeCall(IVaultV2.addAdapter, (address(midnightAdapter))));
        _submitAndCall(address(vault), abi.encodeCall(IVaultV2.setIsAllocator, (address(midnightAdapter), true)));
        vm.prank(allocator);
        midnightAdapter.setIsSubRatifier(address(priceSubRatifier), true);

        Market memory sampleMarket = _midnightMarket(7 days);
        bytes memory adapterIdData = abi.encode("this", address(midnightAdapter));
        bytes memory familyIdData = abi.encode(
            "collateralParams/rcfThreshold/liquidatorGate/enterGate",
            sampleMarket.collateralParams,
            sampleMarket.rcfThreshold,
            sampleMarket.liquidatorGate,
            sampleMarket.enterGate
        );
        increaseAbsoluteCap(adapterIdData, type(uint128).max);
        increaseRelativeCap(adapterIdData, WAD);
        increaseAbsoluteCap(familyIdData, type(uint128).max);
        increaseRelativeCap(familyIdData, WAD);

        SafeERC20Lib.safeApprove(address(underlyingToken), address(morpho), type(uint256).max);
        vm.prank(otherSupplier);
        SafeERC20Lib.safeApprove(address(underlyingToken), address(morpho), type(uint256).max);

        vault.deposit(ALLOCATED, address(this));
        vm.prank(allocator);
        vault.allocate(address(adapter), abi.encode(marketParams1), ALLOCATED);
    }

    function _submitAndCall(address target, bytes memory data) internal {
        vm.prank(curator);
        (bool submitOk,) = target.call(abi.encodeWithSignature("submit(bytes)", data));
        require(submitOk, "submit failed");
        (bool callOk,) = target.call(data);
        require(callOk, "call failed");
    }

    function _midnightMarket(uint256 ttm) internal view returns (Market memory) {
        CollateralParams[] memory collaterals = new CollateralParams[](1);
        collaterals[0] = CollateralParams(address(collateralToken), 1e18, 0.25e18, address(oracle));
        return Market({
            chainId: block.chainid,
            midnight: address(midnight),
            loanToken: address(underlyingToken),
            collateralParams: collaterals,
            maturity: block.timestamp + ttm,
            rcfThreshold: 0,
            enterGate: address(0),
            liquidatorGate: address(0)
        });
    }

    function _makeBlueBuyOffer(uint256 units) internal view returns (Offer memory) {
        return _makeBlueBuyOffer(units, address(boundV1));
    }

    function _makeBlueBuyOffer(uint256 units, address boundContract) internal view returns (Offer memory) {
        Market memory market = _midnightMarket(7 days);
        return Offer({
            market: market,
            buy: true,
            maker: address(midnightAdapter),
            start: block.timestamp,
            expiry: market.maturity,
            tick: MAX_TICK,
            group: keccak256(abi.encode("blue-bound", boundContract, units)),
            callback: address(midnightAdapter),
            callbackData: abi.encode(address(adapter), boundContract, abi.encode(marketParams1)),
            receiverIfMakerIsSeller: address(0),
            ratifier: address(midnightAdapter),
            reduceOnly: false,
            maxUnits: uint128(units),
            maxAssets: 0,
            continuousFeeCap: type(uint256).max
        });
    }

    function _prepareAndTake(Offer memory offer) internal {
        bytes32 root = HashLib.hashPriceRatifierV1Offer(offer, address(0));
        vm.prank(allocator);
        priceSubRatifier.setIsRootRatified(offer.maker, root, true, allocator);
        bytes memory ratifierData =
            abi.encode(address(priceSubRatifier), abi.encode(root, uint256(0), new bytes32[](0), address(0)));

        deal(address(collateralToken), taker, uint256(offer.maxUnits) * 2);
        vm.startPrank(taker);
        collateralToken.approve(address(midnight), type(uint256).max);
        midnight.supplyCollateral(offer.market, 0, uint256(offer.maxUnits) * 2, taker);
        midnight.take(offer, ratifierData, offer.maxUnits, taker, taker, address(0), "");
        vm.stopPrank();
    }

    function _borrowFromBlue(uint256 assets) internal {
        deal(address(collateralToken), borrower, type(uint256).max);
        vm.startPrank(borrower);
        collateralToken.approve(address(morpho), type(uint256).max);
        morpho.supplyCollateral(marketParams1, 2 * assets, borrower, hex"");
        morpho.borrow(marketParams1, assets, 0, borrower, borrower);
        vm.stopPrank();
    }

    function testBuyerAssetsBoundBlueSupplyAssets(uint256 borrowed, uint256 elapsed, uint256 fee) public {
        borrowed = bound(borrowed, 1, 5 * ALLOCATED);
        elapsed = bound(elapsed, 0, 365 days);
        fee = bound(fee, 0, 0.25e18);

        if (fee > 0) {
            vm.prank(morphoOwnerAddr);
            morpho.setFee(marketParams1, fee);
        }

        deal(address(underlyingToken), otherSupplier, 10 * ALLOCATED);
        vm.prank(otherSupplier);
        morpho.supply(marketParams1, 10 * ALLOCATED, 0, otherSupplier, hex"");
        _borrowFromBlue(borrowed);
        skip(elapsed);

        uint256 supplyAssets = adapter.expectedSupplyAssets(Id.unwrap(MarketParamsLib.id(marketParams1)));
        assertGe(supplyAssets, ALLOCATED, "supply assets");

        Offer memory offer = _makeBlueBuyOffer(supplyAssets + 1);
        bytes32 midnightMarketId = IdLib.toId(offer.market);
        assertEq(
            midnightAdapter.buyerAssetsBound(
                midnightMarketId, offer.market, address(midnightAdapter), offer.callbackData
            ),
            supplyAssets,
            "bound"
        );

        bytes32 root = HashLib.hashPriceRatifierV1Offer(offer, address(0));
        vm.prank(allocator);
        priceSubRatifier.setIsRootRatified(address(midnightAdapter), root, true, allocator);
        bytes memory ratifierData =
            abi.encode(address(priceSubRatifier), abi.encode(root, uint256(0), new bytes32[](0), address(0)));
        deal(address(collateralToken), taker, uint256(offer.maxUnits) * 2);
        vm.startPrank(taker);
        collateralToken.approve(address(midnight), type(uint256).max);
        midnight.supplyCollateral(offer.market, 0, uint256(offer.maxUnits) * 2, taker);
        vm.expectRevert(stdError.arithmeticError);
        midnight.take(offer, ratifierData, offer.maxUnits, taker, taker, address(0), "");
        vm.stopPrank();

        offer = _makeBlueBuyOffer(supplyAssets);
        _prepareAndTake(offer);
        assertEq(midnightAdapter.marketData(midnightMarketId).netCredit, supplyAssets, "bought the bound");
        assertEq(vault.allocation(expectedIds1[2]), 0, "blue allocation drained");
    }

    function testBuyerAssetsBoundBlueLiquidity(uint256 borrowed, uint256 elapsed, uint256 fee) public {
        borrowed = bound(borrowed, 1, ALLOCATED - 1);
        elapsed = bound(elapsed, 0, 30 days);
        fee = bound(fee, 0, 0.25e18);

        if (fee > 0) {
            vm.prank(morphoOwnerAddr);
            morpho.setFee(marketParams1, fee);
        }

        _borrowFromBlue(borrowed);
        skip(elapsed);

        uint256 expectedBound = ALLOCATED - borrowed;
        Offer memory offer = _makeBlueBuyOffer(expectedBound + 1);
        bytes32 midnightMarketId = IdLib.toId(offer.market);
        assertEq(
            midnightAdapter.buyerAssetsBound(
                midnightMarketId, offer.market, address(midnightAdapter), offer.callbackData
            ),
            expectedBound,
            "bound"
        );

        bytes32 root = HashLib.hashPriceRatifierV1Offer(offer, address(0));
        vm.prank(allocator);
        priceSubRatifier.setIsRootRatified(address(midnightAdapter), root, true, allocator);
        bytes memory ratifierData =
            abi.encode(address(priceSubRatifier), abi.encode(root, uint256(0), new bytes32[](0), address(0)));
        deal(address(collateralToken), taker, uint256(offer.maxUnits) * 2);
        vm.startPrank(taker);
        collateralToken.approve(address(midnight), type(uint256).max);
        midnight.supplyCollateral(offer.market, 0, uint256(offer.maxUnits) * 2, taker);
        vm.expectRevert("insufficient liquidity");
        midnight.take(offer, ratifierData, offer.maxUnits, taker, taker, address(0), "");
        vm.stopPrank();

        offer = _makeBlueBuyOffer(expectedBound);
        _prepareAndTake(offer);
        assertEq(midnightAdapter.marketData(midnightMarketId).netCredit, expectedBound, "bought the bound");
        assertEq(underlyingToken.balanceOf(address(morpho)), 0, "blue liquidity drained");
    }

    function testBuyerAssetsBoundBlueBalance(uint256 flashloaned) public {
        flashloaned = bound(flashloaned, 1, ALLOCATED - 1);
        morpho.flashLoan(address(underlyingToken), flashloaned, hex"");
    }

    function onMorphoFlashLoan(uint256 assets, bytes calldata) external {
        uint256 expectedBound = ALLOCATED - assets;
        Offer memory offer = _makeBlueBuyOffer(expectedBound + 1);
        bytes32 midnightMarketId = IdLib.toId(offer.market);
        assertEq(
            midnightAdapter.buyerAssetsBound(
                midnightMarketId, offer.market, address(midnightAdapter), offer.callbackData
            ),
            expectedBound,
            "bound"
        );

        bytes32 root = HashLib.hashPriceRatifierV1Offer(offer, address(0));
        vm.prank(allocator);
        priceSubRatifier.setIsRootRatified(address(midnightAdapter), root, true, allocator);
        bytes memory ratifierData =
            abi.encode(address(priceSubRatifier), abi.encode(root, uint256(0), new bytes32[](0), address(0)));
        deal(address(collateralToken), taker, uint256(offer.maxUnits) * 2);
        vm.startPrank(taker);
        collateralToken.approve(address(midnight), type(uint256).max);
        midnight.supplyCollateral(offer.market, 0, uint256(offer.maxUnits) * 2, taker);
        vm.expectRevert(bytes(underlyingTokenType == 1 ? "transfer returned false" : "transfer reverted"));
        midnight.take(offer, ratifierData, offer.maxUnits, taker, taker, address(0), "");
        vm.stopPrank();

        offer = _makeBlueBuyOffer(expectedBound);
        _prepareAndTake(offer);
        assertEq(midnightAdapter.marketData(midnightMarketId).netCredit, expectedBound, "bought the bound");
        assertEq(underlyingToken.balanceOf(address(morpho)), 0, "morpho balance drained before flashloan repay");
    }

    function testBuyerAssetsBoundBlueDonatedShares(uint256 donated) public {
        donated = bound(donated, 1, ALLOCATED);
        deal(address(underlyingToken), otherSupplier, donated);
        vm.prank(otherSupplier);
        morpho.supply(marketParams1, donated, 0, address(adapter), hex"");

        assertGt(
            morpho.expectedSupplyAssets(marketParams1, address(adapter)),
            adapter.expectedSupplyAssets(Id.unwrap(MarketParamsLib.id(marketParams1))),
            "donated shares exceed adapter accounting"
        );

        Offer memory offer = _makeBlueBuyOffer(ALLOCATED + 1);
        bytes32 midnightMarketId = IdLib.toId(offer.market);
        assertEq(
            midnightAdapter.buyerAssetsBound(
                midnightMarketId, offer.market, address(midnightAdapter), offer.callbackData
            ),
            ALLOCATED,
            "bound ignores donated shares"
        );

        bytes32 root = HashLib.hashPriceRatifierV1Offer(offer, address(0));
        vm.prank(allocator);
        priceSubRatifier.setIsRootRatified(address(midnightAdapter), root, true, allocator);
        bytes memory ratifierData =
            abi.encode(address(priceSubRatifier), abi.encode(root, uint256(0), new bytes32[](0), address(0)));
        deal(address(collateralToken), taker, uint256(offer.maxUnits) * 2);
        vm.startPrank(taker);
        collateralToken.approve(address(midnight), type(uint256).max);
        midnight.supplyCollateral(offer.market, 0, uint256(offer.maxUnits) * 2, taker);
        vm.expectRevert(stdError.arithmeticError);
        midnight.take(offer, ratifierData, offer.maxUnits, taker, taker, address(0), "");
        vm.stopPrank();

        offer = _makeBlueBuyOffer(ALLOCATED);
        _prepareAndTake(offer);
        assertEq(midnightAdapter.marketData(midnightMarketId).netCredit, ALLOCATED, "bought the bound");
    }

    function testBuyerAssetsBoundBlueBurnedShares() public {
        bytes32 blueMarketId = Id.unwrap(MarketParamsLib.id(marketParams1));
        _submitAndCall(address(adapter), abi.encodeCall(IMorphoMarketV1AdapterV2.burnShares, (blueMarketId)));

        Offer memory offer = _makeBlueBuyOffer(1);
        assertEq(
            midnightAdapter.buyerAssetsBound(
                IdLib.toId(offer.market), offer.market, address(midnightAdapter), offer.callbackData
            ),
            0,
            "bound is zero after burnShares"
        );
    }

    function testBuyerAssetsBoundBlueDifferentFactory() public {
        MorphoMarketV1AdapterV2Factory otherBlueFactory =
            new MorphoMarketV1AdapterV2Factory(address(morpho), address(irm));
        address otherFactoryBound = deployCode(
            "MidnightAdapterBoundV1.sol:MidnightAdapterBoundV1",
            abi.encode(address(otherBlueFactory), vaultV1AdapterFactory)
        );
        Offer memory offer = _makeBlueBuyOffer(ALLOCATED, otherFactoryBound);
        bytes32 midnightMarketId = IdLib.toId(offer.market);
        assertEq(
            midnightAdapter.buyerAssetsBound(
                midnightMarketId, offer.market, address(midnightAdapter), offer.callbackData
            ),
            type(uint128).max - ALLOCATED,
            "unrecognized blue adapter returns cap headroom"
        );

        _prepareAndTake(offer);
        assertEq(midnightAdapter.marketData(midnightMarketId).netCredit, ALLOCATED, "buy still succeeds");
    }

    function testBuyerAssetsBoundBlueZeroBoundContract() public {
        Offer memory offer = _makeBlueBuyOffer(ALLOCATED, address(0));
        bytes32 midnightMarketId = IdLib.toId(offer.market);
        assertEq(
            midnightAdapter.buyerAssetsBound(
                midnightMarketId, offer.market, address(midnightAdapter), offer.callbackData
            ),
            type(uint256).max,
            "zero bound contract returns max"
        );

        _prepareAndTake(offer);
        assertEq(midnightAdapter.marketData(midnightMarketId).netCredit, ALLOCATED, "buy still succeeds");
    }

    function testBuyerAssetsBoundBlueNonBlueAdapter(address otherAdapter, bytes memory fundingData) public view {
        vm.assume(
            otherAdapter != address(0) && otherAdapter != address(midnightAdapter) && otherAdapter != address(adapter)
        );
        Offer memory offer = _makeBlueBuyOffer(1);
        assertEq(
            midnightAdapter.buyerAssetsBound(
                IdLib.toId(offer.market),
                offer.market,
                address(midnightAdapter),
                abi.encode(otherAdapter, address(boundV1), fundingData)
            ),
            type(uint128).max - ALLOCATED,
            "non-blue adapter returns cap headroom"
        );
    }

    function testBuyerAssetsBoundBlueSharedCollateralCap() public {
        vm.prank(curator);
        vault.decreaseAbsoluteCap(expectedIdData1[1], ALLOCATED);

        Offer memory offer = _makeBlueBuyOffer(ALLOCATED);
        bytes32 midnightMarketId = IdLib.toId(offer.market);
        assertEq(
            midnightAdapter.buyerAssetsBound(
                midnightMarketId, offer.market, address(midnightAdapter), offer.callbackData
            ),
            ALLOCATED,
            "shared collateral cap freed by Blue deallocate"
        );

        _prepareAndTake(offer);
        assertEq(midnightAdapter.marketData(midnightMarketId).netCredit, ALLOCATED, "bought the bound");
    }

    function testBuyerAssetsBoundBlueSharedCollateralCapWithInterest(uint256 elapsed) public {
        elapsed = bound(elapsed, 1 days, 365 days);
        deal(address(underlyingToken), otherSupplier, 10 * ALLOCATED);
        vm.prank(otherSupplier);
        morpho.supply(marketParams1, 10 * ALLOCATED, 0, otherSupplier, hex"");
        _borrowFromBlue(5 * ALLOCATED);
        skip(elapsed);

        uint256 supplyAssets = adapter.expectedSupplyAssets(Id.unwrap(MarketParamsLib.id(marketParams1)));
        assertGt(supplyAssets, ALLOCATED, "interest accrued");

        // Cap below ALLOCATED + interest drift makes any buy exceed the collateral cap.
        vm.prank(curator);
        vault.decreaseAbsoluteCap(expectedIdData1[1], supplyAssets - 1);

        Offer memory offer = _makeBlueBuyOffer(1);
        bytes32 midnightMarketId = IdLib.toId(offer.market);
        assertEq(
            midnightAdapter.buyerAssetsBound(
                midnightMarketId, offer.market, address(midnightAdapter), offer.callbackData
            ),
            0,
            "bound is zero when interest drift exceeds collateral cap"
        );

        bytes32 root = HashLib.hashPriceRatifierV1Offer(offer, address(0));
        vm.prank(allocator);
        priceSubRatifier.setIsRootRatified(address(midnightAdapter), root, true, allocator);
        bytes memory ratifierData =
            abi.encode(address(priceSubRatifier), abi.encode(root, uint256(0), new bytes32[](0), address(0)));
        deal(address(collateralToken), taker, uint256(offer.maxUnits) * 2);
        vm.startPrank(taker);
        collateralToken.approve(address(midnight), type(uint256).max);
        midnight.supplyCollateral(offer.market, 0, uint256(offer.maxUnits) * 2, taker);
        vm.expectRevert(ErrorsLib.AbsoluteCapExceeded.selector);
        midnight.take(offer, ratifierData, offer.maxUnits, taker, taker, address(0), "");
        vm.stopPrank();

        // Raising collateral cap to supplyAssets allows buying up to supplyAssets.
        increaseAbsoluteCap(expectedIdData1[1], supplyAssets);
        offer = _makeBlueBuyOffer(supplyAssets);
        assertEq(
            midnightAdapter.buyerAssetsBound(
                midnightMarketId, offer.market, address(midnightAdapter), offer.callbackData
            ),
            supplyAssets,
            "bound equals supplyAssets once cap covers interest drift"
        );
        _prepareAndTake(offer);
        assertEq(midnightAdapter.marketData(midnightMarketId).netCredit, supplyAssets, "bought the bound");
    }

    function testBuyerAssetsBoundBlueTighterMidnightCap(uint256 cap) public {
        cap = bound(cap, 1, ALLOCATED - 1);
        bytes memory adapterIdData = abi.encode("this", address(midnightAdapter));
        vm.prank(curator);
        vault.decreaseAbsoluteCap(adapterIdData, cap);

        Offer memory offer = _makeBlueBuyOffer(cap + 1);
        bytes32 midnightMarketId = IdLib.toId(offer.market);
        assertEq(
            midnightAdapter.buyerAssetsBound(
                midnightMarketId, offer.market, address(midnightAdapter), offer.callbackData
            ),
            cap,
            "bound limited by Midnight adapter cap"
        );

        bytes32 root = HashLib.hashPriceRatifierV1Offer(offer, address(0));
        vm.prank(allocator);
        priceSubRatifier.setIsRootRatified(address(midnightAdapter), root, true, allocator);
        bytes memory ratifierData =
            abi.encode(address(priceSubRatifier), abi.encode(root, uint256(0), new bytes32[](0), address(0)));
        deal(address(collateralToken), taker, uint256(offer.maxUnits) * 2);
        vm.startPrank(taker);
        collateralToken.approve(address(midnight), type(uint256).max);
        midnight.supplyCollateral(offer.market, 0, uint256(offer.maxUnits) * 2, taker);
        vm.expectRevert(ErrorsLib.AbsoluteCapExceeded.selector);
        midnight.take(offer, ratifierData, offer.maxUnits, taker, taker, address(0), "");
        vm.stopPrank();

        offer = _makeBlueBuyOffer(cap);
        _prepareAndTake(offer);
        assertEq(midnightAdapter.marketData(midnightMarketId).netCredit, cap, "bought the bound");
    }

    function testBuyerAssetsBoundBlueMalformedData() public {
        Offer memory offer = _makeBlueBuyOffer(1);
        vm.expectRevert();
        midnightAdapter.buyerAssetsBound(
            IdLib.toId(offer.market),
            offer.market,
            address(midnightAdapter),
            abi.encode(address(adapter), address(boundV1), hex"")
        );
    }
}
