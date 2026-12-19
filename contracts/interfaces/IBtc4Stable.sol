// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

import {ILoanLifecycle} from "./ILoanLifecycle.sol";
import {InterestModelTypes} from "../libraries/InterestModelTypes.sol";
import {ISignatureTransfer} from "@permit2/src/interfaces/ISignatureTransfer.sol";

/**
 * @title IBtc4Stable
 * @author 0xjoma.base.eth
 * @notice Interface for cbBTC-collateralized USDC microloans protocol
 * @dev 60-day microloans with a prepaid commitment and fixed-at-open interest
 * @custom:security-contact security@saabfi.com
 */
interface IBtc4Stable {
    /// @notice Preview of microloan costs before creation
    /// @param usdcLoanAmount Requested USDC loan amount
    /// @param commitmentFee Upfront commitment fee
    /// @param cbBtcCollateralRequired Required cbBTC collateral
    /// @param cbBtcPriceUsed Effective collateral price used for calculations
    /// @param commitmentFeeBps Commitment fee rate (basis points) used to compute commitmentFee
    /// @param interestBpsPer60Days Fixed cumulative-interval simple-interest rate for the 60-day term
    struct MicroLoanPreview {
        uint256 usdcLoanAmount;
        uint256 commitmentFee;
        uint256 cbBtcCollateralRequired;
        uint256 cbBtcPriceUsed;
        uint256 commitmentFeeBps;
        uint256 interestBpsPer60Days;
    }

    /// @notice Snapshot of protocol emergency status
    /// @param usdcDepegged True if USDC is currently outside the configured price band
    /// @param cbBtcDepegged True if cbBTC has depegged from BTC beyond threshold
    /// @param newLoansPaused True if new loan originations are manually paused
    /// @param collateralClaimsPaused True if borrower collateral claims are paused
    /// @param inStabilityPeriod True if protocol is waiting for USDC stability confirmation
    /// @param cbBtcInStabilityPeriod True if protocol is waiting for cbBTC stability confirmation
    /// @param stabilityTimeRemaining Seconds remaining until USDC stability confirmation completes (0 if not waiting)
    /// @param cbBtcStabilityTimeRemaining Seconds until cbBTC stability confirmation completes (0 if not waiting)
    /// @param lastDepegTrigger Timestamp when the most recent USDC depeg was detected (0 if never)
    /// @param lastCbBtcDepegTrigger Timestamp when the most recent cbBTC depeg was detected (0 if never)
    /// @param recoveryTime Timestamp when the USDC peg was last restored (0 if currently depegged or never recovered)
    /// @param cbBtcRecoveryTime Timestamp of last cbBTC peg restoration (0 if depegged or never)
    /// @param twapObservationWarmup True if TWAP is rebuilding observations after a depeg or stale update gap
    /// @param twapObservationWarmupCount Observations recorded during the current TWAP rebuild
    /// @param twapObservationWarmupRequiredCount Observations required to complete each TWAP warm-up
    /// @param cbBtcConsecutiveHealthyPrints Consecutive in-band cbBTC prints seen while recovering
    /// @param requiredHealthyPrints In-band cbBTC prints required before recovery starts
    struct EmergencyStatus {
        bool usdcDepegged;
        bool cbBtcDepegged;
        bool newLoansPaused;
        bool collateralClaimsPaused;
        bool inStabilityPeriod;
        bool cbBtcInStabilityPeriod;
        uint256 stabilityTimeRemaining;
        uint256 cbBtcStabilityTimeRemaining;
        uint256 lastDepegTrigger;
        uint256 lastCbBtcDepegTrigger;
        uint256 recoveryTime;
        uint256 cbBtcRecoveryTime;
        bool twapObservationWarmup;
        uint16 twapObservationWarmupCount;
        uint16 twapObservationWarmupRequiredCount;
        uint8 cbBtcConsecutiveHealthyPrints;
        uint8 requiredHealthyPrints;
    }

    /// @notice Emitted when a new microloan is created
    /// @param borrower Borrower address
    /// @param loanId Loan identifier
    /// @param usdcLoanAmount USDC loan amount
    /// @param cbBtcCollateralAmount cbBTC collateral amount
    /// @param commitmentFeeCollected Upfront commitment fee collected (6 decimals)
    /// @param cbBtcPriceAtLoanCreation Effective collateral price used at origination (8 decimals)
    /// @param commitmentFeeBps Commitment fee rate quoted at origination (basis points)
    /// @param interestBpsPer60Days Interest rate locked at origination for the 60-day term
    /// @param commitmentRecipient Safe that received the prepaid commitment
    event MicroLoanInitiated(
        address indexed borrower,
        uint256 indexed loanId,
        uint256 indexed usdcLoanAmount,
        uint256 cbBtcCollateralAmount,
        uint256 commitmentFeeCollected,
        uint256 cbBtcPriceAtLoanCreation,
        uint256 commitmentFeeBps,
        uint256 interestBpsPer60Days,
        address commitmentRecipient
    );

