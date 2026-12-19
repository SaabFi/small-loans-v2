// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

import {AccessManaged} from "@openzeppelin/contracts/access/manager/AccessManaged.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";

import {ILoanLifecycle} from "../interfaces/ILoanLifecycle.sol";
import {ILoanManager} from "../interfaces/ILoanManager.sol";
import {Constants} from "../libraries/Constants.sol";
import {Microloans} from "./Microloans.sol";
import {ProtocolOwned} from "./base/ProtocolOwned.sol";

/**
 * @title LoanManager
 * @author 0xjoma.base.eth
 * @notice Assigns loan IDs and forwards operations to `Microloans`
 * @custom:security-contact security@saabfi.com
 */
contract LoanManager is ILoanManager, AccessManaged, ReentrancyGuardTransient, ProtocolOwned {
    Microloans private immutable microloansRef;
    uint256 private nextLoanId;

    /// @dev Reverts if `_microloans` is zero.
    constructor(address _microloans, address _protocol, address _initialAuthority)
        ProtocolOwned(_protocol)
        AccessManaged(_initialAuthority)
    {
        if (_microloans == address(0)) {
            revert ILoanManager.LoanManager__ZeroAddress();
        }
        microloansRef = Microloans(_microloans);
        nextLoanId = 1;
    }

    /// @inheritdoc ILoanManager
    function initializeMicroLoan(
        address borrower,
        uint256 usdcAmount,
        uint256 commitmentFee,
        uint16 commitmentFeeBps,
        uint16 interestBpsPer60Days,
        uint256 initialCbBtcPrice
    ) external override nonReentrant onlyProtocol returns (uint256 loanId) {
        if (borrower == address(0)) {
            revert ILoanLifecycle.BaseLM__InvalidBorrower(borrower);
        }
        loanId = nextLoanId;
        nextLoanId = loanId + 1;

        emit LoanApplicationCreated(borrower, loanId, usdcAmount);

        microloansRef.initializeMicroLoan(
            loanId, borrower, usdcAmount, commitmentFee, commitmentFeeBps, interestBpsPer60Days, initialCbBtcPrice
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
        result = microloansRef.recordPayment(loanId, maxPaymentAmount);
    }

    /// @inheritdoc ILoanLifecycle
    function setCollateral(uint256 loanId, uint256 collateralAmount) external override nonReentrant onlyProtocol {
        microloansRef.setCollateral(loanId, collateralAmount);
    }

    /// @inheritdoc ILoanLifecycle
    // aderyn-fp-next-line(state-change-without-event) Microloans emits LoanDefaulted.
    function processDefault(uint256 loanId) external override nonReentrant restricted {
        microloansRef.processDefault(loanId);
    }

    /// @inheritdoc ILoanLifecycle
    function completeLoan(uint256 loanId) external override nonReentrant onlyProtocol {
        microloansRef.completeLoan(loanId);
    }

    /// @inheritdoc ILoanLifecycle
    function getLoanTerms(uint256 loanId) external view override returns (ILoanLifecycle.LoanTerms memory) {
        return microloansRef.getLoanTerms(loanId);
    }

    /// @inheritdoc ILoanLifecycle
    function checkDefaultConditions(uint256 loanId)
        external
        view
        override
        returns (bool shouldDefault, ILoanLifecycle.DefaultReason reason)
    {
        (shouldDefault, reason) = microloansRef.checkDefaultConditions(loanId);
    }

    /// @inheritdoc ILoanLifecycle
    function getLoanStatus(uint256 loanId) external view override returns (ILoanLifecycle.LoanStatus) {
        return microloansRef.getLoanStatus(loanId);
    }

    /// @inheritdoc ILoanLifecycle
    function getPaymentStatus(uint256 loanId)
        external
        view
        override
        returns (ILoanLifecycle.PaymentStatus memory status)
    {
        status = microloansRef.getPaymentStatus(loanId);
    }

    /// @inheritdoc ILoanLifecycle
    function previewPayment(uint256 loanId, uint256 maxPaymentAmount)
        external
        view
        override
        returns (ILoanLifecycle.PaymentPreview memory preview)
    {
        preview = microloansRef.previewPayment(loanId, maxPaymentAmount);
    }

    /// @inheritdoc ILoanManager
    // Slither calls-loop: bounded by MAX_PAGE_SIZE; trusted internal view; tested.
    // slither-disable-next-line calls-loop
    function batchCheckDefaultConditions(uint256[] calldata loanIds)
        external
        view
        override
        returns (bool[] memory shouldDefault, ILoanLifecycle.DefaultReason[] memory reasons)
    {
        uint256 len = loanIds.length;
        if (len == 0 || len > Constants.MAX_PAGE_SIZE) {
            revert ILoanLifecycle.BaseLM__InvalidLoanAmount(len, 1, Constants.MAX_PAGE_SIZE);
        }

        shouldDefault = new bool[](len);
        reasons = new ILoanLifecycle.DefaultReason[](len);
        for (uint256 i; i < len; ++i) {
            (bool defaultFlag, ILoanLifecycle.DefaultReason reason) = microloansRef.checkDefaultConditions(loanIds[i]);

            shouldDefault[i] = defaultFlag;
            reasons[i] = reason;
        }
    }

    function _revertUnauthorized(address caller) internal pure override {
        revert ILoanManager.LoanManager__Unauthorized(caller);
    }
}
