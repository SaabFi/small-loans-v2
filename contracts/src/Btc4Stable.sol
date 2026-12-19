// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

import {AccessManaged} from "@openzeppelin/contracts/access/manager/AccessManaged.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";

import {IBtc4Stable} from "../interfaces/IBtc4Stable.sol";
import {ICollateralVault} from "../interfaces/ICollateralVault.sol";
import {ILoanLifecycle} from "../interfaces/ILoanLifecycle.sol";
import {IPriceOracle} from "../interfaces/IPriceOracle.sol";
import {ITwapOracle} from "../interfaces/ITwapOracle.sol";
import {ISignatureTransfer} from "@permit2/src/interfaces/ISignatureTransfer.sol";

import {Constants} from "../libraries/Constants.sol";
import {InterestModelTypes} from "../libraries/InterestModelTypes.sol";

import {LendingPool} from "./LendingPool.sol";
import {LoanManager} from "./LoanManager.sol";
import {Microloans} from "./Microloans.sol";
import {OriginationPolicy} from "./OriginationPolicy.sol";
import {Treasury} from "./Treasury.sol";

/**
 * @title BTC4Stable
 * @author 0xjoma.base.eth
 * @notice User and administrator facade for cbBTC-collateralized USDC loans
 * @dev Coordinates lifecycle, token routing, and emergency controls while specialized
 *      contracts own pricing, origination policy, liquidity, and loan state.
 * @custom:security-contact security@saabfi.com
 */
