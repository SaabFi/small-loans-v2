// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

/**
 * @title ITreasury
 * @author 0xjoma.base.eth
 * @notice Records default losses, holds seized collateral, and routes recoverable assets.
 * @custom:security-contact security@saabfi.com
 */
interface ITreasury {
    /// @notice Emitted when collateral from defaulted loan is received
    /// @param loanId Loan identifier
    /// @param borrower Borrower address
    /// @param collateralAmount cbBTC collateral amount (8 decimals)
    /// @param remainingBalance Outstanding USDC debt (6 decimals)
    /// @param cbBtcPriceAtDefault cbBTC price at default (8 decimals)
    event DefaultedCollateralReceived(
        uint256 indexed loanId,
        address indexed borrower,
        uint256 collateralAmount,
        uint256 remainingBalance,
        uint256 cbBtcPriceAtDefault
    );

    /// @notice Emitted when cbBTC collateral is forwarded to Safe wallet
    /// @param safe Safe wallet address
    /// @param amount cbBTC amount forwarded (8 decimals)
    event CollateralForwardedToSafe(address indexed safe, uint256 indexed amount);

    /// @notice Emitted when admin sweeps all USDC to Safe
    /// @param safe Safe wallet address
    /// @param amount Amount swept (6 decimals)
    event FeesSweptToSafe(address indexed safe, uint256 amount);

    /// @notice Emitted when admin sweeps all cbBTC to Safe
    /// @param safe Safe wallet address
    /// @param amount Amount swept (8 decimals)
    event CollateralSweptToSafe(address indexed safe, uint256 amount);

    /// @notice Emitted when Safe wallet rotation is finalized via executeSafeWalletUpdate
    /// @param oldWallet Previous Safe wallet address
    /// @param newWallet New Safe wallet address
    event SafeWalletUpdated(address indexed oldWallet, address indexed newWallet);

    /// @notice Emitted when a Safe wallet rotation is scheduled
    /// @param newSafeWallet Pending Safe wallet address
    /// @param unlockTime Earliest timestamp at which executeSafeWalletUpdate may finalize
    event SafeWalletUpdateScheduled(address indexed newSafeWallet, uint256 unlockTime);

    /// @notice Emitted when a pending Safe wallet rotation is cancelled
    /// @param cancelledSafeWallet Safe wallet address whose pending rotation was cancelled
    event SafeWalletUpdateCancelled(address indexed cancelledSafeWallet);

    /// @notice Emitted when the company replenishes pool deficit from off-chain cbBTC sales
    /// @param caller Address that supplied USDC (the Safe / replenisher)
    /// @param amount USDC amount transferred to the pool (6 decimals)
    /// @param remainingDeficit outstandingDefaultDeficit after this replenishment
    event DefaultDeficitReplenished(address indexed caller, uint256 amount, uint256 remainingDeficit);

    /// @notice Thrown when an invalid address is provided
    error Treasury__InvalidAddress();

    /// @notice Thrown when an invalid amount is provided
    error Treasury__InvalidAmount();

    /// @notice Thrown when the caller is not protocol orchestrator
    error Treasury__Unauthorized(address caller);

    /// @notice Thrown when attempting to overwrite an existing default record
    error Treasury__DefaultRecordExists(uint256 loanId);

    /// @notice Thrown when executeSafeWalletUpdate is called before the local timelock elapses
    /// @param readyAt Timestamp at which the pending rotation becomes finalizable
    error Treasury__SafeWalletUpdateNotReady(uint256 readyAt);

    /// @notice Thrown when executeSafeWalletUpdate is called after the grace window closes
    /// @param expiredAt Timestamp at which the pending rotation expired
    error Treasury__SafeWalletUpdateExpired(uint256 expiredAt);

    /// @notice Thrown when scheduleSafeWalletUpdate is called while a rotation is already pending
    /// @param existingPending Currently pending Safe wallet address
    error Treasury__SafeWalletUpdatePending(address existingPending);

    /// @notice Thrown when execute or cancel is called with no pending rotation
    error Treasury__NoPendingSafeWalletUpdate();

