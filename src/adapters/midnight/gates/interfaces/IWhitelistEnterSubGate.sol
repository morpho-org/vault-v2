// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Morpho Association
pragma solidity >=0.5.0;

import {IEnterSubGate} from "./IEnterSubGate.sol";

interface IWhitelistEnterSubGate is IEnterSubGate {
    /// ERRORS ///
    error DeadlineExpired();
    error InvalidSigner();
    error InvalidNonce();
    error NotRoleSetter();
    error NotWhitelister();
    error WhitelistedStatusChanged();

    /// EVENTS ///
    event Constructor(address indexed creditRoleSetter, address indexed debtRoleSetter, bool creditOpen, bool debtOpen);
    event SetRoleSetter(bool creditSide, address indexed newRoleSetter);
    event SetIsWhitelister(bool creditSide, address indexed account, bool newIsWhitelister);
    event SetIsWhitelisted(
        address indexed whitelister, bool creditSide, address indexed account, bool newIsWhitelisted
    );
    event SetIsWhitelistedWithSig(
        address caller,
        address indexed whitelister,
        bool creditSide,
        address indexed account,
        bool newIsWhitelisted,
        uint256 signatureNonce,
        uint256 previousNonce
    );

    /// STORAGE GETTERS ///
    function CREDIT_OPEN() external view returns (bool);
    function DEBT_OPEN() external view returns (bool);
    function isWhitelister(bool creditSide, address account) external view returns (bool);
    function nonces(bool creditSide, address whitelister, address account) external view returns (uint256);
    function isWhitelisted(bool creditSide, address account) external view returns (bool);

    /// SETTERS ///
    function setRoleSetter(bool creditSide, address newRoleSetter) external;
    function setIsWhitelister(bool creditSide, address account, bool newIsWhitelister) external;
    function setIsWhitelisted(bool creditSide, address account, bool newIsWhitelisted) external;
    function setIsWhitelistedWithSig(
        bool creditSide,
        address account,
        bool newIsWhitelisted,
        uint256 nonce,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external;

    /// GETTERS ///
    function DOMAIN_SEPARATOR() external view returns (bytes32);

    /// MULTICALL ///
    function multicall(bytes[] calldata data) external;
}