contract Btc4Stable is IBtc4Stable, AccessManaged, ReentrancyGuardTransient {
    using SafeERC20 for IERC20;

    /// @notice Internal same-state quote used by loan preview and origination
    struct LoanQuote {
        uint256 effectivePrice;
        uint256 collateralAmount;
        uint256 sustainedU;
        uint256 interestBps;
        uint256 commitmentFee;
        uint16 commitmentFeeBps;
    }

    /// @notice Internal payment allocation retained across atomic routing steps
    struct PaymentExecution {
        uint256 actualPaymentAmount;
        uint256 principalApplied;
        uint256 interestApplied;
        uint256 remainingPrincipal;
        uint256 remainingInterest;
        uint256 sustainedUtilizationBps;
    }

    /// @notice ERC20 token used as cbBTC collateral for microloans
    IERC20 public immutable cbBtc;
    /// @notice ERC20 token representing the USDC asset lent to borrowers
    IERC20 public immutable usdc;
    /// @notice Lending pool that supplies and tracks protocol USDC liquidity
    LendingPool public immutable lendingPool;
    /// @notice Loan manager coordinating loan lifecycle and keeper workflows
    LoanManager public immutable loanManager;
    /// @notice Microloans contract handling per-loan state machine logic
    Microloans public immutable microloans;
    /// @notice Treasury contract that records defaults and resolves the current Safe
    Treasury public immutable treasury;
    /// @notice Collateral vault holding cbBTC pledged for active loans
    ICollateralVault public immutable vault;
    /// @notice Price oracle providing spot pricing and USDC depeg monitoring
    IPriceOracle public immutable priceOracle;
    /// @notice Permit2 router used for signature-based transfers
    ISignatureTransfer public immutable permit2;
    /// @notice TWAP oracle used to derive collateralization requirements
    ITwapOracle public immutable twapOracle;
    /// @notice Assetless commitment-fee and initial-collateral policy
    OriginationPolicy public immutable originationPolicy;
    /// @notice Permanent TokenJar that receives repayment interest
    address public immutable override tokenJar;

    /// @notice Whether TWAP pricing has been activated after initial history warm-up
    bool public twapPricingActive;
    /// @notice Whether borrower collateral claims are paused
    bool public collateralClaimsPaused;
    /// @notice Whether new loan originations are manually paused
    bool private newLoansPaused;

    /// @dev Reverts if any constructor address is zero.
    constructor(
        address initialAuthority,
        address loanManagerAddress,
        address cbBtcAddress,
        address usdcAddress,
        address priceOracleAddress,
        address twapOracleAddress,
        address vaultAddress,
        address treasuryAddress,
        address lendingPoolAddress,
        address microloansAddress,
        address tokenJarAddress,
        address permit2Address
    ) AccessManaged(initialAuthority) {
        if (
            loanManagerAddress == address(0) || cbBtcAddress == address(0) || usdcAddress == address(0)
                || priceOracleAddress == address(0) || twapOracleAddress == address(0) || vaultAddress == address(0)
                || treasuryAddress == address(0) || lendingPoolAddress == address(0) || microloansAddress == address(0)
                || tokenJarAddress == address(0) || permit2Address == address(0)
        ) {
            revert Btc4Stable__InvalidAddress(address(0));
        }

        loanManager = LoanManager(loanManagerAddress);
        cbBtc = IERC20(cbBtcAddress);
        usdc = IERC20(usdcAddress);
        priceOracle = IPriceOracle(priceOracleAddress);
        twapOracle = ITwapOracle(twapOracleAddress);
        vault = ICollateralVault(vaultAddress);
        treasury = Treasury(treasuryAddress);
        lendingPool = LendingPool(lendingPoolAddress);
        microloans = Microloans(microloansAddress);
        originationPolicy = new OriginationPolicy(address(this));
        tokenJar = tokenJarAddress;
        permit2 = ISignatureTransfer(permit2Address);

        _validateUsdcDecimals(usdcAddress);
        _validateCbBtcDecimals(cbBtcAddress);
    }

    /// @inheritdoc IBtc4Stable
    // Slither: nonReentrant; canonical Permit2 (no hooks); downstream calls protocol-gated;
    // commitment and interest quotes capped via independent slippage checks;
    // timestamps used only for depeg stability windows.
    // slither-disable-next-line reentrancy-no-eth,timestamp
    function initializeMicroLoan(
        uint256 usdcLoanAmount,
        uint256 maxCommitmentFeeBps,
        uint256 maxInterestBps,
        uint256 maxCollateralAmount,
        address expectedCommitmentRecipient,
        ISignatureTransfer.PermitBatchTransferFrom calldata permit,
        bytes calldata signature
    ) external override nonReentrant returns (uint256 loanId) {
        _requireTwapPricingActive();
        uint256 currentPrice = _effectiveOriginationPrice(_validateOrigination());

        _validateMicroLoanAmount(usdcLoanAmount);
        _validateLoanPrerequisites(usdcLoanAmount);

        uint256 sustainedU = lendingPool.getSpotUtilizationRate();
        LoanQuote memory quote = _quoteMicroLoan(usdcLoanAmount, currentPrice, sustainedU);

        uint256 fixedCommitmentFeeBps = quote.commitmentFeeBps;
        if (fixedCommitmentFeeBps > maxCommitmentFeeBps) {
            revert Btc4Stable__CommitmentFeeSlippage(fixedCommitmentFeeBps, maxCommitmentFeeBps);
        }
        if (quote.interestBps > maxInterestBps) {
            revert Btc4Stable__InterestRateSlippage(quote.interestBps, maxInterestBps);
        }
        if (quote.collateralAmount > maxCollateralAmount) {
            revert Btc4Stable__CollateralSlippage(quote.collateralAmount, maxCollateralAmount);
        }

        address commitmentRecipient = treasury.safeWallet();
        if (expectedCommitmentRecipient != commitmentRecipient) {
            revert Btc4Stable__CommitmentRecipientMismatch(expectedCommitmentRecipient, commitmentRecipient);
        }

        _validateInitPermit(permit, quote.commitmentFee, quote.collateralAmount);
        _transferOrigination(permit, signature, quote, commitmentRecipient);
        vault.validateCreditedCollateral(quote.collateralAmount);
        loanId =
            _finalizeOrigination(usdcLoanAmount, quote, commitmentRecipient, SafeCast.toUint16(fixedCommitmentFeeBps));
    }

    /// @inheritdoc IBtc4Stable
    // Slither reentrancy-benign: nonReentrant; no user callback after canonical Permit2 pull;
    // the pool atomically commits its interest-model snapshot before principal accounting.
    // slither-disable-next-line reentrancy-benign
    function makeUsdcPayment(
        uint256 loanId,
        uint256 maxPaymentAmount,
        uint256 minPrincipalApplied,
        uint256 maxInterestApplied,
        address expectedInterestRecipient,
        ISignatureTransfer.PermitBatchTransferFrom calldata permit,
        bytes calldata signature
    ) external override nonReentrant {
        ILoanLifecycle.LoanTerms memory loan = _getExistingLoanTerms(loanId);
        _requireBorrower(loan, msg.sender);

        address interestRecipient = tokenJar;
        if (expectedInterestRecipient != interestRecipient) {
            revert Btc4Stable__InterestRecipientMismatch(expectedInterestRecipient, interestRecipient);
        }

        PaymentExecution memory execution;
        execution.sustainedUtilizationBps = lendingPool.getSpotUtilizationRate();
        ILoanLifecycle.PaymentPreview memory preview = loanManager.recordPayment(loanId, maxPaymentAmount);
        execution.actualPaymentAmount = preview.actualPaymentAmount;
        execution.principalApplied = preview.principalApplied;
        execution.interestApplied = preview.interestApplied;
        execution.remainingPrincipal = preview.remainingPrincipal;
        execution.remainingInterest = preview.remainingInterest;

        if (execution.principalApplied < minPrincipalApplied || execution.interestApplied > maxInterestApplied) {
            revert Btc4Stable__PaymentComponentSlippage(
                execution.principalApplied, minPrincipalApplied, execution.interestApplied, maxInterestApplied
            );
        }

        _validatePaymentPermit(permit, execution.interestApplied, execution.principalApplied);
        _transferPayment(permit, signature, execution.interestApplied, execution.principalApplied, interestRecipient);

        if (execution.principalApplied > 0) {
            lendingPool.repayPrincipal(execution.principalApplied, execution.sustainedUtilizationBps);
        }

        emit USDCPaymentMade(
            loanId,
            msg.sender,
            execution.actualPaymentAmount,
            execution.principalApplied,
            execution.interestApplied,
            execution.remainingPrincipal,
            execution.remainingInterest,
            interestRecipient
        );
    }

    /// @inheritdoc IBtc4Stable
    function claimCollateral(uint256 loanId) external override nonReentrant {
        _requireCollateralClaimsOpen();

        ILoanLifecycle.LoanTerms memory loan = _getExistingLoanTerms(loanId);
        _requireBorrower(loan, msg.sender);

        ILoanLifecycle.LoanStatus status = loanManager.getLoanStatus(loanId);
        if (status != ILoanLifecycle.LoanStatus.REPAID) {
            revert Btc4Stable__NoCollateralToRelease(loanId);
        }

        ICollateralVault.CollateralInfo memory collateralInfo = vault.getCollateralInfo(loanId);

        loanManager.completeLoan(loanId);
        vault.releaseCollateral(loanId, msg.sender);

        emit CollateralReturned(loanId, msg.sender, collateralInfo.amount);
    }

    /// @inheritdoc IBtc4Stable
    function handleLoanDefault(uint256 loanId) external override nonReentrant {
        if (msg.sender != address(microloans)) {
            revert Btc4Stable__UnauthorizedCaller(msg.sender);
        }

        ILoanLifecycle.LoanTerms memory loan = _getExistingLoanTerms(loanId);
        if (loan.status != ILoanLifecycle.LoanStatus.DEFAULTED) {
            revert Btc4Stable__LoanNotDefaulted(loanId, loan.status);
        }

        ICollateralVault.CollateralInfo memory collateralInfo = vault.getCollateralInfo(loanId);
        uint256 unpaidPrincipal = uint256(loan.usdcPrincipal) - uint256(loan.principalPaid);

        _handleLoanDefault(loanId, loan.borrower, collateralInfo.amount, unpaidPrincipal);
    }

    /// @inheritdoc IBtc4Stable
    function setDynamicInterestConfig(InterestModelTypes.DynamicInterestConfig calldata next)
        external
        override
        restricted
    {
        InterestModelTypes.DynamicInterestConfig memory prev = lendingPool.getDynamicInterestConfig();
        lendingPool.setDynamicInterestConfig(next);
        emit DynamicInterestConfigUpdated(prev, next);
    }

    /// @inheritdoc IBtc4Stable
    function setCommitmentFeeBps(uint16 newBps) external override restricted {
        uint256 currentBps = originationPolicy.commitmentFeeBps();
        if (newBps != currentBps) {
            originationPolicy.setCommitmentFeeBps(newBps);
            emit CommitmentFeeBpsUpdated(currentBps, newBps);
        }
    }

    /// @inheritdoc IBtc4Stable
    function syncDynamicInterestState() external override {
        lendingPool.syncDynamicInterestState();
    }

    /// @inheritdoc IBtc4Stable
    function setCollateralRatioBps(uint256 newBps) external override restricted {
        uint256 currentRatio = originationPolicy.collateralRatioBps();
        if (newBps != currentRatio) {
            originationPolicy.setCollateralRatioBps(newBps);
            emit CollateralRatioUpdated(currentRatio, newBps);
        }
    }

    /// @inheritdoc IBtc4Stable
    function activateTwapPricing() external restricted {
        if (twapPricingActive) {
            revert Btc4Stable__TwapPricingAlreadyActive();
        }

        twapPricingActive = true;

        (bool canCalculate, string memory reason) = twapOracle.canCalculateTwap(Constants.TWAP_PERIOD);
        if (!canCalculate) {
            revert Btc4Stable__TwapOracleNotReady(reason);
        }

        emit TWAPPricingActivated(address(twapOracle));
    }

    /// @inheritdoc IBtc4Stable
    function updateTwapPrice() external {
        try twapOracle.updatePrice() {} catch {}
    }

    /// @inheritdoc IBtc4Stable
    function pauseNewLoans() external override nonReentrant restricted {
        if (!newLoansPaused) {
            newLoansPaused = true;
            emit NewLoansPaused(msg.sender);
        }
    }

    /// @inheritdoc IBtc4Stable
    function unpauseNewLoans() external override nonReentrant restricted {
        if (newLoansPaused) {
            newLoansPaused = false;
            emit NewLoansUnpaused(msg.sender);
        }
    }

    /// @inheritdoc IBtc4Stable
    function pauseCollateralClaims() external override nonReentrant restricted {
        if (!collateralClaimsPaused) {
            collateralClaimsPaused = true;
            emit CollateralClaimsPaused(msg.sender);
        }
    }

    /// @inheritdoc IBtc4Stable
    function unpauseCollateralClaims() external override nonReentrant restricted {
        if (collateralClaimsPaused) {
            delete collateralClaimsPaused;
            emit CollateralClaimsUnpaused(msg.sender);
        }
    }

    /// @inheritdoc IBtc4Stable
    function getSystemState() external view returns (IBtc4Stable.EmergencyStatus memory status) {
        IPriceOracle.DepegStatus memory oracleStatus = priceOracle.getDepegStatus();
        status.usdcDepegged = oracleStatus.usdcDepegged;
        status.cbBtcDepegged = oracleStatus.cbBtcDepegged;
        status.newLoansPaused = newLoansPaused;
        status.collateralClaimsPaused = collateralClaimsPaused;
        status.inStabilityPeriod = oracleStatus.usdcInStabilityPeriod;
        status.cbBtcInStabilityPeriod = oracleStatus.cbBtcInStabilityPeriod;
        status.stabilityTimeRemaining = oracleStatus.usdcStabilityTimeRemaining;
        status.cbBtcStabilityTimeRemaining = oracleStatus.cbBtcStabilityTimeRemaining;
        status.lastDepegTrigger = oracleStatus.lastUsdcDepegTrigger;
        status.lastCbBtcDepegTrigger = oracleStatus.lastCbBtcDepegTrigger;
        status.recoveryTime = oracleStatus.usdcRecoveryTime;
        status.cbBtcRecoveryTime = oracleStatus.cbBtcRecoveryTime;
        status.cbBtcConsecutiveHealthyPrints = oracleStatus.cbBtcConsecutiveHealthyPrints;
        status.requiredHealthyPrints = oracleStatus.requiredHealthyPrints;

        (bool twapWarmup, uint16 twapCount, uint16 twapRequired) = twapOracle.getObservationWarmupStatus();
        if (oracleStatus.lastCbBtcDepegTrigger > twapOracle.lastHandledCbBtcDepegTrigger()) {
            status.twapObservationWarmup = true;
            status.twapObservationWarmupCount = 0;
            status.twapObservationWarmupRequiredCount = twapRequired;
        } else {
            status.twapObservationWarmup = twapWarmup;
            status.twapObservationWarmupCount = twapCount;
            status.twapObservationWarmupRequiredCount = twapRequired;
        }
    }

    /// @inheritdoc IBtc4Stable
    function getLoanTerms(uint256 loanId) external view override returns (ILoanLifecycle.LoanTerms memory) {
        return loanManager.getLoanTerms(loanId);
    }

    /// @inheritdoc IBtc4Stable
    function getPaymentStatus(uint256 loanId)
        external
        view
        override
        returns (ILoanLifecycle.PaymentStatus memory status)
    {
        status = loanManager.getPaymentStatus(loanId);
    }

    /// @inheritdoc IBtc4Stable
    function previewPayment(uint256 loanId, uint256 maxPaymentAmount)
        external
        view
        override
        returns (ILoanLifecycle.PaymentPreview memory preview)
    {
        preview = loanManager.previewPayment(loanId, maxPaymentAmount);
    }

    /// @inheritdoc IBtc4Stable
    // Slither timestamp: view-only quote path checks oracle/TWAP freshness windows.
    // slither-disable-next-line timestamp
    function previewMicroLoan(uint256 usdcAmount) external view override returns (IBtc4Stable.MicroLoanPreview memory) {
        _requireTwapPricingActive();

        (uint256 cbBtcSpotPrice, bool usdcWouldDepeg, bool cbBtcWouldDepeg) =
            priceOracle.previewOriginationOracleState();
        _validateOriginationView(usdcWouldDepeg, cbBtcWouldDepeg);

        uint256 cbBtcTwapPrice = getCbBtcPrice();

        _validateMicroLoanAmount(usdcAmount);
        _validateLoanPrerequisites(usdcAmount);

        uint256 effectivePrice = Math.min(cbBtcTwapPrice, cbBtcSpotPrice);

        uint256 currentU = lendingPool.getSpotUtilizationRate();
        LoanQuote memory quote = _quoteMicroLoan(usdcAmount, effectivePrice, currentU);

        return IBtc4Stable.MicroLoanPreview({
            usdcLoanAmount: usdcAmount,
            commitmentFee: quote.commitmentFee,
            cbBtcCollateralRequired: quote.collateralAmount,
            cbBtcPriceUsed: quote.effectivePrice,
            commitmentFeeBps: quote.commitmentFeeBps,
            interestBpsPer60Days: quote.interestBps
        });
    }

    /// @inheritdoc IBtc4Stable
    function getDynamicInterestConfig()
        external
        view
        override
        returns (InterestModelTypes.DynamicInterestConfig memory)
    {
        return lendingPool.getDynamicInterestConfig();
    }

    /// @notice Returns the timestamp of the latest committed interest-model state.
    function lastInterestModelUpdate() external view returns (uint64) {
        return lendingPool.lastInterestModelUpdate();
    }

    /// @inheritdoc IBtc4Stable
    function maxUsdcLoanAmount() external pure override returns (uint256) {
        return Constants.MICRO_LOAN_MAX;
    }

    /// @inheritdoc IBtc4Stable
    function minUsdcLoanAmount() external pure override returns (uint256) {
        return Constants.MICRO_LOAN_MIN;
    }

    /// @inheritdoc IBtc4Stable
    function getCollateralRatioBounds() external pure returns (uint256 minBps, uint256 maxBps) {
        minBps = Constants.MIN_COLLATERAL_RATIO_BPS;
        maxBps = Constants.MAX_COLLATERAL_RATIO_BPS;
    }

    /// @inheritdoc IBtc4Stable
    function commitmentFeeBps() public view override returns (uint16) {
        return originationPolicy.commitmentFeeBps();
    }

    /// @inheritdoc IBtc4Stable
    function collateralRatioBps() public view override returns (uint256) {
        return originationPolicy.collateralRatioBps();
    }

    /// @inheritdoc IBtc4Stable
    function getCbBtcPrice() public view returns (uint256) {
        _requireTwapPricingActive();
        return twapOracle.getPriceForCollateral();
    }

    /// @inheritdoc IBtc4Stable
    function interestAtTargetBps() public view override returns (uint256) {
        return lendingPool.interestAtTargetBps();
    }

    /// @inheritdoc IBtc4Stable
    function badDebtStressBps() public view override returns (uint256) {
        return lendingPool.badDebtStressBps();
    }

    /// @inheritdoc IBtc4Stable
    // Permissive by design: callers use this as prospective cumulative interest-curve math for
    // arbitrary amounts. Origination gates stay in previewMicroLoan and initializeMicroLoan.
    function getInterestBps(uint256 usdcAmount) public view override returns (uint256) {
        return lendingPool.getInterestBps(usdcAmount);
    }

    /// @dev Receives only values derived from canonical protocol storage by `handleLoanDefault`.
    // Slither: deliberate self-call for try/catch around depeg-gated view; private fan-out only
    // via guarded protocol paths; treasury/pool callouts CEI-ordered.
    // slither-disable-next-line var-read-using-this,reentrancy-benign
    function _handleLoanDefault(
        uint256 loanId,
        address borrower,
        uint256 cbBtcCollateralAmount,
        uint256 remainingBalance
    ) private {
        emit USDCLoanDefaulted(loanId, borrower, cbBtcCollateralAmount, remainingBalance);

        vault.releaseCollateralToTreasury(loanId, address(treasury));

        uint256 cbBtcPriceAtDefault = 0;
        try this.getCbBtcPrice() returns (uint256 price) {
            cbBtcPriceAtDefault = price;
        } catch {}
        treasury.recordDefaultedCollateral(
            loanId, borrower, cbBtcCollateralAmount, remainingBalance, cbBtcPriceAtDefault
        );
        try treasury.forwardCollateralToSafe(cbBtcCollateralAmount) {}
        catch {
            emit CollateralForwardFailed(loanId, cbBtcCollateralAmount);
        }

        lendingPool.writeOffBadDebt(loanId, remainingBalance);
    }

    // Origination and payment helpers remain grouped by call flow instead of mutability.
    // solhint-disable ordering
    function _validateOrigination() private view returns (uint256 spotPrice) {
        bool usdcWouldDepeg;
        bool cbBtcWouldDepeg;
        (spotPrice, usdcWouldDepeg, cbBtcWouldDepeg) = priceOracle.previewOriginationOracleState();
        _validateOriginationView(usdcWouldDepeg, cbBtcWouldDepeg);
    }

    // Slither timestamp: view-only mirror of origination depeg recovery-window checks.
    // slither-disable-next-line timestamp
    function _validateOriginationView(bool usdcWouldDepeg, bool cbBtcWouldDepeg) private view {
        if (newLoansPaused) {
            revert Btc4Stable__NewLoansPaused();
        }

        IPriceOracle.DepegStatus memory oracleStatus = priceOracle.getDepegStatus();

        if (oracleStatus.usdcDepegged || usdcWouldDepeg) {
            revert Btc4Stable__USDCDepegged();
        }
        if (oracleStatus.usdcInStabilityPeriod) {
            revert Btc4Stable__USDCStabilityPeriodActive();
        }

        if (oracleStatus.cbBtcDepegged || cbBtcWouldDepeg) {
            revert Btc4Stable__CbBtcDepegged();
        }
        if (oracleStatus.cbBtcInStabilityPeriod) {
            revert Btc4Stable__CbBtcStabilityPeriodActive();
        }
    }

    function _effectiveOriginationPrice(uint256 spotPrice) private view returns (uint256) {
        return Math.min(getCbBtcPrice(), spotPrice);
    }

    function _requireTwapPricingActive() private view {
        if (!twapPricingActive) {
            revert Btc4Stable__TWAPRequired();
        }
    }

    function _validateLoanPrerequisites(uint256 usdcAmount) private view {
        uint256 availableLiquidity = lendingPool.getAvailableLiquidity();
        if (availableLiquidity < usdcAmount) {
            revert Btc4Stable__InsufficientLiquidity(usdcAmount, availableLiquidity);
        }
    }

    // Slither timestamp: permit deadline check; bounds enforced by Permit2.
    // slither-disable-next-line timestamp
    function _validateInitPermit(
        ISignatureTransfer.PermitBatchTransferFrom calldata permit,
        uint256 commitmentFee,
        uint256 cbBtcCollateralAmount
    ) private view {
        if (permit.permitted.length != 2) {
            revert Btc4Stable__InvalidAmount(permit.permitted.length);
        }

        ISignatureTransfer.TokenPermissions calldata feePerm = permit.permitted[0];
        ISignatureTransfer.TokenPermissions calldata collateralPerm = permit.permitted[1];

        if (feePerm.token != address(usdc)) {
            revert Btc4Stable__InvalidAddress(feePerm.token);
        }
        if (collateralPerm.token != address(cbBtc)) {
            revert Btc4Stable__InvalidAddress(collateralPerm.token);
        }

        if (feePerm.amount < commitmentFee) {
            revert Btc4Stable__InvalidAmount(feePerm.amount);
        }
        if (collateralPerm.amount < cbBtcCollateralAmount) {
            revert Btc4Stable__InvalidAmount(collateralPerm.amount);
        }
    }

    function _transferOrigination(
        ISignatureTransfer.PermitBatchTransferFrom calldata permit,
        bytes calldata signature,
        LoanQuote memory quote,
        address commitmentRecipient
    ) private {
        ISignatureTransfer.SignatureTransferDetails[] memory transferDetails =
            new ISignatureTransfer.SignatureTransferDetails[](2);
        transferDetails[0] = ISignatureTransfer.SignatureTransferDetails({
            to: commitmentRecipient, requestedAmount: quote.commitmentFee
        });
        transferDetails[1] =
            ISignatureTransfer.SignatureTransferDetails({to: address(vault), requestedAmount: quote.collateralAmount});

        permit2.permitTransferFrom(permit, transferDetails, msg.sender, signature);
    }

    function _finalizeOrigination(
        uint256 usdcLoanAmount,
        LoanQuote memory quote,
        address commitmentRecipient,
        uint16 fixedCommitmentFeeBps
    ) private returns (uint256 loanId) {
        loanId = loanManager.initializeMicroLoan(
            msg.sender,
            usdcLoanAmount,
            quote.commitmentFee,
            fixedCommitmentFeeBps,
            SafeCast.toUint16(quote.interestBps),
            quote.effectivePrice
        );

        vault.recordCollateral(loanId, quote.collateralAmount);
        loanManager.setCollateral(loanId, quote.collateralAmount);
        lendingPool.fundLoan(loanId, usdcLoanAmount, quote.sustainedU);
        usdc.safeTransfer(msg.sender, usdcLoanAmount);

        emit MicroLoanInitiated(
            msg.sender,
            loanId,
            usdcLoanAmount,
            quote.collateralAmount,
            quote.commitmentFee,
            quote.effectivePrice,
            fixedCommitmentFeeBps,
            quote.interestBps,
            commitmentRecipient
        );
        emit CommitmentFeePaid(msg.sender, commitmentRecipient, quote.commitmentFee);
    }

    function _validatePaymentPermit(
        ISignatureTransfer.PermitBatchTransferFrom calldata permit,
        uint256 interestAmount,
        uint256 principalAmount
    ) private view {
        if (permit.permitted.length != 2) {
            revert Btc4Stable__InvalidPaymentPermitLength(permit.permitted.length);
        }

        uint256[2] memory requiredAmounts = [interestAmount, principalAmount];
        // This fixed two-leg payment tuple must revert atomically on an invalid entry.
        // aderyn-fp-next-line(require-revert-in-loop)
        for (uint256 index = 0; index < 2; ++index) {
            ISignatureTransfer.TokenPermissions calldata permission = permit.permitted[index];
            if (permission.token != address(usdc)) {
                revert Btc4Stable__InvalidPaymentPermitToken(index, permission.token);
            }
            if (permission.amount < requiredAmounts[index]) {
                revert Btc4Stable__InsufficientPaymentPermitAmount(index, permission.amount, requiredAmounts[index]);
            }
        }
    }

    function _transferPayment(
        ISignatureTransfer.PermitBatchTransferFrom calldata permit,
        bytes calldata signature,
        uint256 interestAmount,
        uint256 principalAmount,
        address interestRecipient
    ) private {
        ISignatureTransfer.SignatureTransferDetails[] memory transferDetails =
            new ISignatureTransfer.SignatureTransferDetails[](2);
        transferDetails[0] =
            ISignatureTransfer.SignatureTransferDetails({to: interestRecipient, requestedAmount: interestAmount});
        transferDetails[1] =
            ISignatureTransfer.SignatureTransferDetails({to: address(lendingPool), requestedAmount: principalAmount});

        permit2.permitTransferFrom(permit, transferDetails, msg.sender, signature);
    }

    function _validateUsdcDecimals(address token) private view {
        try IERC20Metadata(token).decimals() returns (uint8 reported) {
            if (reported != 6) {
                revert Btc4Stable__InvalidUSDCDecimals(reported);
            }
        } catch {
            revert Btc4Stable__TokenDecimalsUnavailable(token);
        }
    }

    function _validateCbBtcDecimals(address token) private view {
        try IERC20Metadata(token).decimals() returns (uint8 reported) {
            if (reported != 8) {
                revert Btc4Stable__InvalidCbBtcDecimals(reported);
            }
        } catch {
            revert Btc4Stable__TokenDecimalsUnavailable(token);
        }
    }

    function _getExistingLoanTerms(uint256 loanId) private view returns (ILoanLifecycle.LoanTerms memory loan) {
        loan = loanManager.getLoanTerms(loanId);
        if (loan.borrower == address(0)) {
            revert Btc4Stable__InvalidAddress(address(0));
        }
    }

    function _requireCollateralClaimsOpen() private view {
        if (collateralClaimsPaused) {
            revert Btc4Stable__CollateralClaimsPaused();
        }
    }

    function _quoteMicroLoan(uint256 usdcAmount, uint256 effectivePrice, uint256 sustainedU)
        private
        view
        returns (LoanQuote memory quote)
    {
        quote.effectivePrice = effectivePrice;
        (quote.commitmentFee, quote.collateralAmount, quote.commitmentFeeBps,) =
            originationPolicy.quote(usdcAmount, effectivePrice);
        quote.sustainedU = sustainedU;
        quote.interestBps = lendingPool.quoteInterestBps(usdcAmount, sustainedU);
    }

    function _validateMicroLoanAmount(uint256 usdcAmount) private pure {
        if (usdcAmount < Constants.MICRO_LOAN_MIN || usdcAmount > Constants.MICRO_LOAN_MAX) {
            revert Btc4Stable__InvalidUSDCLoanAmount(usdcAmount, Constants.MICRO_LOAN_MIN, Constants.MICRO_LOAN_MAX);
        }
    }

    function _requireBorrower(ILoanLifecycle.LoanTerms memory loan, address caller) private pure {
        if (loan.borrower != caller) {
            revert Btc4Stable__UnauthorizedCaller(caller);
        }
    }
}