    /// @notice Thrown when replenishDefaultDeficit is called with amount > outstandingDefaultDeficit
    error Treasury__OverReplenishment(uint256 attempted, uint256 outstanding);

    /// @notice Records defaulted collateral seized by the protocol
    /// @param loanId Loan identifier
    /// @param borrower Borrower address
    /// @param collateralAmount cbBTC amount moved to treasury (8 decimals)
    /// @param remainingBalance Outstanding USDC principal at default (6 decimals)
    /// @param cbBtcPriceAtDefault TWAP cbBTC price at default (8 decimals)
    function recordDefaultedCollateral(
        uint256 loanId,
        address borrower,
        uint256 collateralAmount,
        uint256 remainingBalance,
        uint256 cbBtcPriceAtDefault
    ) external;

    /// @notice Pulls USDC from the caller and credits it to the LendingPool to extinguish bad debt.
    /// @dev Restricted to TREASURY_REPLENISHER_ROLE. Reverts if amount is zero or exceeds outstandingDefaultDeficit.
    /// @param amount USDC amount to apply against the outstanding deficit (6 decimals)
    function replenishDefaultDeficit(uint256 amount) external;

    /// @notice Forwards cbBTC collateral to Safe wallet (protocol only)
    /// @param amount cbBTC amount to forward (8 decimals)
    function forwardCollateralToSafe(uint256 amount) external;

    /// @notice Sweeps residual USDC held by Treasury to the current Safe wallet
    /// @dev Restricted recovery path; commitment and interest payments do not route through Treasury custody.
    function sweepFeesToSafe() external;

    /// @notice Sweeps all cbBTC in treasury to the Safe wallet (admin only)
    function sweepCollateralToSafe() external;

    /// @notice Schedules a Safe wallet rotation; finalizable after the local timelock elapses
    /// @dev Restricted to CRITICAL_ADMIN_ROLE. Reverts if a rotation is already pending or if
    /// newSafeWallet is zero, this contract, or the current Safe.
    /// @param newSafeWallet Pending Safe wallet to rotate to
    function scheduleSafeWalletUpdate(address newSafeWallet) external;

    /// @notice Finalizes a pending Safe wallet rotation; permissionless once Ready and before grace expires
    function executeSafeWalletUpdate() external;

    /// @notice Cancels any pending Safe wallet rotation (guardian only); valid in every state including Expired
    function cancelSafeWalletUpdate() external;

    /// @notice Returns recent defaulted loan IDs
    /// @return recent Array of recent defaulted loan IDs
    function getRecentDefaults() external view returns (uint256[10] memory recent);

    /// @notice Returns aggregate default count tracked by treasury
    function defaultedLoansCountRecorded() external view returns (uint256);

    /// @notice Returns total cbBTC collateral seized from defaults (8 decimals)
    function totalDefaultedCollateralAccrued() external view returns (uint256);

    /// @notice Lifetime USDC bad debt accrued from defaults (6 decimals); never decreases.
    function totalDefaultDebtAccrued() external view returns (uint256);

    /// @notice Current USDC the company still owes the pool to make it whole (6 decimals).
    function outstandingDefaultDeficit() external view returns (uint256);

    /// @notice Lifetime USDC the company has restored to the pool via replenishments (6 decimals).
    function totalDefaultDeficitRepaid() external view returns (uint256);

    /// @notice Per-loan USDC debt recorded at default (6 decimals).
    function defaultDebtByLoan(uint256 loanId) external view returns (uint256);

    /// @notice Returns the Safe wallet address receiving forwarded funds
    /// @return safe Safe wallet address
    function safeWallet() external view returns (address safe);

    /// @notice Returns the pending Safe wallet rotation target, or address(0) when no rotation is scheduled
    function pendingSafeWallet() external view returns (address);

    /// @notice Returns the earliest timestamp at which a pending rotation may be finalized
    /// @dev Zero when no rotation is scheduled
    function safeWalletUnlockTime() external view returns (uint256);
}
