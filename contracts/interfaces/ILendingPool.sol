// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

import {InterestModelTypes} from "../libraries/InterestModelTypes.sol";

/**
 * @title ILendingPool
 * @author 0xjoma.base.eth
 * @notice Interface for USDC liquidity accounting and utilization-based interest policy
 * @custom:security-contact security@saabfi.com
 */
interface ILendingPool {
    /// @notice Emitted when interest-model state is committed at pre-mutation utilization.
    event InterestModelStateCommitted(
        uint256 sustainedUtilizationBps, uint256 interestAtTargetBps, uint256 badDebtStressBps, uint256 timestamp
    );

    /// @notice Emitted when defaulted principal increases the bad-debt stress surcharge.
    event BadDebtStressIncreased(uint256 lossUsdc, uint256 totalLiquidity, uint256 newStressBps);

    /// @notice Loan principal repaid to the pool
    /// @param amount Amount repaid
    /// @param newTotalLent New total amount currently lent out
    event PrincipalRepaid(uint256 indexed amount, uint256 indexed newTotalLent);

    /// @notice USDC added to the pool
    /// @param amount Amount added
    /// @param newTotal New external liquidity total
    event LiquidityAdded(uint256 indexed amount, uint256 indexed newTotal);

    /// @notice USDC withdrawn from available pool liquidity to the Treasury Safe
    /// @param to Recipient address
    /// @param amount Amount withdrawn
    /// @param newTotalAvailable New available USDC after withdrawal
    event LiquidityWithdrawn(address indexed to, uint256 indexed amount, uint256 indexed newTotalAvailable);

    /// @notice Pool funds a loan
    /// @param loanId Loan ID
    /// @param amount Amount sent to borrower
    event LoanFunded(uint256 indexed loanId, uint256 amount);

    /// @notice Admin emergency withdrawal
    /// @param to Recipient address
    /// @param amount Amount withdrawn
    event EmergencyWithdrawal(address indexed to, uint256 indexed amount);

    /// @notice Non-USDC tokens rescued from the pool
    /// @param token Token address
    /// @param to Recipient address
    /// @param amount Amount rescued
    event TokenRescued(address indexed token, address indexed to, uint256 amount);

    /// @notice Pool's cached liquidity amount updated
    /// @param newTotal New cached total USDC amount
    event LiquidityCacheUpdated(uint256 indexed newTotal);

    /// @notice Bad debt written off after loan default
    /// @param loanId Loan that defaulted
    /// @param amount Principal written off
    /// @param newTotalLent Updated outstanding amount
    event BadDebtWrittenOff(uint256 indexed loanId, uint256 indexed amount, uint256 indexed newTotalLent);

    /// @notice Bad debt repaid by the company via Treasury.replenishDefaultDeficit
    /// @param amount USDC credited back to principal
    /// @param newTotalPrincipal totalPrincipal after the credit
    event BadDebtRepaid(uint256 indexed amount, uint256 indexed newTotalPrincipal);

    /// @notice Requested amount exceeds available USDC in pool
    /// @param requested Amount requested
    /// @param available Amount available
    error InsufficientLiquidity(uint256 requested, uint256 available);

    /// @notice USDC token address is invalid
    error LendingPool__InvalidUSDCAddress();

    /// @notice USDC token does not use 6 decimals
    /// @param providedDecimals Decimals reported by the token contract
    error LendingPool__InvalidUSDCDecimals(uint8 providedDecimals);

    /// @notice Amount is zero or invalid
    /// @param provided Invalid amount
    error LendingPool__InvalidAmount(uint256 provided);

    /// @notice Invalid address provided
    /// @param provided Invalid address
    error LendingPool__InvalidAddress(address provided);

    /// @notice Caller is not authorized to perform this action
    /// @param caller Address that attempted the unauthorized call
    error LendingPool__Unauthorized(address caller);

    /// @notice Attempting to rescue the primary USDC asset
    /// @param token Unsupported token address
    error LendingPool__UnsupportedToken(address token);

    /// @notice Adds USDC to the pool for lending
    /// @param amount Amount of USDC to add (6 decimals)
    function addLiquidity(uint256 amount) external;

