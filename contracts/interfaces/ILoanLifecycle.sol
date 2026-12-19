// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

/**
 * @title ILoanLifecycle
 * @author 0xjoma.base.eth
 * @notice Shared interface for the installment-loan lifecycle
 * @custom:security-contact security@saabfi.com
 */
interface ILoanLifecycle {
    /// @notice Different stages a loan goes through
    enum LoanStatus {
        INVALID,
        PENDING_ACTIVATION,
        ACTIVE,
        DEFAULTED,
        REPAID,
        COMPLETED
    }

    /// @notice Contractual obligation whose grace deadline was missed
    enum DefaultReason {
        NONE,
        MISSED_FIRST_INSTALLMENT,
        MISSED_FINAL_PAYMENT
    }

    /// @notice Complete packed information about a loan
    /// @dev The declared field order intentionally occupies exactly four storage slots.
    struct LoanTerms {
        // slot 0
        address borrower;
        LoanStatus status;
        bool isCollateralized;
        bool firstBillCheckpointed;
        uint16 commitmentFeeBps;
        uint16 interestBpsPer60Days;
        // slot 1
        uint96 cbBtcCollateralAmount;
        uint40 usdcPrincipal;
        uint40 commitmentFeeCollected;
        uint64 cbBtcPriceAtLoanCreation;
        // slot 2
        uint40 startTimestamp;
        uint40 lastPaymentTimestamp;
        uint40 lastAccrualTimestamp;
        uint40 principalPaid;
        uint40 interestPaid;
        // slot 3
        uint96 interestAccrualNumerator;
        uint40 firstBillPrincipalTarget;
        uint40 firstBillInterestTarget;
    }

    /// @notice Current debt and schedule state, including any early or day-30 first-bill checkpoint
    struct PaymentStatus {
        uint256 outstandingPrincipal;
        uint256 outstandingInterest;
        uint256 totalInterestAccrued;
        uint256 principalPaid;
        uint256 interestPaid;
        uint256 firstBillPrincipalTarget;
        uint256 firstBillInterestTarget;
        uint256 firstBillDueTimestamp;
        uint256 firstDefaultTimestamp;
        uint256 maturityTimestamp;
        uint256 finalDefaultTimestamp;
        bool firstBillCheckpointed;
        bool firstBillSatisfied;
    }

    /// @notice Exact allocation and post-payment state for a bounded payment
    struct PaymentPreview {
        uint256 actualPaymentAmount;
        uint256 principalApplied;
        uint256 interestApplied;
        uint256 remainingPrincipal;
        uint256 remainingInterest;
        uint256 firstBillPrincipalTarget;
        uint256 firstBillInterestTarget;
        bool firstBillSatisfiedAfterPayment;
        bool isFullPayoff;
    }

    /// @notice Emitted when someone creates a new loan
    /// @param borrower Borrower address
    /// @param loanId Loan ID
    /// @param usdcAmount USDC amount borrowed
    /// @param requiredCollateral Required cbBTC collateral amount
    event LoanInitiated(
        address indexed borrower, uint256 indexed loanId, uint256 usdcAmount, uint256 requiredCollateral
    );

    /// @notice Emitted when a loan is created in pending activation state
    /// @param loanId Loan ID
    /// @param borrower Borrower address
    /// @param usdcAmount Principal amount requested
    event MicroLoanInitialized(uint256 indexed loanId, address indexed borrower, uint256 usdcAmount);

    /// @notice Emitted when loan becomes active after cbBTC collateral is verified
    /// @param loanId Loan ID
    event LoanActivated(uint256 indexed loanId);

    /// @notice Emitted when loan moves to a different stage
    /// @param loanId Loan ID
    /// @param oldStatus Previous status
    /// @param newStatus New status
    event LoanStatusTransition(uint256 indexed loanId, LoanStatus oldStatus, LoanStatus newStatus);

    /// @notice Emitted when the immutable first-bill thresholds are frozen
    /// @param loanId Loan ID
    /// @param principalTarget Cumulative principal target
    /// @param interestTarget Cumulative interest target
    /// @param checkpointTimestamp Time of a qualifying early partial payment or the day-30 due date
    event FirstBillCheckpointed(
        uint256 indexed loanId, uint256 principalTarget, uint256 interestTarget, uint256 checkpointTimestamp
    );

