// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity 0.8.37;

import {IEnterSubGate} from "./interfaces/IEnterSubGate.sol";
import {IMidnightAdapterFactory} from "../interfaces/IMidnightAdapterFactory.sol";
import {IIKRCompatibleEnterGate} from "./interfaces/IIKRCompatibleEnterGate.sol";

/// @dev Uses a subgate and allows temporary admission to increase credit during forceDeallocate.
/// @dev Any market, on any Midnight, can use this gate as its enterGate. The subgate's permissions apply to all of them.
/// @dev A side can be made open at deployment, letting any account enter on that side (forever).
/// @dev The credit-side roleSetter of the subgate permanently registers adapter factories. The gate checks that the caller was deployed by a registered factory.
/// @dev An adapter created for a fake vault can admit any account because the fake vault controls the share balance check, but the adapter cannot sell credit it does not hold.
/// @dev Registered adapter factories must always return true to isCreated on adapters they deployed, and their adapters must behave correctly. Otherwise, non-whitelisted accounts can bypass the subgate, or in-kind redemptions can be blocked even when admitEnabled is true.
/// @dev Adapters deployed by registered factories must not, directly or indirectly, authorize on any Midnight any other account that can call admit on this gate.
contract IKRCompatibleEnterGate is IIKRCompatibleEnterGate {
    address public immutable subGate;
    /// @dev Immutable so that adapters in markets of this gate keep in-kind redemptions. When false, adapters with an enterGateFactory cannot enter these markets.
    bool public immutable admitEnabled;
    bool public immutable creditOpen;
    bool public immutable debtOpen;

    mapping(address account => bool) public admitterFactory;

    address public transient admitted;

    constructor(address _subGate, bool _admitEnabled, bool _creditOpen, bool _debtOpen) {
        // To avoid a misleading state.
        require(!_creditOpen || _admitEnabled, AdmitDisabledWithCreditOpen());
        subGate = _subGate;
        admitEnabled = _admitEnabled;
        creditOpen = _creditOpen;
        debtOpen = _debtOpen;
    }

    function roleSetter() public view returns (address) {
        return IEnterSubGate(subGate).roleSetter(true);
    }

    /// @dev If admitEnabled is false, adding admitter factories has no effect on admission.
    function addAdmitterFactory(address adapterFactory) external {
        require(msg.sender == roleSetter(), Unauthorized());
        admitterFactory[adapterFactory] = true;
        emit AddAdmitterFactory(adapterFactory);
    }

    /// @dev Transiently allow an account to increase credit in any market using this gate.
    /// @dev The caller must check that user holds shares of its vault, and sell only credit it holds to user.
    /// @dev Between admit and unadmit, only this sale may run, and the caller must call unadmit in the buyer callback before token transfers.
    function admit(address user, address adapterFactory) external {
        require(admitEnabled, AdmitDisabled());
        require(
            admitterFactory[adapterFactory] && IMidnightAdapterFactory(adapterFactory).isCreated(msg.sender),
            Unauthorized()
        );
        admitted = user;
        emit Admit(msg.sender, user, adapterFactory);
    }

    /// @dev Clear the admission, should be called from the buyer callback of the sale to the admitted user.
    function unadmit() external {
        admitted = address(0);
    }

    function canIncreaseCredit(address account) external view returns (bool) {
        return creditOpen || (admitted != address(0) && account == admitted)
            || IEnterSubGate(subGate).creditIncreaseAllowed(account);
    }

    function canIncreaseDebt(address account) external view returns (bool) {
        return debtOpen || IEnterSubGate(subGate).debtIncreaseAllowed(account);
    }
}