    /// @notice Emitted when a USDC payment is split between interest and principal
    /// @param loanId Loan identifier
    /// @param borrower Borrower making the payment
    /// @param actualPaymentAmount Total USDC applied
    /// @param principalApplied USDC principal routed to the LendingPool
    /// @param interestApplied USDC interest routed to the TokenJar
    /// @param remainingPrincipal Principal remaining after the payment
    /// @param remainingInterest Accrued interest remaining after the payment
    /// @param interestRecipient TokenJar that received the interest component
    event USDCPaymentMade(
        uint256 indexed loanId,
        address indexed borrower,
        uint256 actualPaymentAmount,
        uint256 principalApplied,
        uint256 interestApplied,
        uint256 remainingPrincipal,
        uint256 remainingInterest,
        address interestRecipient
    );

    /// @notice Emitted when a loan defaults
    /// @dev Triggered after the first-installment or final-payment grace deadline is missed
    /// @param loanId Loan identifier
    /// @param borrower Borrower address
    /// @param cbBtcCollateralAmount cbBTC collateral seized
    /// @param remainingBalance Unpaid USDC principal written off at default
    event USDCLoanDefaulted(
        uint256 indexed loanId,
        address indexed borrower,
        uint256 indexed cbBtcCollateralAmount,
        uint256 remainingBalance
    );

    /// @notice Emitted when collateral is returned after full repayment
    /// @param loanId Loan identifier
    /// @param borrower Borrower address
    /// @param cbBtcCollateralAmount cbBTC collateral returned
    event CollateralReturned(uint256 indexed loanId, address indexed borrower, uint256 indexed cbBtcCollateralAmount);

    /// @notice Emitted when collateral claims are paused
    /// @param operator Authorized operator address
    event CollateralClaimsPaused(address indexed operator);

    /// @notice Emitted when collateral claims are unpaused
    /// @param operator Authorized operator address
    event CollateralClaimsUnpaused(address indexed operator);

    /// @notice Emitted when the dynamic interest configuration is replaced
    /// @param prev Previous configuration
    /// @param next New configuration
    event DynamicInterestConfigUpdated(
        InterestModelTypes.DynamicInterestConfig prev, InterestModelTypes.DynamicInterestConfig next
    );

    /// @notice Emitted when the fixed commitment fee changes
    /// @param oldCommitmentFeeBps Previous commitment fee (basis points)
    /// @param newCommitmentFeeBps New commitment fee (basis points)
    event CommitmentFeeBpsUpdated(uint256 indexed oldCommitmentFeeBps, uint256 indexed newCommitmentFeeBps);

    /// @notice Emitted when collateralization ratio is updated
    /// @param oldRatioBps Previous ratio (basis points)
    /// @param newRatioBps New ratio (basis points)
    event CollateralRatioUpdated(uint256 indexed oldRatioBps, uint256 indexed newRatioBps);

    /// @notice Emitted when the prepaid commitment is sent directly to the current Safe
    /// @param borrower Borrower address
    /// @param recipient Safe that received the commitment
    /// @param amount Commitment amount (6 decimals)
    event CommitmentFeePaid(address indexed borrower, address indexed recipient, uint256 amount);

    /// @notice Emitted when TWAP pricing is activated
    /// @param twapOracleAddress Address of the TWAP oracle
    event TWAPPricingActivated(address indexed twapOracleAddress);

    /// @notice Emitted when new loan originations are paused
    /// @param admin Authorized operator address
    event NewLoansPaused(address indexed admin);

    /// @notice Emitted when new loan originations are unpaused
    /// @param admin Authorized operator address
    event NewLoansUnpaused(address indexed admin);

    /// @notice Emitted when cbBTC forwarding to Safe wallet fails during default
    /// @param loanId Loan that defaulted
    /// @param cbBtcCollateralAmount Amount that could not be forwarded (held in Treasury)
    event CollateralForwardFailed(uint256 indexed loanId, uint256 cbBtcCollateralAmount);