    /// @notice Emitted when a payment is allocated interest-first
    /// @param loanId Loan ID
    /// @param actualPaymentAmount Amount applied to debt
    /// @param principalApplied Amount applied to principal
    /// @param interestApplied Amount applied to accrued interest
    /// @param remainingPrincipal Principal outstanding after payment
    /// @param remainingInterest Interest outstanding after payment
    event PaymentProcessed(
        uint256 indexed loanId,
        uint256 actualPaymentAmount,
        uint256 principalApplied,
        uint256 interestApplied,
        uint256 remainingPrincipal,
        uint256 remainingInterest
    );

    /// @notice Emitted when a loan goes into default
    /// @param loanId Loan ID
    /// @param borrower Borrower address
    /// @param reason Missed contractual deadline
    /// @param unpaidPrincipal Principal written off by the lending pool
    /// @param unpaidInterest Forgone interest revenue
    event LoanDefaulted(
        uint256 indexed loanId,
        address indexed borrower,
        DefaultReason reason,
        uint256 unpaidPrincipal,
        uint256 unpaidInterest
    );

    /// @notice Thrown when trying to operate on a loan that is not active
    /// @param loanId Loan ID
    error BaseLM__LoanNotActive(uint256 loanId);

    /// @notice Thrown when borrower address is invalid
    /// @param borrower Borrower address
    error BaseLM__InvalidBorrower(address borrower);

    /// @notice Thrown when loan ID does not exist
    /// @param loanId Loan ID
    error BaseLM__InvalidLoanId(uint256 loanId);

    /// @notice Thrown when loan amount is too small or too large
    /// @param provided Provided loan amount
    /// @param minimum Minimum allowed amount
    /// @param maximum Maximum allowed amount
    error BaseLM__InvalidLoanAmount(uint256 provided, uint256 minimum, uint256 maximum);

    /// @notice Thrown when trying to add collateral to a loan that already has it
    /// @param loanId Loan ID
    error BaseLM__AlreadyCollateralized(uint256 loanId);

    /// @notice Thrown when trying to default a loan whose deadline has not been missed
    /// @param loanId Loan ID
    error BaseLM__DefaultConditionsNotMet(uint256 loanId);

    /// @notice Thrown when trying to create a loan with an existing ID
    /// @param loanId Loan ID
    error BaseLM__LoanIdCollision(uint256 loanId);

    /// @notice Sets cbBTC collateral for a pending loan and starts its 60-day clock
    /// @param loanId Loan ID
    /// @param collateralAmount cbBTC collateral amount
    function setCollateral(uint256 loanId, uint256 collateralAmount) external;

    /// @notice Settles accrued interest and applies at most `maxPaymentAmount` interest-first
    /// @param loanId Loan ID
    /// @param maxPaymentAmount Maximum USDC amount the borrower permits
    /// @return result Exact payment allocation and resulting debt state
    function recordPayment(uint256 loanId, uint256 maxPaymentAmount) external returns (PaymentPreview memory result);

    /// @notice Processes a loan default
    /// @dev Access policy depends on the implementation.
    /// @param loanId Loan ID
    function processDefault(uint256 loanId) external;

    /// @notice Marks a fully repaid loan as completed
    /// @param loanId Loan ID
    function completeLoan(uint256 loanId) external;

    /// @notice Returns complete stored information about a loan
    /// @param loanId Loan ID
    /// @return Loan terms and status
    function getLoanTerms(uint256 loanId) external view returns (LoanTerms memory);

    /// @notice Returns current stage of a loan
    /// @param loanId Loan ID
    /// @return Current loan status
    function getLoanStatus(uint256 loanId) external view returns (LoanStatus);

    /// @notice Returns stored debt and schedule state, including interest accrued to the current block for active loans
    /// @param loanId Loan ID
    /// @return status Current debt and schedule state
    function getPaymentStatus(uint256 loanId) external view returns (PaymentStatus memory status);

    /// @notice Previews the exact interest-first allocation for a bounded payment
    /// @param loanId Loan ID
    /// @param maxPaymentAmount Maximum USDC amount the borrower permits
    /// @return preview Exact payment allocation and resulting debt state
    function previewPayment(uint256 loanId, uint256 maxPaymentAmount)
        external
        view
        returns (PaymentPreview memory preview);

    /// @notice Checks whether a contractual grace deadline permits default now
    /// @param loanId Loan ID
    /// @return shouldDefault Whether default is executable
    /// @return reason Missed contractual deadline, or NONE
    function checkDefaultConditions(uint256 loanId) external view returns (bool shouldDefault, DefaultReason reason);
}
