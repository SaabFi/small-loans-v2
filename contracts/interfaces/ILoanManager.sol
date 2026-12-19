// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

import {ILoanLifecycle} from "./ILoanLifecycle.sol";

/**
 * @title ILoanManager
 * @author 0xjoma.base.eth
 * @notice Facade interface for assigning loan IDs and coordinating loan lifecycle operations
 * @custom:security-contact security@saabfi.com
 */
interface ILoanManager is ILoanLifecycle {
    /// @notice Emitted when a loan application is created before collateral activation
    /// @param borrower Borrower address
    /// @param loanId Loan ID
    /// @param usdcAmount USDC amount requested
    event LoanApplicationCreated(address indexed borrower, uint256 indexed loanId, uint256 usdcAmount);

    /// @notice Thrown when an invalid address is provided
    error LoanManager__ZeroAddress();

    /// @notice Thrown when a non-protocol caller invokes a protocol-only function
    /// @param caller Unauthorized caller
    error LoanManager__Unauthorized(address caller);

    /// @notice Creates a fixed-rate 60-day loan
    /// @param borrower Borrower address
    /// @param usdcAmount Principal borrowed, in 6-decimal USDC
    /// @param commitmentFee Prepaid nonrefundable commitment, in 6-decimal USDC
    /// @param commitmentFeeBps Fixed commitment rate stored for the loan
    /// @param interestBpsPer60Days Fixed simple-interest rate for the 60-day term
    /// @param initialCbBtcPrice Effective cbBTC/USD price at origination, with 8 decimals
    /// @return loanId Unique sequential loan ID
    function initializeMicroLoan(
        address borrower,
        uint256 usdcAmount,
        uint256 commitmentFee,
        uint16 commitmentFeeBps,
        uint16 interestBpsPer60Days,
        uint256 initialCbBtcPrice
    ) external returns (uint256 loanId);

    /// @notice Checks typed default conditions for multiple existing loans
    /// @dev Bounded by `Constants.MAX_PAGE_SIZE`.
    /// @param loanIds Existing loan IDs to check
    /// @return shouldDefault Per-loan default flags
    /// @return reasons Per-loan typed default reasons
    function batchCheckDefaultConditions(uint256[] calldata loanIds)
        external
        view
        returns (bool[] memory shouldDefault, DefaultReason[] memory reasons);
}
