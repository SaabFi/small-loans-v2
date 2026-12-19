// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/**
 * @title IERC20Burnable
 * @author 0xjoma.base.eth
 * @notice ERC-20 that lets the holder destroy their own balance.
 * @custom:security-contact security@saabfi.com
 */
interface IERC20Burnable is IERC20 {
    /// @notice Destroys `value` tokens from the caller
    /// @param value Amount to burn
    function burn(uint256 value) external;
}
