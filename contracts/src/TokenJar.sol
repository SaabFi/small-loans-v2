// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

import {AccessManaged} from "@openzeppelin/contracts/access/manager/AccessManaged.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";

import {ITokenJar} from "../interfaces/ITokenJar.sol";

/**
 * @title TokenJar
 * @author 0xjoma.base.eth
 * @notice Permanent passive USDC fee sink shared by protocol products. A swappable releaser drains the full balance.
 * @custom:security-contact security@saabfi.com
 */
contract TokenJar is ITokenJar, AccessManaged, ReentrancyGuardTransient {
    using SafeERC20 for IERC20;

    /// @inheritdoc ITokenJar
    IERC20 public immutable usdc;

    /// @inheritdoc ITokenJar
    address public releaser;

    /// @dev Reverts if `usdc_`, `initialAuthority`, or `initialReleaser` is zero, or USDC is not 6 decimals.
    constructor(address usdc_, address initialAuthority, address initialReleaser) AccessManaged(initialAuthority) {
        if (usdc_ == address(0) || initialAuthority == address(0) || initialReleaser == address(0)) {
            revert TokenJar__InvalidAddress();
        }

        usdc = IERC20(usdc_);
        _validateUsdcDecimals(usdc_);

        releaser = initialReleaser;
        emit ReleaserUpdated(address(0), initialReleaser);
    }

    /// @inheritdoc ITokenJar
    function release() external override nonReentrant {
        if (msg.sender != releaser) revert TokenJar__Unauthorized(msg.sender);

        uint256 amount = usdc.balanceOf(address(this));
        if (amount == 0) revert TokenJar__ZeroBalance();

        usdc.safeTransfer(msg.sender, amount);

        emit Released(msg.sender, amount);
    }

    /// @inheritdoc ITokenJar
    function setReleaser(address newReleaser) external override restricted {
        if (newReleaser == address(0)) revert TokenJar__InvalidAddress();

        address previous = releaser;
        releaser = newReleaser;

        emit ReleaserUpdated(previous, newReleaser);
    }

    function _validateUsdcDecimals(address token) private view {
        try IERC20Metadata(token).decimals() returns (uint8 reported) {
            if (reported != 6) {
                revert TokenJar__InvalidUSDCDecimals(reported);
            }
        } catch {
            revert TokenJar__InvalidUSDCDecimals(0);
        }
    }
}
