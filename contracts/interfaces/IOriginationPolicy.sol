// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

/**
 * @title IOriginationPolicy
 * @author 0xjoma.base.eth
 * @notice Interface for fixed commitment-fee and collateralization policy
 * @custom:security-contact security@saabfi.com
 */
interface IOriginationPolicy {
    /// @notice Caller is not the immutable Btc4Stable protocol.
    /// @param caller Address that attempted the unauthorized call
    error OriginationPolicy__Unauthorized(address caller);

    /// @notice Replaces the fixed commitment fee.
    /// @dev Callable only by the immutable Btc4Stable protocol.
    function setCommitmentFeeBps(uint16 newBps) external;

    /// @notice Replaces the initial collateralization ratio.
    /// @dev Callable only by the immutable Btc4Stable protocol.
    function setCollateralRatioBps(uint256 newBps) external;

    /// @notice Returns the fixed commitment fee in basis points.
    function commitmentFeeBps() external view returns (uint16);

    /// @notice Returns the initial collateralization ratio in basis points.
    function collateralRatioBps() external view returns (uint256);

    /// @notice Quotes the fixed commitment and required collateral for a loan.
    /// @param usdcAmount Loan principal in USDC units (6 decimals)
    /// @param cbBtcPrice Effective cbBTC/USD price (8 decimals)
    /// @return commitmentFee Prepaid commitment in USDC units (6 decimals)
    /// @return collateralAmount Required cbBTC amount (8 decimals)
    /// @return quotedCommitmentFeeBps Fixed commitment rate used by the quote
    /// @return quotedCollateralRatioBps Collateral ratio used by the quote
    function quote(uint256 usdcAmount, uint256 cbBtcPrice)
        external
        view
        returns (
            uint256 commitmentFee,
            uint256 collateralAmount,
            uint16 quotedCommitmentFeeBps,
            uint256 quotedCollateralRatioBps
        );
}