    /// @notice Thrown when loan amount is outside valid range
    /// @param usdcLoanAmount Requested USDC amount
    /// @param minUsdcLoanAmount Minimum allowed ($1)
    /// @param maxUsdcLoanAmount Maximum allowed ($1,000)
    error Btc4Stable__InvalidUSDCLoanAmount(
        uint256 usdcLoanAmount, uint256 minUsdcLoanAmount, uint256 maxUsdcLoanAmount
    );

    /// @notice Thrown when an invalid address is provided
    /// @param provided Invalid address
    error Btc4Stable__InvalidAddress(address provided);

    /// @notice Thrown when caller lacks required permissions
    /// @param caller Unauthorized caller address
    error Btc4Stable__UnauthorizedCaller(address caller);

    /// @notice Thrown when attempting to seize collateral for non-defaulted loan
    /// @param loanId Loan identifier
    /// @param status Current loan status
    error Btc4Stable__LoanNotDefaulted(uint256 loanId, ILoanLifecycle.LoanStatus status);

    /// @notice Thrown when attempting to release non-existent collateral
    /// @param loanId Loan identifier
    error Btc4Stable__NoCollateralToRelease(uint256 loanId);

    /// @notice Thrown when collateral claims are paused
    error Btc4Stable__CollateralClaimsPaused();

    /// @notice Thrown when the quoted commitment fee exceeds the borrower's slippage tolerance
    /// @param actualFeeBps Quoted fee rate (basis points)
    /// @param maxFeeBps Caller-supplied maximum acceptable fee rate (basis points)
    error Btc4Stable__CommitmentFeeSlippage(uint256 actualFeeBps, uint256 maxFeeBps);

    /// @notice Thrown when the quoted interest rate exceeds the borrower's slippage tolerance
    /// @param actualInterestBps Quoted interest rate for the 60-day term
    /// @param maxInterestBps Caller-supplied maximum acceptable interest rate
    error Btc4Stable__InterestRateSlippage(uint256 actualInterestBps, uint256 maxInterestBps);

    /// @notice Thrown when the quoted cbBTC collateral exceeds the borrower-supplied cap
    error Btc4Stable__CollateralSlippage(uint256 actualCollateral, uint256 maxCollateral);

    /// @notice Thrown when the current Safe differs from the borrower-approved commitment recipient
    error Btc4Stable__CommitmentRecipientMismatch(address expectedRecipient, address currentRecipient);

    /// @notice Thrown when the permanent TokenJar differs from the borrower-approved interest recipient
    error Btc4Stable__InterestRecipientMismatch(address expectedRecipient, address currentRecipient);

    /// @notice Thrown when the interest-first allocation violates borrower component bounds
    error Btc4Stable__PaymentComponentSlippage(
        uint256 principalApplied,
        uint256 minimumPrincipalApplied,
        uint256 interestApplied,
        uint256 maximumInterestApplied
    );

    /// @notice Thrown when a repayment Permit2 batch does not contain exactly two entries
    error Btc4Stable__InvalidPaymentPermitLength(uint256 providedLength);

    /// @notice Thrown when a repayment Permit2 entry is not USDC
    error Btc4Stable__InvalidPaymentPermitToken(uint256 index, address providedToken);

    /// @notice Thrown when a repayment Permit2 entry cannot cover its allocated component
    error Btc4Stable__InsufficientPaymentPermitAmount(uint256 index, uint256 providedAmount, uint256 requiredAmount);

    /// @notice Thrown when a proposed dynamic interest configuration violates ordering or bounds
    error Btc4Stable__InvalidInterestConfig();

    /// @notice Thrown when the fixed commitment fee is outside valid bounds
    /// @param provided Invalid commitment fee (basis points)
    /// @param minBps Minimum allowed commitment fee (basis points)
    /// @param maxBps Maximum allowed commitment fee (basis points)
    error Btc4Stable__InvalidCommitmentFeeBps(uint256 provided, uint256 minBps, uint256 maxBps);

    /// @notice Thrown when collateralization ratio is outside valid bounds
    /// @param provided Invalid ratio (basis points)
    /// @param minBps Minimum allowed (basis points)
    /// @param maxBps Maximum allowed (basis points)
    error Btc4Stable__InvalidCollateralRatio(uint256 provided, uint256 minBps, uint256 maxBps);

    /// @notice Thrown when time-weighted average pricing is required but not set up
    error Btc4Stable__TWAPRequired();

    /// @notice Thrown when TWAP oracle is not ready
    /// @param reason Failure reason
    error Btc4Stable__TwapOracleNotReady(string reason);

    /// @notice Thrown when TWAP pricing has already been activated
    error Btc4Stable__TwapPricingAlreadyActive();

