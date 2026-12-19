// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Constants} from "./Constants.sol";

/**
 * @title LoanMath
 * @author 0xjoma.base.eth
 * @notice Mathematical functions for loan calculations
 * @custom:security-contact security@saabfi.com
 */
library LoanMath {
    using Math for uint256;

    /// @notice Thrown when USDC amount is zero
    error LoanMath__InvalidUSDCAmount(uint256 amount);

    /// @notice Thrown when cbBTC price is zero
    error LoanMath__InvalidBTCPrice();

    /// @notice Thrown when paid interest exceeds the accrued interest
    error LoanMath__InterestPaidExceedsAccrued(uint256 interestPaid, uint256 totalInterestAccrued);

    /// @notice Thrown when an interest rate exceeds 100% for the fixed 60-day term
    error LoanMath__InvalidInterestBps(uint256 interestBpsPer60Days);

    /// @notice Calculates required cbBTC collateral from an explicit cbBTC/USD price
    /// @dev Rounds up (Ceil) to favor the protocol. With 8-decimal cbBTC and price feeds,
    ///      `10^(CBBTC_DECIMALS + PRICE_FEED_DECIMALS) / (ONE_E6 * BASIS_POINTS)` reduces to `ONE_E6`.
    /// @param usdcAmount USDC borrow amount (6 decimals)
    /// @param cbBtcPrice cbBTC/USD price (8 decimals)
    /// @param ratioBps Collateralization ratio (basis points)
    /// @return Required cbBTC collateral (8 decimals)
    function calculateRequiredCollateralFromPrice(uint256 usdcAmount, uint256 cbBtcPrice, uint256 ratioBps)
        internal
        pure
        returns (uint256)
    {
        if (usdcAmount == 0) revert LoanMath__InvalidUSDCAmount(usdcAmount);
        if (cbBtcPrice == 0) revert LoanMath__InvalidBTCPrice();

        return Math.mulDiv(usdcAmount, Constants.ONE_E6 * ratioBps, cbBtcPrice, Math.Rounding.Ceil);
    }

    /// @notice Calculates the upfront commitment fee for a microloan
    /// @dev Rounds up (Ceil) to favor the protocol.
    /// @param principal Loan amount (6-decimal USDC)
    /// @param feeBps Fee rate (basis points)
    /// @return Commitment fee (6-decimal USDC)
    function calculateCommitmentFee(uint256 principal, uint256 feeBps) internal pure returns (uint256) {
        if (principal == 0) revert LoanMath__InvalidUSDCAmount(principal);

        return Math.mulDiv(principal, feeBps, Constants.BASIS_POINTS, Math.Rounding.Ceil);
    }

    /// @notice Accrues the exact, unrounded numerator for simple interest.
    /// @dev The numerator is rounded only when converted to USDC by
    ///      {calculateTotalInterestAccrued}, so settlement frequency cannot increase debt.
    /// @param currentNumerator Exact numerator accumulated before this interval
    /// @param outstandingPrincipal Principal outstanding throughout the interval (6-decimal USDC)
    /// @param interestBpsPer60Days Fixed simple-interest rate for the 60-day loan term
    /// @param elapsedSeconds Length of the accrual interval in seconds
    /// @return updatedNumerator Exact cumulative interest numerator
    function accrueInterestNumerator(
        uint256 currentNumerator,
        uint256 outstandingPrincipal,
        uint256 interestBpsPer60Days,
        uint256 elapsedSeconds
    ) internal pure returns (uint256 updatedNumerator) {
        if (interestBpsPer60Days > Constants.MAX_BPS) {
            revert LoanMath__InvalidInterestBps(interestBpsPer60Days);
        }

        updatedNumerator = currentNumerator + (outstandingPrincipal * interestBpsPer60Days * elapsedSeconds);
    }

    /// @notice Converts a cumulative interest numerator to 6-decimal USDC.
    /// @dev Applies one lifetime ceiling; callers must not round each accrual interval independently.
    /// @param interestAccrualNumerator Exact cumulative interest numerator
    /// @return totalInterestAccrued Total interest accrued, rounded up to one micro-USDC
    // Used by Microloans and direct test, fuzz, Echidna, and Certora harnesses.
    // aderyn-fp-next-line(internal-function-used-once)
    function calculateTotalInterestAccrued(uint256 interestAccrualNumerator)
        internal
        pure
        returns (uint256 totalInterestAccrued)
    {
        totalInterestAccrued =
            Math.mulDiv(interestAccrualNumerator, 1, Constants.INTEREST_ACCRUAL_DENOMINATOR, Math.Rounding.Ceil);
    }

    /// @notice Returns interest still owed after cumulative interest payments.
    /// @param interestAccrualNumerator Exact cumulative interest numerator
    /// @param interestPaid Cumulative interest already paid (6-decimal USDC)
    /// @return outstandingInterest Interest still owed (6-decimal USDC)
    function calculateOutstandingInterest(uint256 interestAccrualNumerator, uint256 interestPaid)
        internal
        pure
        returns (uint256 outstandingInterest)
    {
        uint256 totalInterestAccrued = calculateTotalInterestAccrued(interestAccrualNumerator);
        if (interestPaid > totalInterestAccrued) {
            revert LoanMath__InterestPaidExceedsAccrued(interestPaid, totalInterestAccrued);
        }

        outstandingInterest = totalInterestAccrued - interestPaid;
    }

    /// @notice Allocates a bounded payment to interest first and then principal.
    /// @dev `maxPaymentAmount` is a cap: when it exceeds debt, only the debt is applied.
    /// @param maxPaymentAmount Maximum USDC the borrower authorizes
    /// @param outstandingInterest Interest owed before the payment
    /// @param outstandingPrincipal Principal owed before the payment
    /// @return actualPayment Amount applied to the loan
    /// @return interestApplied Amount allocated to outstanding interest
    /// @return principalApplied Amount allocated to outstanding principal
    function allocatePayment(uint256 maxPaymentAmount, uint256 outstandingInterest, uint256 outstandingPrincipal)
        internal
        pure
        returns (uint256 actualPayment, uint256 interestApplied, uint256 principalApplied)
    {
        if (maxPaymentAmount == 0) revert LoanMath__InvalidUSDCAmount(maxPaymentAmount);

        uint256 totalDebt = outstandingInterest + outstandingPrincipal;
        actualPayment = Math.min(maxPaymentAmount, totalDebt);
        interestApplied = Math.min(actualPayment, outstandingInterest);
        principalApplied = actualPayment - interestApplied;
    }

    /// @notice Calculates the absolute cumulative thresholds for the first bill.
    /// @dev Prepayments count toward half of the original principal, rounded up to the next micro-USDC.
    /// @param principalPaid Cumulative principal paid
    /// @param principalRemaining Outstanding principal
    /// @param totalInterestAccrued Cumulative interest through early satisfaction or day 30
    /// @return principalTarget Absolute cumulative principal-paid threshold
    /// @return interestTarget Absolute cumulative interest-paid threshold
    function calculateFirstBillTargets(uint256 principalPaid, uint256 principalRemaining, uint256 totalInterestAccrued)
        internal
        pure
        returns (uint256 principalTarget, uint256 interestTarget)
    {
        principalTarget = Math.ceilDiv(principalPaid + principalRemaining, 2);
        interestTarget = totalInterestAccrued;
    }

    /// @notice Returns whether both independently frozen first-bill thresholds are met.
    /// @param principalPaid Cumulative principal paid
    /// @param interestPaid Cumulative interest paid
    /// @param principalTarget Frozen cumulative principal target
    /// @param interestTarget Frozen cumulative interest target
    /// @return satisfied True only when both targets are met
    function isFirstBillSatisfied(
        uint256 principalPaid,
        uint256 interestPaid,
        uint256 principalTarget,
        uint256 interestTarget
    ) internal pure returns (bool satisfied) {
        return principalPaid >= principalTarget && interestPaid >= interestTarget;
    }
}
