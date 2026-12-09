// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity ^0.8.0;

import {Test} from "../../lib/forge-std/src/Test.sol";
import {WhitelistEnterSubGate} from "../../src/adapters/midnight/gates/WhitelistEnterSubGate.sol";
import {WhitelistEnterSubGateFactory} from "../../src/adapters/midnight/gates/WhitelistEnterSubGateFactory.sol";
import {
    IWhitelistEnterSubGateFactory
} from "../../src/adapters/midnight/gates/interfaces/IWhitelistEnterSubGateFactory.sol";

contract WhitelistEnterSubGateFactoryTest is Test {
    WhitelistEnterSubGateFactory internal factory;
    address internal caller = makeAddr("caller");
    address internal creditRoleSetter = makeAddr("creditRoleSetter");
    address internal debtRoleSetter = makeAddr("debtRoleSetter");

    function setUp() public {
        factory = new WhitelistEnterSubGateFactory();
    }

    function _expectedGate(address _creditRoleSetter, address _debtRoleSetter, bytes32 preSalt, address _caller)
        internal
        view
        returns (address)
    {
        // forge-lint: disable-next-item(encode-packed-collision)
        bytes32 initCodeHash = keccak256(
            abi.encodePacked(type(WhitelistEnterSubGate).creationCode, abi.encode(_creditRoleSetter, _debtRoleSetter))
        );
        return vm.computeCreate2Address(keccak256(abi.encode(preSalt, _caller)), initCodeHash, address(factory));
    }

    function testCreateWhitelistEnterSubGate(address _creditRoleSetter, address _debtRoleSetter, bytes32 preSalt)
        public
    {
        address expected = _expectedGate(_creditRoleSetter, _debtRoleSetter, preSalt, caller);
        assertFalse(factory.isCreated(expected));

        vm.expectEmit();
        emit IWhitelistEnterSubGateFactory.CreateWhitelistEnterSubGate(
            caller, expected, _creditRoleSetter, _debtRoleSetter, preSalt
        );
        vm.prank(caller);
        address gateAddress = factory.createWhitelistEnterSubGate(_creditRoleSetter, _debtRoleSetter, preSalt);

        assertEq(gateAddress, expected);
        assertTrue(factory.isCreated(gateAddress));
        WhitelistEnterSubGate gate = WhitelistEnterSubGate(gateAddress);
        assertEq(gate.roleSetter(true), _creditRoleSetter);
        assertEq(gate.roleSetter(false), _debtRoleSetter);
    }

    function testCreateWhitelistEnterSubGateSamePreSaltReverts(bytes32 preSalt) public {
        factory.createWhitelistEnterSubGate(creditRoleSetter, debtRoleSetter, preSalt);

        vm.expectRevert();
        factory.createWhitelistEnterSubGate(creditRoleSetter, debtRoleSetter, preSalt);
    }

    function testCreateWhitelistEnterSubGateDifferentCallers(bytes32 preSalt, address caller1, address caller2) public {
        vm.assume(caller1 != caller2);

        vm.prank(caller1);
        address gate1 = factory.createWhitelistEnterSubGate(creditRoleSetter, debtRoleSetter, preSalt);
        vm.prank(caller2);
        address gate2 = factory.createWhitelistEnterSubGate(creditRoleSetter, debtRoleSetter, preSalt);

        assertEq(gate1, _expectedGate(creditRoleSetter, debtRoleSetter, preSalt, caller1));
        assertEq(gate2, _expectedGate(creditRoleSetter, debtRoleSetter, preSalt, caller2));
        assertTrue(gate1 != gate2);
        assertTrue(factory.isCreated(gate1));
        assertTrue(factory.isCreated(gate2));
    }

    function testCreateWhitelistEnterSubGateDifferentPreSalts(bytes32 preSalt1, bytes32 preSalt2) public {
        vm.assume(preSalt1 != preSalt2);

        address gate1 = factory.createWhitelistEnterSubGate(creditRoleSetter, debtRoleSetter, preSalt1);
        address gate2 = factory.createWhitelistEnterSubGate(creditRoleSetter, debtRoleSetter, preSalt2);

        assertTrue(gate1 != gate2);
        assertTrue(factory.isCreated(gate1));
        assertTrue(factory.isCreated(gate2));
        assertEq(gate1, _expectedGate(creditRoleSetter, debtRoleSetter, preSalt1, address(this)));
        assertEq(gate2, _expectedGate(creditRoleSetter, debtRoleSetter, preSalt2, address(this)));
    }

    function testCreateWhitelistEnterSubGateDifferentArgs(bytes32 preSalt) public {
        address otherCreditRoleSetter = makeAddr("otherCreditRoleSetter");
        address otherDebtRoleSetter = makeAddr("otherDebtRoleSetter");
        address gate1 = factory.createWhitelistEnterSubGate(creditRoleSetter, debtRoleSetter, preSalt);
        address gate2 = factory.createWhitelistEnterSubGate(otherCreditRoleSetter, debtRoleSetter, preSalt);
        address gate3 = factory.createWhitelistEnterSubGate(creditRoleSetter, otherDebtRoleSetter, preSalt);

        assertTrue(gate1 != gate2);
        assertTrue(gate1 != gate3);
        assertTrue(gate2 != gate3);
        assertTrue(factory.isCreated(gate1));
        assertTrue(factory.isCreated(gate2));
        assertTrue(factory.isCreated(gate3));
        assertEq(gate1, _expectedGate(creditRoleSetter, debtRoleSetter, preSalt, address(this)));
        assertEq(gate2, _expectedGate(otherCreditRoleSetter, debtRoleSetter, preSalt, address(this)));
        assertEq(gate3, _expectedGate(creditRoleSetter, otherDebtRoleSetter, preSalt, address(this)));
    }

    function testIsCreatedFalseForUnknownAddress(address account) public view {
        assertFalse(factory.isCreated(account));
    }
}