    /// @notice Thrown when lending pool has insufficient liquidity
    /// @param requested Requested USDC amount
    /// @param available Available USDC amount
    error Btc4Stable__InsufficientLiquidity(uint256 requested, uint256 available);

    /// @notice Thrown when an invalid amount is provided
    /// @param amount Invalid amount
    error Btc4Stable__InvalidAmount(uint256 amount);

    /// @notice Thrown when USDC reports invalid decimals
    /// @param reportedDecimals Reported decimals value
    error Btc4Stable__InvalidUSDCDecimals(uint8 reportedDecimals);

    /// @notice Thrown when cbBTC reports invalid decimals
    /// @param reportedDecimals Reported decimals value
    error Btc4Stable__InvalidCbBtcDecimals(uint8 reportedDecimals);

    /// @notice Thrown when token decimals are unavailable
    /// @param token Token address
    error Btc4Stable__TokenDecimalsUnavailable(address token);

    /// @notice Thrown when new loan origination is paused by guardian
    error Btc4Stable__NewLoansPaused();

    /// @notice Thrown when USDC has lost its $1 peg
    error Btc4Stable__USDCDepegged();

    /// @notice Thrown when protocol is in USDC stability recovery period
    error Btc4Stable__USDCStabilityPeriodActive();

    /// @notice Thrown when cbBTC has depegged from BTC
    error Btc4Stable__CbBtcDepegged();

    /// @notice Thrown when protocol is in cbBTC stability recovery period
    error Btc4Stable__CbBtcStabilityPeriodActive();

    /// @notice Creates a fixed-rate 60-day microloan with a prepaid non-refundable commitment
    /// @param usdcLoanAmount USDC amount to borrow ($1-$1,000)
    /// @param maxCommitmentFeeBps Borrower-supplied slippage cap on the commitment fee rate
    /// @param maxInterestBps Borrower-supplied slippage cap on the 60-day term interest rate
    /// @param maxCollateralAmount Borrower-supplied slippage cap on the cbBTC collateral amount
    /// @param expectedCommitmentRecipient Borrower-approved Safe that must receive the commitment
    /// @param permit Permit2 batch-transfer payload
    /// @param signature Permit2 signature
    /// @return loanId Loan identifier
    function initializeMicroLoan(
        uint256 usdcLoanAmount,
        uint256 maxCommitmentFeeBps,
        uint256 maxInterestBps,
        uint256 maxCollateralAmount,
        address expectedCommitmentRecipient,
        ISignatureTransfer.PermitBatchTransferFrom calldata permit,
        bytes calldata signature
    ) external returns (uint256 loanId);

    /// @notice Applies a bounded interest-first payment and atomically routes both components
    /// @param loanId Loan identifier
    /// @param maxPaymentAmount Maximum total USDC the borrower authorizes
    /// @param minPrincipalApplied Minimum principal component the borrower accepts
    /// @param maxInterestApplied Maximum interest component the borrower accepts
    /// @param expectedInterestRecipient Borrower-approved permanent TokenJar
    /// @param permit Ordered Permit2 batch: interest first, principal second
    /// @param signature Permit2 signature
    function makeUsdcPayment(
        uint256 loanId,
        uint256 maxPaymentAmount,
        uint256 minPrincipalApplied,
        uint256 maxInterestApplied,
        address expectedInterestRecipient,
        ISignatureTransfer.PermitBatchTransferFrom calldata permit,
        bytes calldata signature
    ) external;

    /// @notice Claims cbBTC collateral after full repayment
    /// @param loanId Loan identifier
    function claimCollateral(uint256 loanId) external;

    /// @notice Processes canonical stored accounting for a loan already marked DEFAULTED
    /// @dev Protocol-only; callable only by Microloans after its default transition
    /// @param loanId Loan identifier
    function handleLoanDefault(uint256 loanId) external;

    /// @notice Replaces the dynamic interest configuration
    /// @dev Admin-only. Commits drifted state under the old config first, then applies bounds.
    /// @param next New configuration
    function setDynamicInterestConfig(InterestModelTypes.DynamicInterestConfig calldata next) external;

    /// @notice Updates the fixed commitment fee
    /// @dev Admin-only
    /// @param newBps New commitment fee (basis points)
    function setCommitmentFeeBps(uint16 newBps) external;

    /// @notice Permissionless commit of drifted interest-model state at the current spot utilization
    function syncDynamicInterestState() external;

    /// @notice Updates collateralization ratio
    /// @dev Admin-only
    /// @param newBps New ratio (basis points)
    function setCollateralRatioBps(uint256 newBps) external;

