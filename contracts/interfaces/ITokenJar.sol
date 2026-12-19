// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/**
 * @title ITokenJar
 * @author 0xjoma.base.eth
 * @notice Permanent passive USDC fee sink shared by protocol products. A swappable releaser drains the full balance.
 * @custom:security-contact security@saabfi.com
 */
interface ITokenJar {
    /// @notice Emitted when the releaser drains the entire USDC balance
    /// @param releaser Address that received the USDC
    /// @param amount USDC amount transferred (6 decimals)
    event Released(address indexed releaser, uint256 amount);

    /// @notice Emitted when the releaser address is replaced
    /// @param previous Previous releaser
    /// @param next New releaser
    event ReleaserUpdated(address indexed previous, address indexed next);

    /// @notice Thrown when an address argument is zero
    error TokenJar__InvalidAddress();

    /// @notice Thrown when the caller is not the current releaser
    /// @param caller Unauthorized caller
    error TokenJar__Unauthorized(address caller);

    /// @notice Thrown when release is called with a zero USDC balance
    error TokenJar__ZeroBalance();

    /// @notice Thrown when the configured USDC token does not use 6 decimals
    /// @param providedDecimals Decimals reported by the token contract
    error TokenJar__InvalidUSDCDecimals(uint8 providedDecimals);

    /// @notice Transfers the entire USDC balance to the current releaser
    /// @dev Only the current releaser may call. Reverts if the balance is zero.
    function release() external;

    /// @notice Replaces the releaser (swappable drain policy)
    /// @param newReleaser Address allowed to call {release}
    function setReleaser(address newReleaser) external;

    /// @notice USDC token held by the jar
    function usdc() external view returns (IERC20);

    /// @notice Address currently allowed to call {release}
    function releaser() external view returns (address);
}
