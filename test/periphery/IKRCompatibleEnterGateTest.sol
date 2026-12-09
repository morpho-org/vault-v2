// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity ^0.8.0;

import {Test} from "../../lib/forge-std/src/Test.sol";
import {IEnterSubGate} from "../../src/adapters/midnight/gates/interfaces/IEnterSubGate.sol";
import {IWhitelistEnterSubGate} from "../../src/adapters/midnight/gates/interfaces/IWhitelistEnterSubGate.sol";
import {IKRCompatibleEnterGate} from "../../src/adapters/midnight/gates/IKRCompatibleEnterGate.sol";
import {IIKRCompatibleEnterGate} from "../../src/adapters/midnight/gates/interfaces/IIKRCompatibleEnterGate.sol";
import {MidnightAdapterFactoryMock} from "../mocks/MidnightAdapterFactoryMock.sol";

/// forge-config: default.isolate = false
contract IKRCompatibleEnterGateTest is Test {
    IWhitelistEnterSubGate internal subGate;
    MidnightAdapterFactoryMock internal adapterFactory;
    IKRCompatibleEnterGate internal wrapper;
    address internal creditRoleSetter = makeAddr("creditRoleSetter");
    address internal debtRoleSetter = makeAddr("debtRoleSetter");
    address internal adapter = makeAddr("adapter");
    address internal depositor = makeAddr("depositor");
    address internal recipient = makeAddr("recipient");

    function setUp() public {
        vm.setEvmVersion("osaka");
        subGate = IWhitelistEnterSubGate(
            deployCode(
                "WhitelistEnterSubGate.sol:WhitelistEnterSubGate:default", abi.encode(creditRoleSetter, debtRoleSetter)
            )
        );
        vm.prank(creditRoleSetter);
        subGate.setIsWhitelister(true, address(this), true);
        vm.prank(debtRoleSetter);
        subGate.setIsWhitelister(false, address(this), true);
        adapterFactory = new MidnightAdapterFactoryMock();
        adapterFactory.setIsCreated(adapter, true);
        wrapper = new IKRCompatibleEnterGate(address(subGate), true, false, false);
        vm.prank(creditRoleSetter);
        wrapper.addAdmitterFactory(address(adapterFactory));
    }

    function testConstructor() public view {
        assertTrue(wrapper.admitEnabled());
        assertFalse(wrapper.creditOpen());
        assertFalse(wrapper.debtOpen());
        assertEq(wrapper.subGate(), address(subGate));
        assertEq(wrapper.roleSetter(), creditRoleSetter);
        assertTrue(wrapper.admitterFactory(address(adapterFactory)));
    }

    function testConstructorFlags(bool admitEnabled, bool creditOpen, bool debtOpen) public {
        if (creditOpen && !admitEnabled) {
            vm.expectRevert(IIKRCompatibleEnterGate.AdmitDisabledWithCreditOpen.selector);
            new IKRCompatibleEnterGate(address(subGate), admitEnabled, creditOpen, debtOpen);
            return;
        }
        IKRCompatibleEnterGate gate = new IKRCompatibleEnterGate(address(subGate), admitEnabled, creditOpen, debtOpen);
        assertEq(gate.subGate(), address(subGate));
        assertEq(gate.admitEnabled(), admitEnabled);
        assertEq(gate.creditOpen(), creditOpen);
        assertEq(gate.debtOpen(), debtOpen);
        assertFalse(gate.admitterFactory(address(adapterFactory)));
        assertEq(gate.canAdmit(adapter, address(adapterFactory)), creditOpen);
    }

    function testAdmitDisabledEvenWithRegisteredFactory(address user) public {
        IKRCompatibleEnterGate disabled = new IKRCompatibleEnterGate(address(subGate), false, false, false);
        vm.prank(creditRoleSetter);
        disabled.addAdmitterFactory(address(adapterFactory));
        assertTrue(disabled.admitterFactory(address(adapterFactory)));

        vm.expectRevert(IIKRCompatibleEnterGate.AdmitDisabled.selector);
        vm.prank(adapter);
        disabled.admit(user, address(adapterFactory));
        assertFalse(disabled.canIncreaseCredit(user));
    }

    function testDisabledAdmissionPreservesSubGatePermissions() public {
        IKRCompatibleEnterGate disabled = new IKRCompatibleEnterGate(address(subGate), false, false, false);
        subGate.setIsWhitelisted(true, depositor, true);
        subGate.setIsWhitelisted(false, depositor, true);
        assertTrue(disabled.canIncreaseCredit(depositor));
        assertTrue(disabled.canIncreaseDebt(depositor));
        assertFalse(disabled.canIncreaseCredit(recipient));
        assertFalse(disabled.canIncreaseDebt(recipient));
    }

    function testAddAdmitterFactory(address factory) public {
        vm.expectEmit();
        emit IIKRCompatibleEnterGate.AddAdmitterFactory(factory);
        vm.prank(creditRoleSetter);
        wrapper.addAdmitterFactory(factory);
        assertTrue(wrapper.admitterFactory(factory));
        assertTrue(wrapper.admitterFactory(address(adapterFactory)));
    }

    function testAddAdmitterFactoryRequiresCreditRoleSetter(address caller) public {
        vm.assume(caller != creditRoleSetter);
        vm.expectRevert(IIKRCompatibleEnterGate.Unauthorized.selector);
        vm.prank(caller);
        wrapper.addAdmitterFactory(makeAddr("otherFactory"));
    }

    function testAdmit() public {
        assertFalse(wrapper.canIncreaseCredit(depositor));
        vm.prank(adapter);
        wrapper.admit(depositor, address(adapterFactory));
        assertTrue(wrapper.canIncreaseCredit(depositor));
        assertFalse(wrapper.canIncreaseCredit(recipient));
    }

    function testAdmitEmitsEvent() public {
        vm.expectEmit();
        emit IIKRCompatibleEnterGate.Admit(adapter, depositor, address(adapterFactory));
        vm.prank(adapter);
        wrapper.admit(depositor, address(adapterFactory));
    }

    function testEmptyAdmissionDoesNotAdmitZeroAddress() public {
        assertFalse(wrapper.canIncreaseCredit(address(0)));
        vm.prank(adapter);
        wrapper.admit(depositor, address(adapterFactory));
        assertFalse(wrapper.canIncreaseCredit(address(0)));
        wrapper.unadmit();
        assertFalse(wrapper.canIncreaseCredit(address(0)));
    }

    function testAdmitRequiresAllowedFactory() public {
        MidnightAdapterFactoryMock otherFactory = new MidnightAdapterFactoryMock();
        otherFactory.setIsCreated(adapter, true);
        vm.expectRevert(IIKRCompatibleEnterGate.Unauthorized.selector);
        vm.prank(adapter);
        wrapper.admit(depositor, address(otherFactory));
        assertFalse(wrapper.canIncreaseCredit(depositor));
    }

    function testAdmitRequiresFactoryMembership(address caller) public {
        vm.assume(caller != adapter);
        vm.expectRevert(IIKRCompatibleEnterGate.Unauthorized.selector);
        vm.prank(caller);
        wrapper.admit(depositor, address(adapterFactory));
        assertFalse(wrapper.canIncreaseCredit(depositor));
    }

    function testAdmissionReplacesPreviousBuyer() public {
        vm.startPrank(adapter);
        wrapper.admit(depositor, address(adapterFactory));
        wrapper.admit(recipient, address(adapterFactory));
        vm.stopPrank();
        assertFalse(wrapper.canIncreaseCredit(depositor));
        assertTrue(wrapper.canIncreaseCredit(recipient));
    }

    function testUnadmit(address caller) public {
        vm.prank(adapter);
        wrapper.admit(depositor, address(adapterFactory));
        vm.prank(caller);
        wrapper.unadmit();
        assertFalse(wrapper.canIncreaseCredit(depositor));
    }

    /// forge-config: default.isolate = true
    function testAuthorizationClearedAfterTransaction() public {
        this.admitAndCheckUser();
        assertFalse(wrapper.canIncreaseCredit(depositor));
    }

    function admitAndCheckUser() external {
        vm.prank(adapter);
        wrapper.admit(depositor, address(adapterFactory));
        assertTrue(wrapper.canIncreaseCredit(depositor));
    }

    function testAuthorizationRevertsWithCaller() public {
        vm.expectRevert(bytes("reverted"));
        this.admitAndRevert();
        assertFalse(wrapper.canIncreaseCredit(depositor));
    }

    function admitAndRevert() external {
        vm.prank(adapter);
        wrapper.admit(depositor, address(adapterFactory));
        revert("reverted");
    }

    function testAdmittedCreditBypassesSubGate() public {
        vm.mockCallRevert(
            address(subGate), abi.encodeCall(IEnterSubGate.creditIncreaseAllowed, (depositor)), "gate reverted"
        );
        vm.prank(adapter);
        wrapper.admit(depositor, address(adapterFactory));
        assertTrue(wrapper.canIncreaseCredit(depositor));
    }

    function testCreditForwarded(address account, bool allowed) public {
        vm.assume(account != address(0));
        subGate.setIsWhitelisted(true, account, allowed);
        subGate.setIsWhitelisted(false, account, !allowed);
        vm.expectCall(address(subGate), abi.encodeCall(IEnterSubGate.creditIncreaseAllowed, (account)));
        assertEq(wrapper.canIncreaseCredit(account), allowed);
    }

    function testCreditBubblesSubGateRevert() public {
        vm.mockCallRevert(
            address(subGate), abi.encodeCall(IEnterSubGate.creditIncreaseAllowed, (depositor)), "gate reverted"
        );
        vm.expectRevert(bytes("gate reverted"));
        wrapper.canIncreaseCredit(depositor);
    }

    function testDebtForwarded(address account, bool allowed) public {
        vm.prank(adapter);
        wrapper.admit(account, address(adapterFactory));
        subGate.setIsWhitelisted(false, account, allowed);
        subGate.setIsWhitelisted(true, account, !allowed);
        vm.expectCall(address(subGate), abi.encodeCall(IEnterSubGate.debtIncreaseAllowed, (account)));
        assertEq(wrapper.canIncreaseDebt(account), allowed);
    }

    function testDebtBubblesSubGateRevert() public {
        vm.prank(adapter);
        wrapper.admit(depositor, address(adapterFactory));
        vm.mockCallRevert(
            address(subGate), abi.encodeCall(IEnterSubGate.debtIncreaseAllowed, (depositor)), "gate reverted"
        );
        vm.expectRevert(bytes("gate reverted"));
        wrapper.canIncreaseDebt(depositor);
    }

    function testSharedSubGateSharesWhitelist() public {
        IKRCompatibleEnterGate otherWrapper = new IKRCompatibleEnterGate(address(subGate), true, false, false);
        subGate.setIsWhitelisted(true, depositor, true);
        subGate.setIsWhitelisted(false, recipient, true);
        assertTrue(wrapper.canIncreaseCredit(depositor));
        assertTrue(otherWrapper.canIncreaseCredit(depositor));
        assertFalse(wrapper.canIncreaseDebt(depositor));
        assertFalse(otherWrapper.canIncreaseDebt(depositor));
        assertTrue(wrapper.canIncreaseDebt(recipient));
        assertTrue(otherWrapper.canIncreaseDebt(recipient));
    }

    function testSharedSubGateKeepsAdmissionsAndFactoriesSeparate() public {
        IKRCompatibleEnterGate otherWrapper = new IKRCompatibleEnterGate(address(subGate), true, false, false);
        assertFalse(otherWrapper.admitterFactory(address(adapterFactory)));
        vm.expectRevert(IIKRCompatibleEnterGate.Unauthorized.selector);
        vm.prank(adapter);
        otherWrapper.admit(depositor, address(adapterFactory));

        vm.prank(adapter);
        wrapper.admit(depositor, address(adapterFactory));
        assertTrue(wrapper.canIncreaseCredit(depositor));
        assertFalse(otherWrapper.canIncreaseCredit(depositor));

        vm.prank(creditRoleSetter);
        otherWrapper.addAdmitterFactory(address(adapterFactory));
        vm.prank(adapter);
        otherWrapper.admit(recipient, address(adapterFactory));
        assertTrue(wrapper.canIncreaseCredit(depositor));
        assertFalse(wrapper.canIncreaseCredit(recipient));
        assertFalse(otherWrapper.canIncreaseCredit(depositor));
        assertTrue(otherWrapper.canIncreaseCredit(recipient));

        wrapper.unadmit();
        assertFalse(wrapper.canIncreaseCredit(depositor));
        assertTrue(otherWrapper.canIncreaseCredit(recipient));
    }

    function testSharedSubGateRoleSetterChangesForBothWrappers() public {
        IKRCompatibleEnterGate otherWrapper = new IKRCompatibleEnterGate(address(subGate), true, false, false);
        address newRoleSetter = makeAddr("newRoleSetter");
        vm.prank(creditRoleSetter);
        subGate.setRoleSetter(true, newRoleSetter);
        assertEq(wrapper.roleSetter(), newRoleSetter);
        assertEq(otherWrapper.roleSetter(), newRoleSetter);

        vm.expectRevert(IIKRCompatibleEnterGate.Unauthorized.selector);
        vm.prank(creditRoleSetter);
        otherWrapper.addAdmitterFactory(address(adapterFactory));
        vm.prank(newRoleSetter);
        otherWrapper.addAdmitterFactory(address(adapterFactory));
        assertTrue(wrapper.admitterFactory(address(adapterFactory)), "existing registration remains");
        assertTrue(otherWrapper.admitterFactory(address(adapterFactory)));
    }

    function testOpenCreditSideLetsAnyoneIn(address account, address other) public {
        vm.assume(account != other);
        IKRCompatibleEnterGate openCredit = new IKRCompatibleEnterGate(address(subGate), true, true, false);
        subGate.setIsWhitelisted(false, account, true);

        assertTrue(openCredit.canIncreaseCredit(account));
        assertTrue(openCredit.canIncreaseCredit(other));
        assertTrue(openCredit.canIncreaseCredit(address(0)));
        // The debt side still honors the subgate whitelist.
        assertTrue(openCredit.canIncreaseDebt(account));
        assertFalse(openCredit.canIncreaseDebt(other));
    }

    function testOpenDebtSideLetsAnyoneIn(bool admitEnabled, address account, address other) public {
        vm.assume(account != other);
        IKRCompatibleEnterGate openDebt = new IKRCompatibleEnterGate(address(subGate), admitEnabled, false, true);
        subGate.setIsWhitelisted(true, account, true);

        assertTrue(openDebt.canIncreaseDebt(account));
        assertTrue(openDebt.canIncreaseDebt(other));
        assertTrue(openDebt.canIncreaseDebt(address(0)));
        // The credit side still honors the subgate whitelist.
        assertTrue(openDebt.canIncreaseCredit(account));
        assertFalse(openDebt.canIncreaseCredit(other));
    }

    function testOpenSideIgnoresSubGateWhitelist(bool creditSide, address account, bool whitelisted) public {
        IKRCompatibleEnterGate openGate =
            new IKRCompatibleEnterGate(address(subGate), creditSide, creditSide, !creditSide);
        subGate.setIsWhitelisted(creditSide, account, whitelisted);
        assertTrue(creditSide ? openGate.canIncreaseCredit(account) : openGate.canIncreaseDebt(account));
    }

    function testOpenSideBypassesRevertingSubGate(bool creditSide, address account) public {
        IKRCompatibleEnterGate openGate =
            new IKRCompatibleEnterGate(address(subGate), creditSide, creditSide, !creditSide);
        vm.mockCallRevert(
            address(subGate), abi.encodeCall(IEnterSubGate.creditIncreaseAllowed, (account)), "gate reverted"
        );
        vm.mockCallRevert(
            address(subGate), abi.encodeCall(IEnterSubGate.debtIncreaseAllowed, (account)), "gate reverted"
        );
        if (creditSide) {
            assertTrue(openGate.canIncreaseCredit(account));
            vm.expectRevert(bytes("gate reverted"));
            openGate.canIncreaseDebt(account);
        } else {
            assertTrue(openGate.canIncreaseDebt(account));
            vm.expectRevert(bytes("gate reverted"));
            openGate.canIncreaseCredit(account);
        }
    }

    function testSharedSubGateDifferentOpenSides(bool creditOpen1, bool debtOpen1, bool creditOpen2, bool debtOpen2)
        public
    {
        IKRCompatibleEnterGate first = new IKRCompatibleEnterGate(address(subGate), true, creditOpen1, debtOpen1);
        IKRCompatibleEnterGate second = new IKRCompatibleEnterGate(address(subGate), true, creditOpen2, debtOpen2);
        assertEq(first.canIncreaseCredit(depositor), creditOpen1);
        assertEq(second.canIncreaseCredit(depositor), creditOpen2);
        assertEq(first.canIncreaseDebt(depositor), debtOpen1);
        assertEq(second.canIncreaseDebt(depositor), debtOpen2);
    }

    function testCanAdmit(bool admitEnabled, bool creditOpen, bool debtOpen, bool registered, bool created) public {
        vm.assume(!creditOpen || admitEnabled);
        MidnightAdapterFactoryMock otherFactory = new MidnightAdapterFactoryMock();
        if (created) otherFactory.setIsCreated(adapter, true);
        IKRCompatibleEnterGate gate = new IKRCompatibleEnterGate(address(subGate), admitEnabled, creditOpen, debtOpen);
        if (registered) {
            vm.prank(creditRoleSetter);
            gate.addAdmitterFactory(address(otherFactory));
        }
        assertEq(gate.admitterFactory(address(otherFactory)), registered);
        assertEq(gate.canAdmit(adapter, address(otherFactory)), creditOpen || (admitEnabled && registered && created));
    }

    function testAdmitIsNoopWhenCreditOpen(address caller, address user, address factory) public {
        IKRCompatibleEnterGate openCredit = new IKRCompatibleEnterGate(address(subGate), true, true, false);
        vm.recordLogs();
        vm.prank(caller);
        openCredit.admit(user, factory);
        assertEq(vm.getRecordedLogs().length, 0);
        assertTrue(openCredit.canIncreaseCredit(user));
    }
}
