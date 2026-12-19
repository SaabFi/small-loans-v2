// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

import {IBtc4Stable} from "../interfaces/IBtc4Stable.sol";
import {IOriginationPolicy} from "../interfaces/IOriginationPolicy.sol";
import {Constants} from "../libraries/Constants.sol";
import {LoanMath} from "../libraries/LoanMath.sol";
import {ProtocolOwned} from "./base/ProtocolOwned.sol";

/**
 * @title OriginationPolicy
 * @author 0xjoma.base.eth
 * @notice Stores and applies fixed commitment-fee and initial-collateral policy
 * @dev The immutable Btc4Stable protocol is the only mutating caller. This contract
 *      has no token approvals, token custody, AccessManager target, or arbitrary calls.
 * @custom:security-contact security@saabfi.com
 */
contract OriginationPolicy is IOriginationPolicy, ProtocolOwned {
    /// @inheritdoc IOriginationPolicy
    uint16 public override commitmentFeeBps;
    /// @inheritdoc IOriginationPolicy
    uint256 public override collateralRatioBps;

    /// @dev Initializes the reviewed launch policy: 2% commitment and 125% collateralization.
    constructor(address protocolAddress) ProtocolOwned(protocolAddress) {
        commitmentFeeBps = uint16(Constants.COMMITMENT_FEE_DEFAULT_BPS);
        collateralRatioBps = 12_500;
    }

    /// @inheritdoc IOriginationPolicy
    // Btc4Stable emits the canonical event after the successful component write.
    // aderyn-fp-next-line(state-change-without-event)
    function setCommitmentFeeBps(uint16 newBps) external override onlyProtocol {
        if (newBps < Constants.COMMITMENT_FEE_MIN_BPS || newBps > Constants.COMMITMENT_FEE_MAX_BPS) {
            revert IBtc4Stable.Btc4Stable__InvalidCommitmentFeeBps(
                newBps, Constants.COMMITMENT_FEE_MIN_BPS, Constants.COMMITMENT_FEE_MAX_BPS
            );
        }
        commitmentFeeBps = newBps;
    }

    /// @inheritdoc IOriginationPolicy
    // Btc4Stable emits the canonical event after the successful component write.
    // aderyn-fp-next-line(state-change-without-event)
    function setCollateralRatioBps(uint256 newBps) external override onlyProtocol {
        if (newBps < Constants.MIN_COLLATERAL_RATIO_BPS || newBps > Constants.MAX_COLLATERAL_RATIO_BPS) {
            revert IBtc4Stable.Btc4Stable__InvalidCollateralRatio(
                newBps, Constants.MIN_COLLATERAL_RATIO_BPS, Constants.MAX_COLLATERAL_RATIO_BPS
            );
        }
        collateralRatioBps = newBps;
    }

    /// @inheritdoc IOriginationPolicy
    function quote(uint256 usdcAmount, uint256 cbBtcPrice)
        external
        view
        override
        returns (
            uint256 commitmentFee,
            uint256 collateralAmount,
            uint16 quotedCommitmentFeeBps,
            uint256 quotedCollateralRatioBps
        )
    {
        quotedCommitmentFeeBps = commitmentFeeBps;
        quotedCollateralRatioBps = collateralRatioBps;
        commitmentFee = LoanMath.calculateCommitmentFee(usdcAmount, quotedCommitmentFeeBps);
        collateralAmount =
            LoanMath.calculateRequiredCollateralFromPrice(usdcAmount, cbBtcPrice, quotedCollateralRatioBps);
    }

    function _revertUnauthorized(address caller) internal pure override {
        revert OriginationPolicy__Unauthorized(caller);
    }
}
