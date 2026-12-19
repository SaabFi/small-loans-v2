// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";

import {IBtc4Stable} from "../interfaces/IBtc4Stable.sol";
import {ILoanLifecycle} from "../interfaces/ILoanLifecycle.sol";
import {IMicroloans} from "../interfaces/IMicroloans.sol";
import {Constants} from "../libraries/Constants.sol";
import {LoanMath} from "../libraries/LoanMath.sol";
import {ProtocolOwned} from "./base/ProtocolOwned.sol";

/**
 * @title Microloans
 * @author 0xjoma.base.eth
 * @notice Handles fixed-rate, 60-day installment loans from $1 to $1,000
 * @custom:security-contact security@saabfi.com
 */
contract Microloans is IMicroloans, ProtocolOwned, ReentrancyGuardTransient {
    /// @notice Main protocol contract used for the handleLoanDefault callback
    IBtc4Stable private immutable btc4Stable;

    mapping(uint256 loanId => ILoanLifecycle.LoanTerms loanTerms) private loans;
    mapping(uint256 loanId => bool isInitialized) private loanIdInitialized;

    mapping(ILoanLifecycle.LoanStatus currentStatus => uint256 validNextFlags) private validTransitions;

    /// @dev Reverts if `btc4stableAddress` is zero.
    constructor(address btc4stableAddress, address loanManagerAddress) ProtocolOwned(loanManagerAddress) {
        if (btc4stableAddress == address(0)) {
            revert Microloans__ZeroAddress();
        }

        btc4Stable = IBtc4Stable(btc4stableAddress);
        _initializeValidTransitions();
    }

    /// @inheritdoc IMicroloans
    function initializeMicroLoan(
        uint256 loanId,
        address borrower,
        uint256 usdcAmount,
        uint256 commitmentFee,
        uint16 commitmentFeeBps,
        uint16 interestBpsPer60Days,
        uint256 initialCbBtcPrice
    ) external override nonReentrant onlyProtocol {
        if (borrower == address(0)) {
            revert BaseLM__InvalidBorrower(borrower);
        }
        if (loanIdInitialized[loanId]) {
            revert BaseLM__LoanIdCollision(loanId);
        }
        if (usdcAmount < Constants.MICRO_LOAN_MIN || usdcAmount > Constants.MICRO_LOAN_MAX) {
            revert BaseLM__InvalidLoanAmount(usdcAmount, Constants.MICRO_LOAN_MIN, Constants.MICRO_LOAN_MAX);
        }
        if (interestBpsPer60Days > Constants.MAX_BPS) {
            revert Microloans__InvalidInterestRate(interestBpsPer60Days);
        }

        loans[loanId] = ILoanLifecycle.LoanTerms({
            borrower: borrower,
            status: ILoanLifecycle.LoanStatus.PENDING_ACTIVATION,
            isCollateralized: false,
            firstBillCheckpointed: false,
            commitmentFeeBps: commitmentFeeBps,
            interestBpsPer60Days: interestBpsPer60Days,
            cbBtcCollateralAmount: 0,
            usdcPrincipal: SafeCast.toUint40(usdcAmount),
            commitmentFeeCollected: SafeCast.toUint40(commitmentFee),
            cbBtcPriceAtLoanCreation: SafeCast.toUint64(initialCbBtcPrice),
            startTimestamp: 0,
            lastPaymentTimestamp: 0,
            lastAccrualTimestamp: 0,
            principalPaid: 0,
            interestPaid: 0,
            interestAccrualNumerator: 0,
            firstBillPrincipalTarget: 0,
            firstBillInterestTarget: 0
        });
        loanIdInitialized[loanId] = true;

        emit MicroLoanInitialized(loanId, borrower, usdcAmount);
        emit LoanStatusTransition(
            loanId, ILoanLifecycle.LoanStatus.INVALID, ILoanLifecycle.LoanStatus.PENDING_ACTIVATION
        );
    }

    /// @inheritdoc ILoanLifecycle
    function recordPayment(uint256 loanId, uint256 maxPaymentAmount)
        external
        override
        nonReentrant
        onlyProtocol
        returns (ILoanLifecycle.PaymentPreview memory result)
    {
        ILoanLifecycle.LoanTerms storage loan = _getExistingLoan(loanId);
        if (loan.status != ILoanLifecycle.LoanStatus.ACTIVE) {
            revert BaseLM__LoanNotActive(loanId);
        }

        _settleAccrual(loanId, loan, block.timestamp);
        result = _previewPayment(loan, maxPaymentAmount);
        _validatePaymentWindow(loanId, loan, maxPaymentAmount, result);

        loan.principalPaid = SafeCast.toUint40(uint256(loan.principalPaid) + result.principalApplied);
        loan.interestPaid = SafeCast.toUint40(uint256(loan.interestPaid) + result.interestApplied);
        loan.lastPaymentTimestamp = SafeCast.toUint40(block.timestamp);

        if (result.isFullPayoff) {
            _updateLoanStatus(loan, ILoanLifecycle.LoanStatus.REPAID);
            emit LoanStatusTransition(loanId, ILoanLifecycle.LoanStatus.ACTIVE, ILoanLifecycle.LoanStatus.REPAID);
        } else if (!loan.firstBillCheckpointed && result.firstBillSatisfiedAfterPayment) {
            _checkpointFirstBill(loanId, loan, block.timestamp);
        }

        emit PaymentProcessed(
            loanId,
            result.actualPaymentAmount,
            result.principalApplied,
            result.interestApplied,
            result.remainingPrincipal,
            result.remainingInterest
        );
    }

    /// @inheritdoc ILoanLifecycle
    /// @dev Activates the loan and starts the 60-day term clock. Can only be called once per loan.
    function setCollateral(uint256 loanId, uint256 collateralAmount) external override nonReentrant onlyProtocol {
        ILoanLifecycle.LoanTerms storage loan = _getExistingLoan(loanId);

        if (loan.cbBtcCollateralAmount != 0) {
            revert BaseLM__AlreadyCollateralized(loanId);
        }
        if (collateralAmount == 0) {
            revert Microloans__InvalidCollateralAmount(collateralAmount);
        }

        loan.cbBtcCollateralAmount = SafeCast.toUint96(collateralAmount);
        uint40 activationTime = SafeCast.toUint40(block.timestamp);
        loan.startTimestamp = activationTime;
        loan.lastPaymentTimestamp = activationTime;
        loan.lastAccrualTimestamp = activationTime;
        _updateLoanStatus(loan, ILoanLifecycle.LoanStatus.ACTIVE);
        loan.isCollateralized = true;

        emit LoanActivated(loanId);
        emit LoanInitiated(loan.borrower, loanId, loan.usdcPrincipal, collateralAmount);
    }

    /// @inheritdoc ILoanLifecycle
    /// @dev CEI: status and accounting settle before the protocol callback.
    function processDefault(uint256 loanId) external override nonReentrant onlyProtocol {
        ILoanLifecycle.LoanTerms storage loan = _getExistingLoan(loanId);
        ILoanLifecycle.DefaultReason reason = _defaultReason(loan);
        if (reason == ILoanLifecycle.DefaultReason.NONE) {
            revert BaseLM__DefaultConditionsNotMet(loanId);
        }

        _settleAccrual(loanId, loan, block.timestamp);

        uint256 unpaidPrincipal = uint256(loan.usdcPrincipal) - uint256(loan.principalPaid);
        uint256 unpaidInterest =
            LoanMath.calculateOutstandingInterest(uint256(loan.interestAccrualNumerator), uint256(loan.interestPaid));

        _updateLoanStatus(loan, ILoanLifecycle.LoanStatus.DEFAULTED);

        emit LoanStatusTransition(loanId, ILoanLifecycle.LoanStatus.ACTIVE, ILoanLifecycle.LoanStatus.DEFAULTED);
        emit LoanDefaulted(loanId, loan.borrower, reason, unpaidPrincipal, unpaidInterest);

        btc4Stable.handleLoanDefault(loanId);
    }

    /// @inheritdoc ILoanLifecycle
    function completeLoan(uint256 loanId) external override nonReentrant onlyProtocol {
        ILoanLifecycle.LoanTerms storage loan = _getExistingLoan(loanId);

        if (loan.status != ILoanLifecycle.LoanStatus.REPAID) {
            revert Microloans__InvalidStatusTransition(loan.status, ILoanLifecycle.LoanStatus.COMPLETED);
        }

        _updateLoanStatus(loan, ILoanLifecycle.LoanStatus.COMPLETED);

        emit LoanStatusTransition(loanId, ILoanLifecycle.LoanStatus.REPAID, ILoanLifecycle.LoanStatus.COMPLETED);
    }

    /// @inheritdoc ILoanLifecycle
    function getLoanTerms(uint256 loanId) external view override returns (ILoanLifecycle.LoanTerms memory) {
        return loans[loanId];
    }

    /// @inheritdoc ILoanLifecycle
    function getLoanStatus(uint256 loanId) external view override returns (ILoanLifecycle.LoanStatus) {
        return loans[loanId].status;
    }

    /// @inheritdoc ILoanLifecycle
    function getPaymentStatus(uint256 loanId)
        external
        view
        override
        returns (ILoanLifecycle.PaymentStatus memory status)
    {
        ILoanLifecycle.LoanTerms memory loan = _getExistingLoanMemory(loanId);
        if (loan.status == ILoanLifecycle.LoanStatus.ACTIVE) {
            _settleAccrualMemory(loan, block.timestamp);
        }
        status = _paymentStatus(loan);
    }

    /// @inheritdoc ILoanLifecycle
    function previewPayment(uint256 loanId, uint256 maxPaymentAmount)
        external
        view
        override
        returns (ILoanLifecycle.PaymentPreview memory preview)
    {
        ILoanLifecycle.LoanTerms memory loan = _getExistingLoanMemory(loanId);
        if (loan.status != ILoanLifecycle.LoanStatus.ACTIVE) {
            revert BaseLM__LoanNotActive(loanId);
        }

        _settleAccrualMemory(loan, block.timestamp);
        preview = _previewPayment(loan, maxPaymentAmount);
        _validatePaymentWindowMemory(loanId, loan, maxPaymentAmount, preview);
    }

    /// @inheritdoc ILoanLifecycle
    function checkDefaultConditions(uint256 loanId)
        external
        view
        override
        returns (bool shouldDefault, ILoanLifecycle.DefaultReason reason)
    {
        ILoanLifecycle.LoanTerms memory loan = _getExistingLoanMemory(loanId);
        reason = _defaultReasonMemory(loan);
        shouldDefault = reason != ILoanLifecycle.DefaultReason.NONE;
    }

    function _revertUnauthorized(address caller) internal pure override {
        revert Microloans__UnauthorizedCaller(caller);
    }

    function _initializeValidTransitions() private {
        uint256 activeFlag = uint256(1) << uint256(ILoanLifecycle.LoanStatus.ACTIVE);
        uint256 repaidFlag = uint256(1) << uint256(ILoanLifecycle.LoanStatus.REPAID);
        uint256 completedFlag = uint256(1) << uint256(ILoanLifecycle.LoanStatus.COMPLETED);
        uint256 defaultedFlag = uint256(1) << uint256(ILoanLifecycle.LoanStatus.DEFAULTED);

        validTransitions[ILoanLifecycle.LoanStatus.PENDING_ACTIVATION] = activeFlag;
        validTransitions[ILoanLifecycle.LoanStatus.ACTIVE] = repaidFlag | defaultedFlag;
        validTransitions[ILoanLifecycle.LoanStatus.REPAID] = completedFlag;
    }

    function _updateLoanStatus(ILoanLifecycle.LoanTerms storage loan, ILoanLifecycle.LoanStatus newStatus) private {
        ILoanLifecycle.LoanStatus currentStatus = loan.status;

        uint256 newStatusFlag = uint256(1) << uint256(newStatus);
        uint256 validFlags = validTransitions[currentStatus];

        if ((validFlags & newStatusFlag) == 0) {
            revert Microloans__InvalidStatusTransition(currentStatus, newStatus);
        }

        loan.status = newStatus;
    }

    function _settleAccrual(uint256 loanId, ILoanLifecycle.LoanTerms storage loan, uint256 settlementTimestamp)
        private
    {
        uint256 lastAccrualTimestamp = loan.lastAccrualTimestamp;
        if (settlementTimestamp <= lastAccrualTimestamp) {
            return;
        }

        uint256 firstBillTimestamp = uint256(loan.startTimestamp) + Constants.INTEREST_PERIOD;
        if (!loan.firstBillCheckpointed && settlementTimestamp >= firstBillTimestamp) {
            if (lastAccrualTimestamp < firstBillTimestamp) {
                _accrueStorageInterval(loan, firstBillTimestamp - lastAccrualTimestamp);
            }
            _checkpointFirstBill(loanId, loan, firstBillTimestamp);
            lastAccrualTimestamp = firstBillTimestamp;
        }

        if (settlementTimestamp > lastAccrualTimestamp) {
            _accrueStorageInterval(loan, settlementTimestamp - lastAccrualTimestamp);
        }
        loan.lastAccrualTimestamp = SafeCast.toUint40(settlementTimestamp);
    }

    function _accrueStorageInterval(ILoanLifecycle.LoanTerms storage loan, uint256 elapsedSeconds) private {
        uint256 outstandingPrincipal = uint256(loan.usdcPrincipal) - uint256(loan.principalPaid);
        uint256 updatedNumerator = LoanMath.accrueInterestNumerator(
            uint256(loan.interestAccrualNumerator), outstandingPrincipal, loan.interestBpsPer60Days, elapsedSeconds
        );
        loan.interestAccrualNumerator = SafeCast.toUint96(updatedNumerator);
    }

    function _checkpointFirstBill(uint256 loanId, ILoanLifecycle.LoanTerms storage loan, uint256 checkpointTimestamp)
        private
    {
        uint256 principalPaid = loan.principalPaid;
        uint256 outstandingPrincipal = uint256(loan.usdcPrincipal) - principalPaid;
        uint256 totalInterestAccrued = LoanMath.calculateTotalInterestAccrued(loan.interestAccrualNumerator);
        (uint256 principalTarget, uint256 interestTarget) =
            LoanMath.calculateFirstBillTargets(principalPaid, outstandingPrincipal, totalInterestAccrued);

        loan.firstBillPrincipalTarget = SafeCast.toUint40(principalTarget);
        loan.firstBillInterestTarget = SafeCast.toUint40(interestTarget);
        loan.firstBillCheckpointed = true;

        emit FirstBillCheckpointed(loanId, principalTarget, interestTarget, checkpointTimestamp);
    }

    function _validatePaymentWindow(
        uint256 loanId,
        ILoanLifecycle.LoanTerms storage loan,
        uint256 maxPaymentAmount,
        ILoanLifecycle.PaymentPreview memory preview
    ) private view {
        uint256 debtBeforePayment = preview.actualPaymentAmount;
        debtBeforePayment += preview.remainingPrincipal + preview.remainingInterest;
        uint256 principalAfterPayment = uint256(loan.principalPaid) + preview.principalApplied;
        uint256 interestAfterPayment = uint256(loan.interestPaid) + preview.interestApplied;

        uint256 finalDefaultTimestamp =
            uint256(loan.startTimestamp) + Constants.MICRO_LOAN_MATURITY + Constants.PAYMENT_GRACE_PERIOD;
        if (block.timestamp >= finalDefaultTimestamp && !preview.isFullPayoff) {
            revert Microloans__FullPayoffRequired(loanId, debtBeforePayment, maxPaymentAmount);
        }

        uint256 firstDefaultTimestamp =
            uint256(loan.startTimestamp) + Constants.INTEREST_PERIOD + Constants.PAYMENT_GRACE_PERIOD;
        if (
            block.timestamp >= firstDefaultTimestamp && !preview.isFullPayoff && !preview.firstBillSatisfiedAfterPayment
        ) {
            revert Microloans__FirstBillCureRequired(
                loanId,
                loan.firstBillPrincipalTarget,
                loan.firstBillInterestTarget,
                principalAfterPayment,
                interestAfterPayment
            );
        }
    }

    function _validatePaymentWindowMemory(
        uint256 loanId,
        ILoanLifecycle.LoanTerms memory loan,
        uint256 maxPaymentAmount,
        ILoanLifecycle.PaymentPreview memory preview
    ) private view {
        uint256 debtBeforePayment = preview.actualPaymentAmount;
        debtBeforePayment += preview.remainingPrincipal + preview.remainingInterest;
        uint256 principalAfterPayment = uint256(loan.principalPaid) + preview.principalApplied;
        uint256 interestAfterPayment = uint256(loan.interestPaid) + preview.interestApplied;

        uint256 finalDefaultTimestamp =
            uint256(loan.startTimestamp) + Constants.MICRO_LOAN_MATURITY + Constants.PAYMENT_GRACE_PERIOD;
        if (block.timestamp >= finalDefaultTimestamp && !preview.isFullPayoff) {
            revert Microloans__FullPayoffRequired(loanId, debtBeforePayment, maxPaymentAmount);
        }

        uint256 firstDefaultTimestamp =
            uint256(loan.startTimestamp) + Constants.INTEREST_PERIOD + Constants.PAYMENT_GRACE_PERIOD;
        if (
            block.timestamp >= firstDefaultTimestamp && !preview.isFullPayoff && !preview.firstBillSatisfiedAfterPayment
        ) {
            revert Microloans__FirstBillCureRequired(
                loanId,
                loan.firstBillPrincipalTarget,
                loan.firstBillInterestTarget,
                principalAfterPayment,
                interestAfterPayment
            );
        }
    }

    function _defaultReason(ILoanLifecycle.LoanTerms storage loan) private view returns (ILoanLifecycle.DefaultReason) {
        ILoanLifecycle.LoanTerms memory loanCopy = loan;
        return _defaultReasonMemory(loanCopy);
    }

    function _defaultReasonMemory(ILoanLifecycle.LoanTerms memory loan)
        private
        view
        returns (ILoanLifecycle.DefaultReason)
    {
        if (loan.status != ILoanLifecycle.LoanStatus.ACTIVE) {
            return ILoanLifecycle.DefaultReason.NONE;
        }

        uint256 firstDefaultTimestamp =
            uint256(loan.startTimestamp) + Constants.INTEREST_PERIOD + Constants.PAYMENT_GRACE_PERIOD;
        if (block.timestamp >= firstDefaultTimestamp) {
            _settleAccrualMemory(loan, uint256(loan.startTimestamp) + Constants.INTEREST_PERIOD);
            if (!_isFirstBillSatisfied(loan, loan.principalPaid, loan.interestPaid)) {
                return ILoanLifecycle.DefaultReason.MISSED_FIRST_INSTALLMENT;
            }
        }

        uint256 finalDefaultTimestamp =
            uint256(loan.startTimestamp) + Constants.MICRO_LOAN_MATURITY + Constants.PAYMENT_GRACE_PERIOD;
        if (block.timestamp >= finalDefaultTimestamp) {
            return ILoanLifecycle.DefaultReason.MISSED_FINAL_PAYMENT;
        }

        return ILoanLifecycle.DefaultReason.NONE;
    }

    function _getExistingLoan(uint256 loanId) private view returns (ILoanLifecycle.LoanTerms storage loan) {
        if (!loanIdInitialized[loanId]) {
            revert BaseLM__InvalidLoanId(loanId);
        }
        loan = loans[loanId];
    }

    function _getExistingLoanMemory(uint256 loanId) private view returns (ILoanLifecycle.LoanTerms memory loan) {
        if (!loanIdInitialized[loanId]) {
            revert BaseLM__InvalidLoanId(loanId);
        }
        loan = loans[loanId];
    }

    function _settleAccrualMemory(ILoanLifecycle.LoanTerms memory loan, uint256 settlementTimestamp) private pure {
        uint256 lastAccrualTimestamp = loan.lastAccrualTimestamp;
        if (settlementTimestamp <= lastAccrualTimestamp) {
            return;
        }

        uint256 firstBillTimestamp = uint256(loan.startTimestamp) + Constants.INTEREST_PERIOD;
        if (!loan.firstBillCheckpointed && settlementTimestamp >= firstBillTimestamp) {
            if (lastAccrualTimestamp < firstBillTimestamp) {
                _accrueMemoryInterval(loan, firstBillTimestamp - lastAccrualTimestamp);
            }
            _checkpointFirstBillMemory(loan);
            lastAccrualTimestamp = firstBillTimestamp;
        }

        if (settlementTimestamp > lastAccrualTimestamp) {
            _accrueMemoryInterval(loan, settlementTimestamp - lastAccrualTimestamp);
        }
        loan.lastAccrualTimestamp = SafeCast.toUint40(settlementTimestamp);
    }

    function _accrueMemoryInterval(ILoanLifecycle.LoanTerms memory loan, uint256 elapsedSeconds) private pure {
        uint256 outstandingPrincipal = uint256(loan.usdcPrincipal) - uint256(loan.principalPaid);
        loan.interestAccrualNumerator = SafeCast.toUint96(
            LoanMath.accrueInterestNumerator(
                uint256(loan.interestAccrualNumerator), outstandingPrincipal, loan.interestBpsPer60Days, elapsedSeconds
            )
        );
    }

    function _checkpointFirstBillMemory(ILoanLifecycle.LoanTerms memory loan) private pure {
        uint256 principalPaid = loan.principalPaid;
        uint256 outstandingPrincipal = uint256(loan.usdcPrincipal) - principalPaid;
        (uint256 principalTarget, uint256 interestTarget) = LoanMath.calculateFirstBillTargets(
            principalPaid, outstandingPrincipal, LoanMath.calculateTotalInterestAccrued(loan.interestAccrualNumerator)
        );
        loan.firstBillPrincipalTarget = SafeCast.toUint40(principalTarget);
        loan.firstBillInterestTarget = SafeCast.toUint40(interestTarget);
        loan.firstBillCheckpointed = true;
    }

    function _paymentStatus(ILoanLifecycle.LoanTerms memory loan)
        private
        pure
        returns (ILoanLifecycle.PaymentStatus memory status)
    {
        uint256 totalInterestAccrued = LoanMath.calculateTotalInterestAccrued(loan.interestAccrualNumerator);
        uint256 startTimestamp = loan.startTimestamp;

        status = ILoanLifecycle.PaymentStatus({
            outstandingPrincipal: uint256(loan.usdcPrincipal) - uint256(loan.principalPaid),
            outstandingInterest: totalInterestAccrued - uint256(loan.interestPaid),
            totalInterestAccrued: totalInterestAccrued,
            principalPaid: loan.principalPaid,
            interestPaid: loan.interestPaid,
            firstBillPrincipalTarget: loan.firstBillPrincipalTarget,
            firstBillInterestTarget: loan.firstBillInterestTarget,
            firstBillDueTimestamp: startTimestamp == 0 ? 0 : startTimestamp + Constants.INTEREST_PERIOD,
            firstDefaultTimestamp: startTimestamp == 0
                ? 0
                : startTimestamp + Constants.INTEREST_PERIOD + Constants.PAYMENT_GRACE_PERIOD,
            maturityTimestamp: startTimestamp == 0 ? 0 : startTimestamp + Constants.MICRO_LOAN_MATURITY,
            finalDefaultTimestamp: startTimestamp == 0
                ? 0
                : startTimestamp + Constants.MICRO_LOAN_MATURITY + Constants.PAYMENT_GRACE_PERIOD,
            firstBillCheckpointed: loan.firstBillCheckpointed,
            firstBillSatisfied: _isFirstBillSatisfied(loan, loan.principalPaid, loan.interestPaid)
        });
    }

    function _previewPayment(ILoanLifecycle.LoanTerms memory loan, uint256 maxPaymentAmount)
        private
        pure
        returns (ILoanLifecycle.PaymentPreview memory preview)
    {
        uint256 outstandingPrincipal = uint256(loan.usdcPrincipal) - uint256(loan.principalPaid);
        uint256 outstandingInterest =
            LoanMath.calculateOutstandingInterest(uint256(loan.interestAccrualNumerator), uint256(loan.interestPaid));
        (uint256 actualPayment, uint256 interestApplied, uint256 principalApplied) =
            LoanMath.allocatePayment(maxPaymentAmount, outstandingInterest, outstandingPrincipal);
        uint256 principalAfterPayment = uint256(loan.principalPaid) + principalApplied;
        uint256 interestAfterPayment = uint256(loan.interestPaid) + interestApplied;
        uint256 remainingPrincipal = outstandingPrincipal - principalApplied;
        uint256 remainingInterest = outstandingInterest - interestApplied;

        // Paid principal reaches half the original, rounded up, when it covers the remaining principal.
        if (
            !loan.firstBillCheckpointed && remainingPrincipal != 0 && remainingInterest == 0
                && principalAfterPayment >= remainingPrincipal
        ) {
            _checkpointFirstBillMemory(loan);
        }

        preview = ILoanLifecycle.PaymentPreview({
            actualPaymentAmount: actualPayment,
            principalApplied: principalApplied,
            interestApplied: interestApplied,
            remainingPrincipal: remainingPrincipal,
            remainingInterest: remainingInterest,
            firstBillPrincipalTarget: loan.firstBillPrincipalTarget,
            firstBillInterestTarget: loan.firstBillInterestTarget,
            firstBillSatisfiedAfterPayment: _isFirstBillSatisfied(loan, principalAfterPayment, interestAfterPayment),
            isFullPayoff: remainingPrincipal == 0 && remainingInterest == 0
        });
    }

    function _isFirstBillSatisfied(ILoanLifecycle.LoanTerms memory loan, uint256 principalPaid, uint256 interestPaid)
        private
        pure
        returns (bool)
    {
        return loan.firstBillCheckpointed
            && LoanMath.isFirstBillSatisfied(
            principalPaid, interestPaid, loan.firstBillPrincipalTarget, loan.firstBillInterestTarget
        );
    }
}
