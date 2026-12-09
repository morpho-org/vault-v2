// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity ^0.8.0;

import {Test} from "../../lib/forge-std/src/Test.sol";
import {Vm} from "../../lib/forge-std/src/Vm.sol";
import {IKRCompatibleEnterGate} from "../../src/adapters/midnight/gates/IKRCompatibleEnterGate.sol";
import {IIKRCompatibleEnterGate} from "../../src/adapters/midnight/gates/interfaces/IIKRCompatibleEnterGate.sol";
import {IKRCompatibleEnterGateFactory} from "../../src/adapters/midnight/gates/IKRCompatibleEnterGateFactory.sol";
import {IEnterGateFactory} from "../../src/adapters/midnight/gates/interfaces/IEnterGateFactory.sol";

contract IKRCompatibleEnterGateFactoryTest is Test {
    IKRCompatibleEnterGateFactory internal factory;
    address internal gate = makeAddr("gate");
    address internal adapterFactory = makeAddr("adapterFactory");

    function setUp() public {
        factory = new IKRCompatibleEnterGateFactory();
    }

    function testCreateIKRCompatibleEnterGate(
        address caller,
        address forwardedGate,
        bool enabled,
        bool creditOpen,
        bool debtOpen
    ) public {
        vm.assume(!creditOpen || enabled);
        bytes32 preSalt = bytes32(0);
        bytes32 salt = keccak256(abi.encode(preSalt, caller));
        bytes32 initCodeHash = keccak256(
            abi.encodePacked(
                type(IKRCompatibleEnterGate).creationCode, abi.encode(forwardedGate, enabled, creditOpen, debtOpen)
            )
        );
        address expected = vm.computeCreate2Address(salt, initCodeHash, address(factory));
        vm.recordLogs();
        vm.prank(caller);
        address created = factory.createIKRCompatibleEnterGate(forwardedGate, enabled, creditOpen, debtOpen, preSalt);

        assertEq(created, expected);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 1);
        assertEq(logs[0].emitter, address(factory));
        assertEq(
            logs[0].topics[0], keccak256("CreateIKRCompatibleEnterGate(address,address,address,bool,bool,bool,bytes32)")
        );
        assertEq(logs[0].topics[1], bytes32(uint256(uint160(caller))));
        assertEq(logs[0].topics[2], bytes32(uint256(uint160(created))));
        assertEq(logs[0].topics[3], bytes32(uint256(uint160(forwardedGate))));
        assertEq(logs[0].data.length, 128);
        (bool emittedEnabled, bool emittedCreditOpen, bool emittedDebtOpen, bytes32 emittedPreSalt) =
            abi.decode(logs[0].data, (bool, bool, bool, bytes32));
        assertEq(emittedEnabled, enabled);
        assertEq(emittedCreditOpen, creditOpen);
        assertEq(emittedDebtOpen, debtOpen);
        assertEq(emittedPreSalt, preSalt);
        assertEq(IKRCompatibleEnterGate(created).admitEnabled(), enabled);
        assertEq(IKRCompatibleEnterGate(created).creditOpen(), creditOpen);
        assertEq(IKRCompatibleEnterGate(created).debtOpen(), debtOpen);
        assertTrue(IEnterGateFactory(address(factory)).isCreated(created));
        assertEq(IKRCompatibleEnterGate(created).subGate(), forwardedGate);
        assertFalse(IKRCompatibleEnterGate(created).admitterFactory(adapterFactory));
        assertEq(IKRCompatibleEnterGate(created).canAdmit(makeAddr("adapter"), adapterFactory), creditOpen);
    }

    function testCreateIKRCompatibleEnterGateRevertsWhenCreditOpenAndAdmitDisabled(bool debtOpen) public {
        vm.expectRevert(IIKRCompatibleEnterGate.AdmitDisabledWithCreditOpen.selector);
        factory.createIKRCompatibleEnterGate(gate, false, true, debtOpen, bytes32(0));
    }

    function testCreateMultipleGatesWithDifferentSalts() public {
        bytes32 firstPreSalt = bytes32(0);
        bytes32 secondPreSalt = bytes32(uint256(1));
        address first = factory.createIKRCompatibleEnterGate(gate, true, false, false, firstPreSalt);
        address second = factory.createIKRCompatibleEnterGate(gate, true, false, false, secondPreSalt);

        assertNotEq(first, second);
        assertTrue(factory.isCreated(first));
        assertTrue(factory.isCreated(second));
    }

    function testSamePreSaltFromDifferentCallersCreatesDifferentGates() public {
        bytes32 preSalt = bytes32(0);
        address first = factory.createIKRCompatibleEnterGate(gate, true, false, false, preSalt);

        address otherCaller = makeAddr("other");
        vm.prank(otherCaller);
        address second = factory.createIKRCompatibleEnterGate(gate, true, false, false, preSalt);

        assertNotEq(first, second);
        assertTrue(factory.isCreated(first));
        assertTrue(factory.isCreated(second));
    }

    function testDifferentOpenFlagsCreateDifferentGates() public {
        bytes32 preSalt = bytes32(0);
        address gate1 = factory.createIKRCompatibleEnterGate(gate, true, false, false, preSalt);
        address gate2 = factory.createIKRCompatibleEnterGate(gate, true, true, false, preSalt);
        address gate3 = factory.createIKRCompatibleEnterGate(gate, true, false, true, preSalt);

        assertNotEq(gate1, gate2);
        assertNotEq(gate1, gate3);
        assertNotEq(gate2, gate3);
        assertTrue(factory.isCreated(gate1));
        assertTrue(factory.isCreated(gate2));
        assertTrue(factory.isCreated(gate3));
    }

    function testIsCreatedRejectsUnregisteredGates() public {
        address direct = address(new IKRCompatibleEnterGate(gate, true, false, false));
        IKRCompatibleEnterGateFactory otherFactory = new IKRCompatibleEnterGateFactory();
        address other = otherFactory.createIKRCompatibleEnterGate(gate, true, false, false, bytes32(0));

        assertFalse(factory.isCreated(address(0)));
        assertFalse(factory.isCreated(gate));
        assertFalse(factory.isCreated(direct));
        assertFalse(factory.isCreated(other));
        assertTrue(otherFactory.isCreated(other));
    }
}
