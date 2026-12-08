// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity ^0.8.0;

import "../integration/MorphoMarketV1IntegrationTest.sol";
import {MorphoMarketV1AdapterV2Bound} from "../../src/periphery/bounds/MorphoMarketV1AdapterV2Bound.sol";
import {IMorphoMarketV1AdapterV2Bound} from "../../src/periphery/bounds/interfaces/IMorphoMarketV1AdapterV2Bound.sol";

contract MorphoMarketV1AdapterV2BoundTest is MorphoMarketV1IntegrationTest {
    IMorphoMarketV1AdapterV2Bound internal boundContract;
    address internal immutable borrower = makeAddr("borrower");
    address internal immutable otherSupplier = makeAddr("otherSupplier");

    uint256 internal constant ALLOCATED = 1e18;

    function setUp() public override {
        super.setUp();
        boundContract = new MorphoMarketV1AdapterV2Bound();

        vault.deposit(ALLOCATED, address(this));
        vm.prank(allocator);
        vault.allocate(address(adapter), abi.encode(marketParams1), ALLOCATED);
    }

    function borrow(uint256 assets) internal {
        deal(address(collateralToken), borrower, type(uint256).max);
        vm.startPrank(borrower);
        collateralToken.approve(address(morpho), type(uint256).max);
        morpho.supplyCollateral(marketParams1, 2 * assets, borrower, hex"");
        morpho.borrow(marketParams1, assets, 0, borrower, borrower);
        vm.stopPrank();
    }

    function testBuyerAssetsBoundSupplyAssets(uint256 borrowed, uint256 elapsed) public {
        borrowed = bound(borrowed, 1, 5 * ALLOCATED);
        elapsed = bound(elapsed, 0, 365 days);
        deal(address(underlyingToken), otherSupplier, 10 * ALLOCATED);
        vm.startPrank(otherSupplier);
        underlyingToken.approve(address(morpho), type(uint256).max);
        morpho.supply(marketParams1, 10 * ALLOCATED, 0, otherSupplier, hex"");
        vm.stopPrank();
        borrow(borrowed);
        skip(elapsed);

        uint256 supplyAssets = adapter.expectedSupplyAssets(Id.unwrap(MarketParamsLib.id(marketParams1)));
        assertGe(supplyAssets, ALLOCATED, "supply assets");
        assertEq(boundContract.buyerAssetsBound(address(adapter), marketParams1), supplyAssets, "bound");

        vm.prank(allocator);
        vm.expectRevert(stdError.arithmeticError);
        vault.deallocate(address(adapter), abi.encode(marketParams1), supplyAssets + 1);

        vm.prank(allocator);
        vault.deallocate(address(adapter), abi.encode(marketParams1), supplyAssets);
        assertEq(vault.allocation(expectedIds1[2]), 0, "allocation");
    }

    function testBuyerAssetsBoundLiquidity(uint256 borrowed, uint256 elapsed) public {
        borrowed = bound(borrowed, 1, ALLOCATED);
        elapsed = bound(elapsed, 0, 30 days);
        borrow(borrowed);
        skip(elapsed);

        assertEq(boundContract.buyerAssetsBound(address(adapter), marketParams1), ALLOCATED - borrowed, "bound");

        vm.prank(allocator);
        vm.expectRevert("insufficient liquidity");
        vault.deallocate(address(adapter), abi.encode(marketParams1), ALLOCATED - borrowed + 1);

        vm.prank(allocator);
        vault.deallocate(address(adapter), abi.encode(marketParams1), ALLOCATED - borrowed);
        assertEq(underlyingToken.balanceOf(address(morpho)), 0, "liquidity");
    }

    function testBuyerAssetsBoundBalance(uint256 balance) public {
        balance = bound(balance, 0, ALLOCATED - 1);
        deal(address(underlyingToken), address(morpho), balance);

        assertEq(boundContract.buyerAssetsBound(address(adapter), marketParams1), balance, "bound");

        vm.prank(allocator);
        vm.expectRevert(bytes(underlyingTokenType == 1 ? "transfer returned false" : "transfer reverted"));
        vault.deallocate(address(adapter), abi.encode(marketParams1), balance + 1);

        vm.prank(allocator);
        vault.deallocate(address(adapter), abi.encode(marketParams1), balance);
        assertEq(underlyingToken.balanceOf(address(morpho)), 0, "balance");
    }
}