    /// @notice Activates TWAP pricing after the immutable TWAP oracle has enough history
    /// @dev Admin-only
    function activateTwapPricing() external;

    /// @notice Updates TWAP price
    /// @dev Callable by anyone
    function updateTwapPrice() external;

    /// @notice Pauses new loan originations
    /// @dev Guardian-only; repayments, defaults, TWAP updates, and unpaused claims remain allowed
    function pauseNewLoans() external;

    /// @notice Unpauses new loan originations
    /// @dev UNPAUSE-role-only
    function unpauseNewLoans() external;

    /// @notice Pauses borrower collateral claims
    /// @dev Guardian-only; repayments and defaults remain allowed
    function pauseCollateralClaims() external;

    /// @notice Unpauses borrower collateral claims
    /// @dev UNPAUSE-role-only
    function unpauseCollateralClaims() external;

    /// @notice Returns complete loan information
    /// @param loanId Loan identifier
    /// @return loanTerms Complete loan terms
    function getLoanTerms(uint256 loanId) external view returns (ILoanLifecycle.LoanTerms memory loanTerms);

    /// @notice Returns accrued debt and installment status for a loan
    /// @param loanId Loan identifier
    /// @return status Current payment and deadline status
    function getPaymentStatus(uint256 loanId) external view returns (ILoanLifecycle.PaymentStatus memory status);

    /// @notice Previews the exact interest-first allocation for a bounded payment
    /// @param loanId Loan identifier
    /// @param maxPaymentAmount Maximum total USDC the borrower authorizes
    /// @return preview Exact payment components and remaining debt
    function previewPayment(uint256 loanId, uint256 maxPaymentAmount)
        external
        view
        returns (ILoanLifecycle.PaymentPreview memory preview);

    /// @notice Returns system emergency status
    /// @return status Emergency status including depeg tracking and pause state
    function getSystemState() external view returns (EmergencyStatus memory status);

    /// @notice Returns current cbBTC price
    /// @return price TWAP price (8 decimals)
    function getCbBtcPrice() external view returns (uint256 price);

    /// @notice Previews microloan costs before creation
    /// @dev Reverts for view-checkable origination gates: TWAP readiness,
    /// pause/depeg/stability state, current feed depeg, amount bounds, liquidity,
    /// and sequencer/feed freshness. Slippage bounds are not enforced; callers
    /// compare returned commitment, interest, and collateral values.
    /// @param usdcAmount USDC amount to borrow ($1-$1,000)
    /// @return preview Cost breakdown
    function previewMicroLoan(uint256 usdcAmount) external view returns (MicroLoanPreview memory preview);

    /// @notice Returns the simple-interest rate that would be locked for `usdcAmount`
    /// @dev Permissive what-if cumulative-curve quote. It does not enforce amount, pause, or depeg gates;
    ///      an empty pool or amount above live liquidity returns the configured maximum. Use `previewMicroLoan`
    ///      for an origination-parity quote.
    /// @param usdcAmount USDC amount to borrow (6 decimals)
    /// @return interestBps Interest rate for the fixed 60-day term (basis points)
    function getInterestBps(uint256 usdcAmount) external view returns (uint256 interestBps);

    /// @notice Returns the current fixed commitment fee in basis points
    function commitmentFeeBps() external view returns (uint16);

    /// @notice Returns the current initial collateralization ratio in basis points
    function collateralRatioBps() external view returns (uint256);

    /// @notice Returns the permanent TokenJar that receives loan interest
    function tokenJar() external view returns (address);

    /// @notice Returns the active dynamic interest configuration
    function getDynamicInterestConfig() external view returns (InterestModelTypes.DynamicInterestConfig memory);

    /// @notice Returns the current drifted marginal interest rate at target utilization, in basis points
    function interestAtTargetBps() external view returns (uint256);

    /// @notice Returns the current decayed bad-debt stress surcharge in basis points
    function badDebtStressBps() external view returns (uint256);

    /// @notice Returns minimum loan amount
    /// @return minAmount Minimum USDC amount ($1)
    function minUsdcLoanAmount() external pure returns (uint256 minAmount);

    /// @notice Returns maximum loan amount
    /// @return maxAmount Maximum USDC amount ($1,000)
    function maxUsdcLoanAmount() external pure returns (uint256 maxAmount);

    /// @notice Returns collateralization ratio bounds
    /// @return minBps Minimum ratio (basis points)
    /// @return maxBps Maximum ratio (basis points)
    function getCollateralRatioBounds() external pure returns (uint256 minBps, uint256 maxBps);
}