    /// @notice Funds a loan from pool
    /// @param loanId Loan ID
    /// @param amount Amount to send
    /// @param sustainedUtilizationBps Canonical pre-funding utilization used to commit model drift
    function fundLoan(uint256 loanId, uint256 amount, uint256 sustainedUtilizationBps) external;

    /// @notice Receives loan principal repayment
    /// @param amount Amount repaid
    /// @param sustainedUtilizationBps Canonical pre-repayment utilization used to commit model drift
    function repayPrincipal(uint256 amount, uint256 sustainedUtilizationBps) external;

    /// @notice Writes off unrecoverable principal after a loan default
    /// @param loanId Loan ID that defaulted
    /// @param amount Principal amount to write off (6 decimals)
    function writeOffBadDebt(uint256 loanId, uint256 amount) external;

    /// @notice Credits recovered USDC back to lendable principal (Treasury-only)
    /// @param amount USDC amount being restored (6 decimals)
    function creditPrincipal(uint256 amount) external;

    /// @notice Withdraws a specific amount of available USDC to the current Treasury Safe wallet
    /// @param amount Amount to withdraw (6 decimals)
    function withdrawLiquidity(uint256 amount) external;

    /// @notice Emergency withdrawal of all currently available USDC to the current Treasury Safe wallet
    function emergencyWithdraw() external;

    /// @notice Rescues non-USDC tokens to the current Treasury Safe wallet
    /// @param token Token address
    /// @param amount Amount to rescue
    function rescueToken(address token, uint256 amount) external;

    /// @notice Replaces the dynamic interest configuration after committing under the old configuration.
    /// @dev Callable only by the immutable Btc4Stable protocol.
    function setDynamicInterestConfig(InterestModelTypes.DynamicInterestConfig calldata next) external;

    /// @notice Commits drift and stress decay at current spot utilization.
    /// @dev Callable only by the immutable Btc4Stable protocol.
    function syncDynamicInterestState() external;

    /// @notice USDC available for new loans
    /// @return availableLiquidity Available USDC
    function getAvailableLiquidity() external view returns (uint256 availableLiquidity);

    /// @notice Total USDC currently lent out
    /// @return totalLent Outstanding principal across all active loans (6 decimals)
    function getTotalLent() external view returns (uint256);

    /// @notice Total USDC in the pool
    /// @return totalLiquidity Total USDC (available + lent out)
    function getTotalLiquidity() external view returns (uint256 totalLiquidity);

    /// @notice Spot utilization of pool liquidity
    /// @dev Calculates (totalLent * 10000) / totalLiquidity
    /// @return utilizationRate Utilization rate (8500 = 85%)
    function getSpotUtilizationRate() external view returns (uint256 utilizationRate);

    /// @notice Quotes the fixed rate for an amount from its incremental cumulative utilization cost.
    /// @param usdcAmount Prospective loan principal in USDC units
    /// @return interestBps Fixed simple-interest rate for the 60-day term
    function getInterestBps(uint256 usdcAmount) external view returns (uint256 interestBps);

    /// @notice Quotes the fixed rate for an exact loan amount and canonical pre-funding utilization.
    /// @dev Callable only by the immutable Btc4Stable protocol.
    ///      The capped marginal curve is integrated over the loan's utilization interval, then rounded up
    ///      once to whole basis points. With model state unchanged, any notional partition differs by
    ///      less than one aggregate basis point before per-loan interest-accrual rounding.
    /// @param usdcAmount Prospective loan principal in USDC units
    /// @param sustainedUtilizationBps Utilization before the liquidity mutation
    /// @return interestBps Fixed simple-interest rate for the 60-day term
    function quoteInterestBps(uint256 usdcAmount, uint256 sustainedUtilizationBps)
        external
        view
        returns (uint256 interestBps);

    /// @notice Returns the active dynamic interest configuration.
    function getDynamicInterestConfig() external view returns (InterestModelTypes.DynamicInterestConfig memory);

    /// @notice Returns the drifted marginal fixed-term rate at target utilization in basis points.
    function interestAtTargetBps() external view returns (uint256);

    /// @notice Returns the decayed bad-debt stress surcharge in basis points.
    function badDebtStressBps() external view returns (uint256);

    /// @notice Returns the timestamp of the latest committed interest-model state.
    function lastInterestModelUpdate() external view returns (uint64);
}
