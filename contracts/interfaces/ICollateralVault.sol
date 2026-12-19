// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

/**
 * @title ICollateralVault
 * @author 0xjoma.base.eth
 * @notice Interface for secure storage of cbBTC collateral
 * @custom:security-contact security@saabfi.com
 */
interface ICollateralVault {
    /// @notice Collateral record for a single loan
    struct CollateralInfo {
        uint96 amount; // 8 decimals
        uint48 defaultTimestamp; // 0 if not defaulted
        bool released;
        bool defaulted;
    }

    /// @notice Emitted when collateral vault is created
    /// @param protocol Main protocol contract address
    /// @param cbBtc cbBTC token contract address
    event VaultDeployed(address indexed protocol, address indexed cbBtc);

    /// @notice Emitted when cbBTC collateral is recorded for a loan
    /// @param loanId Loan identifier
    /// @param amount Amount of cbBTC recorded
    event CollateralRecorded(uint256 indexed loanId, uint256 amount);

    /// @notice Emitted when cbBTC collateral is returned to borrower
    /// @param loanId Loan identifier
    /// @param to Recipient address
    /// @param amount Amount of cbBTC returned
    event CollateralReleased(uint256 indexed loanId, address indexed to, uint256 amount);

    /// @notice Emitted when cbBTC collateral is sent to treasury after default
    /// @param loanId Loan identifier
    /// @param amount Amount of cbBTC seized
    event CollateralSentToTreasury(uint256 indexed loanId, uint256 indexed amount);

    /// @notice Thrown when someone without permission tries to access vault
    /// @param caller Address that attempted the unauthorized call
    error CollateralVault__Unauthorized(address caller);

    /// @notice Thrown when trying to record collateral that already exists
    /// @param loanId Loan identifier
    error CollateralVault__CollateralExists(uint256 loanId);

    /// @notice Thrown when trying to access collateral that doesn't exist
    /// @param loanId Loan identifier
    error CollateralVault__NoCollateral(uint256 loanId);

    /// @notice Thrown when trying to release collateral that's already been released
    /// @param loanId Loan identifier
    error CollateralVault__AlreadyReleased(uint256 loanId);

    /// @notice Thrown when invalid parameters are provided
    error CollateralVault__InvalidParams();

    /// @notice Thrown when the vault has insufficient unrecorded cbBTC credited for recording.
    /// @param expectedAmount Collateral amount expected to have been credited (8 decimals)
    /// @param creditedAmount Collateral amount actually credited but not yet recorded (8 decimals)
    error CollateralVault__InsufficientCreditedCollateral(uint256 expectedAmount, uint256 creditedAmount);

    /// @notice Thrown when the vault invariant `balance >= totalCollateralStored` is violated.
    /// @param vaultBalance Current cbBTC balance held by the vault (8 decimals)
    /// @param totalStored Total cbBTC recorded for active loans (8 decimals)
    error CollateralVault__InvariantViolation(uint256 vaultBalance, uint256 totalStored);

    /// @notice Records cbBTC collateral for a loan (protocol only)
    /// @param loanId Loan identifier
    /// @param amount Amount of cbBTC to store
    function recordCollateral(uint256 loanId, uint256 amount) external;

    /// @notice Returns cbBTC collateral to borrower (protocol only)
    /// @param loanId Loan identifier
    /// @param to Recipient address
    function releaseCollateral(uint256 loanId, address to) external;

    /// @notice Sends cbBTC collateral to treasury after loan default (protocol only)
    /// @param loanId Loan identifier
    /// @param treasury Treasury address
    function releaseCollateralToTreasury(uint256 loanId, address treasury) external;

    /// @notice Reverts if the cbBTC credited to the vault is below `expectedAmount`.
    /// @param expectedAmount Minimum amount expected to be credited (8 decimals)
    function validateCreditedCollateral(uint256 expectedAmount) external view;

    /// @notice Returns information about a loan's cbBTC collateral
    /// @param loanId Loan identifier
    /// @return collateralInfo Collateral details
    function getCollateralInfo(uint256 loanId) external view returns (CollateralInfo memory collateralInfo);
}
