// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

import {AccessManager} from "@openzeppelin/contracts/access/manager/AccessManager.sol";
import {EnumerableSet} from "@openzeppelin/contracts/utils/structs/EnumerableSet.sol";

/**
 * @title ProtocolAccessManager
 * @author 0xjoma.base.eth
 * @notice AccessManager with on-chain enumeration of role members
 * @custom:security-contact security@saabfi.com
 */
contract ProtocolAccessManager is AccessManager {
    using EnumerableSet for EnumerableSet.AddressSet;

    mapping(uint64 roleId => EnumerableSet.AddressSet) private _roleMembers;

    /// @notice Deploys the access manager and grants ADMIN_ROLE to the initial admin
    /// @param initialAdmin Address granted ADMIN_ROLE at deployment
    constructor(address initialAdmin) AccessManager(initialAdmin) {}

    /// @notice Returns the total number of accounts currently holding `roleId`
    function getRoleMemberCount(uint64 roleId) external view returns (uint256) {
        return _roleMembers[roleId].length();
    }

    /// @notice Returns a slice of accounts holding a role
    /// @dev `end` is clamped to the total member count; returns an empty array when start >= end
    /// @param roleId Role identifier
    /// @param start Start index (inclusive)
    /// @param end End index (exclusive)
    /// @return Role member addresses in the requested range
    function getRoleMembers(uint64 roleId, uint256 start, uint256 end) external view returns (address[] memory) {
        EnumerableSet.AddressSet storage members = _roleMembers[roleId];
        uint256 total = members.length();
        if (end > total) {
            end = total;
        }
        if (start >= end) {
            return new address[](0);
        }
        address[] memory slice = new address[](end - start);
        for (uint256 i = start; i < end; ++i) {
            slice[i - start] = members.at(i);
        }
        return slice;
    }

    /// @inheritdoc AccessManager
    function _grantRole(uint64 roleId, address account, uint32 grantDelay, uint32 executionDelay)
        internal
        override
        returns (bool)
    {
        bool newMember = super._grantRole(roleId, account, grantDelay, executionDelay);
        if (newMember) {
            // The authoritative OZ result defines the transition; EnumerableSet insertion is idempotent.
            // aderyn-fp-next-line(unchecked-return)
            _roleMembers[roleId].add(account);
        }
        return newMember;
    }

    /// @inheritdoc AccessManager
    function _revokeRole(uint64 roleId, address account) internal override returns (bool) {
        bool hadRole = super._revokeRole(roleId, account);
        if (hadRole) {
            // The authoritative OZ result defines the transition; EnumerableSet removal is idempotent.
            // aderyn-fp-next-line(unchecked-return)
            _roleMembers[roleId].remove(account);
        }
        return hadRole;
    }
}
