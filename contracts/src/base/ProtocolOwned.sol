// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

/**
 * @title ProtocolOwned
 * @author 0xjoma.base.eth
 * @notice Base contract that wires an immutable protocol owner with a reusable modifier.
 * @dev Derivatives should override {_revertUnauthorized} to surface domain-specific errors.
 * @custom:security-contact security@saabfi.com
 */
abstract contract ProtocolOwned {
    /// @dev The protocol address authorized to call functions protected by {onlyProtocol}.
    address public immutable protocol;

    /// @notice Reverted when {constructor} receives a zero address.
    error ProtocolOwned__InvalidProtocol(address protocolAddress);

    /// @dev Reverts if `msg.sender` is not {protocol}. Calls {_revertUnauthorized} for domain errors.
    modifier onlyProtocol() {
        _onlyProtocol();
        _;
    }

    /// @dev Reverts with {ProtocolOwned__InvalidProtocol} if `protocolAddress` is zero.
    constructor(address protocolAddress) {
        if (protocolAddress == address(0)) {
            revert ProtocolOwned__InvalidProtocol(protocolAddress);
        }
        protocol = protocolAddress;
    }

    function _onlyProtocol() internal view {
        if (msg.sender != protocol) {
            _revertUnauthorized(msg.sender);
        }
    }

    function _revertUnauthorized(address caller) internal pure virtual;
}
