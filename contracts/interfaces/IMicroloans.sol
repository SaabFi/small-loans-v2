// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

import {ILoanLifecycle} from "./ILoanLifecycle.sol";

/**
 * @title IMicroloans
 * @author 0xjoma.base.eth
 * @notice Interface for the installment-loan state machine
 * @custom:security-contact security@saabfi.com
 */
interface IMicroloans is ILoanLifecycle {
    /// @notice Thrown when an invalid address is provided
    error Microloans__ZeroAddress();

    /// @notice Thrown when a zero collateral amount is supplied
    /// @param amount Invalid collateral amount
    error Microloans__InvalidCollateralAmount(uint256 amount);

    /// @notice Thrown when an interest rate exceeds 100% for the fixed 60-day term
    /// @param interestBpsPer60Days Invalid interest rate
    error Microloans__InvalidInterestRate(uint256 interestBpsPer60Days);

    /// @notice Thrown when trying to change a loan to an invalid status
    /// @param current Current status
    /// @param target Target status
    error Microloans__InvalidStatusTransition(LoanStatus current, LoanStatus target);

    /// @notice Thrown when a non-LoanManager caller invokes a protocol-only function
    /// @param caller Unauthorized caller
    error Microloans__UnauthorizedCaller(address caller);

    /// @notice Thrown when a delinquent first bill is neither atomically cured nor fully paid
    error Microloans__FirstBillCureRequired(
        uint256 loanId,
        uint256 principalTarget,
        uint256 interestTarget,
        uint256 principalAfterPayment,
        uint256 interestAfterPayment
    );

    /// @notice Thrown when a payment at or after the final default boundary is not a full payoff
    error Microloans__FullPayoffRequired(uint256 loanId, uint256 requiredAmount, uint256 providedMaximum);

    /// @notice Creates a fixed-rate 60-day loan record in pending activation state
    /// @dev LoanManager assigns the ID; Microloans records the state-machine entry.
    /// @param loanId Loan ID
    /// @param borrower Borrower address
    /// @param usdcAmount Principal borrowed, in 6-decimal USDC
    /// @param commitmentFee Prepaid nonrefundable commitment, in 6-decimal USDC
    /// @param commitmentFeeBps Fixed commitment rate stored for the loan
    /// @param interestBpsPer60Days Fixed simple-interest rate for the 60-day term
    /// @param initialCbBtcPrice Effective cbBTC/USD price at origination, with 8 decimals
    function initializeMicroLoan(
        uint256 loanId,
        address borrower,
        uint256 usdcAmount,
        uint256 commitmentFee,
        uint16 commitmentFeeBps,
        uint16 interestBpsPer60Days,
        uint256 initialCbBtcPrice
    ) external;
}
