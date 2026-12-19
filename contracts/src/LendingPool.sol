// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

import {AccessManaged} from "@openzeppelin/contracts/access/manager/AccessManaged.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";

import {IBtc4Stable} from "../interfaces/IBtc4Stable.sol";
import {ILendingPool} from "../interfaces/ILendingPool.sol";
import {ITreasury} from "../interfaces/ITreasury.sol";
import {Constants} from "../libraries/Constants.sol";
import {InterestModelTypes} from "../libraries/InterestModelTypes.sol";
import {ProtocolOwned} from "./base/ProtocolOwned.sol";

interface ITreasuryProvider {
    function treasury() external view returns (address);
}

/**
 * @title LendingPool
 * @author 0xjoma.base.eth
 * @notice Owns USDC liquidity accounting and the cumulative utilization-based fixed-term interest model
 * @custom:security-contact security@saabfi.com
 */
contract LendingPool is ILendingPool, AccessManaged, ReentrancyGuardTransient, ProtocolOwned {
    using SafeERC20 for IERC20;

    IERC20 private immutable usdc;

    /// @dev USDC from borrower repayments and Treasury replenishment; distinct from totalExternalLiquidity.
    uint256 private totalPrincipal;
    uint256 private totalExternalLiquidity;
    uint256 private totalLent;

    /// @notice Configurable utilization, drift, and bad-debt stress parameters.
    InterestModelTypes.DynamicInterestConfig private dynamicInterestConfig;
    /// @notice Drifted marginal fixed-term rate at target utilization, scaled by INTEREST_MODEL_SCALE.
    uint96 private interestAtTargetScaled;
    /// @notice Decayed bad-debt stress surcharge, scaled by INTEREST_MODEL_SCALE.
    uint96 private badDebtStressScaled;
    /// @inheritdoc ILendingPool
    uint64 public override lastInterestModelUpdate;

    modifier validAmount(uint256 amount) {
        _validateAmount(amount);
        _;
    }

    /// @dev Reverts if `_usdc` is zero or does not report 6 decimals.
    constructor(address _protocol, address _usdc, address _initialAuthority)
        ProtocolOwned(_protocolOrRevert(_protocol))
        AccessManaged(_initialAuthority)
    {
        if (_usdc == address(0)) revert LendingPool__InvalidUSDCAddress();

        usdc = IERC20(_usdc);

        dynamicInterestConfig = InterestModelTypes.DynamicInterestConfig({
            targetUtilizationBps: uint16(Constants.TARGET_UTILIZATION_BPS),
            interestCapUtilizationBps: uint16(Constants.INTEREST_CAP_UTILIZATION_BPS),
            minInterestBps: uint16(Constants.MIN_INTEREST_BPS),
            maxInterestBps: uint16(Constants.MAX_INTEREST_BPS),
            adaptUpBpsPerDay: uint16(Constants.ADAPT_UP_BPS_PER_DAY),
            adaptDownBpsPerDay: uint16(Constants.ADAPT_DOWN_BPS_PER_DAY),
            maxBadDebtStressBps: uint16(Constants.MAX_BAD_DEBT_STRESS_BPS),
            stressDecayBpsPerDay: uint16(Constants.STRESS_DECAY_BPS_PER_DAY),
            badDebtStressMultiplierBps: uint16(Constants.BAD_DEBT_STRESS_MULTIPLIER_BPS)
        });
        interestAtTargetScaled =
            SafeCast.toUint96(Constants.INITIAL_INTEREST_AT_TARGET_BPS * Constants.INTEREST_MODEL_SCALE);
        lastInterestModelUpdate = uint64(block.timestamp);

        _validateUsdcDecimals(_usdc);
    }

    /// @inheritdoc ILendingPool
    function addLiquidity(uint256 amount) external nonReentrant restricted validAmount(amount) {
        _commitInterestModelState(_spotUtilization());
        _syncLiquidityCache();
        _validateLiquidityCapacity(amount);
        totalExternalLiquidity += amount;

        usdc.safeTransferFrom(msg.sender, address(this), amount);

        emit LiquidityAdded(amount, totalExternalLiquidity);
    }

    /// @inheritdoc ILendingPool
    function fundLoan(uint256 loanId, uint256 amount, uint256 sustainedUtilizationBps)
        external
        override
        nonReentrant
        onlyProtocol
        validAmount(amount)
    {
        _validateUtilization(sustainedUtilizationBps);
        _commitInterestModelState(sustainedUtilizationBps);
        _syncLiquidityCache();

        uint256 available = getAvailableLiquidity();
        if (amount > available) {
            revert InsufficientLiquidity(amount, available);
        }

        uint256 fromPrincipal = amount <= totalPrincipal ? amount : totalPrincipal;
        uint256 fromExternal = amount - fromPrincipal;

        if (fromPrincipal > 0) {
            totalPrincipal -= fromPrincipal;
        }
        if (fromExternal > 0) {
            totalExternalLiquidity -= fromExternal;
        }
        totalLent += amount;

        emit LoanFunded(loanId, amount);

        usdc.safeTransfer(msg.sender, amount);
    }

    /// @inheritdoc ILendingPool
    function repayPrincipal(uint256 amount, uint256 sustainedUtilizationBps)
        external
        override
        nonReentrant
        onlyProtocol
        validAmount(amount)
    {
        _validateUtilization(sustainedUtilizationBps);
        if (amount > totalLent) {
            revert LendingPool__InvalidAmount(amount);
        }

        _commitInterestModelState(sustainedUtilizationBps);

        unchecked {
            totalLent -= amount;
            totalPrincipal += amount;
        }
        _syncLiquidityCache();

        emit PrincipalRepaid(amount, totalLent);
    }

    /// @inheritdoc ILendingPool
    /// @dev Unlike repayPrincipal, no USDC flows back - pure accounting adjustment.
    /// totalPrincipal is NOT incremented because the funds are permanently lost.
    function writeOffBadDebt(uint256 loanId, uint256 amount)
        external
        override
        nonReentrant
        onlyProtocol
        validAmount(amount)
    {
        if (amount > totalLent) {
            revert LendingPool__InvalidAmount(amount);
        }

        _applyBadDebtStress(amount);

        unchecked {
            totalLent -= amount;
        }
        _syncLiquidityCache();

        emit BadDebtWrittenOff(loanId, amount, totalLent);
    }

    /// @inheritdoc ILendingPool
    // Slither reentrancy-benign: Treasury-only via authority check; nonReentrant; canonical USDC pull.
    // slither-disable-next-line reentrancy-benign
    function creditPrincipal(uint256 amount) external override nonReentrant validAmount(amount) {
        // aderyn-fp-next-line(reentrancy-state-change) view to immutable getter; nonReentrant.
        if (msg.sender != ITreasuryProvider(protocol).treasury()) {
            revert LendingPool__Unauthorized(msg.sender);
        }

        _commitInterestModelState(_spotUtilization());
        _syncLiquidityCache();

        usdc.safeTransferFrom(msg.sender, address(this), amount);

        totalPrincipal += amount;
        _syncLiquidityCache();

        emit BadDebtRepaid(amount, totalPrincipal);
    }

    /// @inheritdoc ILendingPool
    /// @dev Recipient is the current Treasury safe wallet at execution time.
    function withdrawLiquidity(uint256 amount) external nonReentrant restricted validAmount(amount) {
        address recipient = _safeRecipient();

        _commitInterestModelState(_spotUtilization());
        _syncLiquidityCache();

        uint256 available = getAvailableLiquidity();
        if (amount > available) {
            revert InsufficientLiquidity(amount, available);
        }

        uint256 newTotalAvailable = _withdrawAvailableLiquidity(recipient, amount);

        emit LiquidityWithdrawn(recipient, amount, newTotalAvailable);
    }

    /// @inheritdoc ILendingPool
    /// @dev Recipient is the current Treasury safe wallet at execution time.
    /// The withdrawal amount is the live USDC balance, so callers cannot pin a stale amount.
    function emergencyWithdraw() external nonReentrant restricted {
        address recipient = _safeRecipient();

        _commitInterestModelState(_spotUtilization());
        _syncLiquidityCache();

        uint256 amount = getAvailableLiquidity();
        _validateAmount(amount);
        // The return is informational; SafeERC20 independently enforces transfer success.
        // aderyn-fp-next-line(unchecked-return)
        _withdrawAvailableLiquidity(recipient, amount);

        emit EmergencyWithdrawal(recipient, amount);
    }

    /// @inheritdoc ILendingPool
    /// @dev Rejects USDC to preserve accounting invariants.
    function rescueToken(address token, uint256 amount) external nonReentrant restricted validAmount(amount) {
        _validateAddress(token);

        if (token == address(usdc)) {
            revert LendingPool__UnsupportedToken(token);
        }

        address recipient = _safeRecipient();

        IERC20(token).safeTransfer(recipient, amount);

        emit TokenRescued(token, recipient, amount);
    }

    /// @inheritdoc ILendingPool
    // Slither timestamp: commits the elapsed model window before installing new parameters.
    // slither-disable-next-line timestamp
    function setDynamicInterestConfig(InterestModelTypes.DynamicInterestConfig calldata next)
        external
        override
        onlyProtocol
    {
        if (
            next.minInterestBps >= next.maxInterestBps || next.maxInterestBps > Constants.MAX_INTEREST_BPS
                || next.targetUtilizationBps == 0 || next.targetUtilizationBps >= next.interestCapUtilizationBps
                || next.interestCapUtilizationBps > Constants.MAX_BPS || next.maxBadDebtStressBps > Constants.MAX_BPS
                || next.adaptUpBpsPerDay > Constants.MAX_BPS || next.adaptDownBpsPerDay > Constants.MAX_BPS
                || next.stressDecayBpsPerDay > Constants.MAX_BPS || next.badDebtStressMultiplierBps == 0
        ) {
            revert IBtc4Stable.Btc4Stable__InvalidInterestConfig();
        }

        uint256 sustainedU = _spotUtilization();
        _commitInterestModelState(sustainedU);
        dynamicInterestConfig = next;

        uint256 minScaled = uint256(next.minInterestBps) * Constants.INTEREST_MODEL_SCALE;
        uint256 maxScaled = uint256(next.maxInterestBps) * Constants.INTEREST_MODEL_SCALE;
        uint256 maxStressScaled = uint256(next.maxBadDebtStressBps) * Constants.INTEREST_MODEL_SCALE;
        bool stateChanged;

        if (interestAtTargetScaled < minScaled) {
            interestAtTargetScaled = SafeCast.toUint96(minScaled);
            stateChanged = true;
        } else if (interestAtTargetScaled > maxScaled) {
            interestAtTargetScaled = SafeCast.toUint96(maxScaled);
            stateChanged = true;
        }

        if (badDebtStressScaled > maxStressScaled) {
            badDebtStressScaled = SafeCast.toUint96(maxStressScaled);
            stateChanged = true;
        }

        if (stateChanged) {
            emit InterestModelStateCommitted(sustainedU, interestAtTargetBps(), badDebtStressBps(), block.timestamp);
        }
    }

    /// @inheritdoc ILendingPool
    function syncDynamicInterestState() external override onlyProtocol {
        _commitInterestModelState(_spotUtilization());
    }

    /// @inheritdoc ILendingPool
    function getTotalLiquidity() external view override returns (uint256) {
        uint256 availableBalance = getAvailableLiquidity();
        return availableBalance + totalLent;
    }

    /// @inheritdoc ILendingPool
    /// @dev Result is bounded to [0, MAX_BPS] by construction since totalLent <= totalLiquidity always holds.
    // Slither incorrect-equality: div-by-zero guard; tested.
    // slither-disable-next-line incorrect-equality
    function getSpotUtilizationRate() external view override returns (uint256) {
        return _spotUtilization();
    }

    /// @inheritdoc ILendingPool
    function getInterestBps(uint256 usdcAmount) external view override returns (uint256 interestBps) {
        interestBps = _quoteInterestBps(usdcAmount, _spotUtilization());
    }

    /// @inheritdoc ILendingPool
    function quoteInterestBps(uint256 usdcAmount, uint256 sustainedUtilizationBps)
        external
        view
        override
        onlyProtocol
        returns (uint256 interestBps)
    {
        _validateUtilization(sustainedUtilizationBps);
        interestBps = _quoteInterestBps(usdcAmount, sustainedUtilizationBps);
    }

    /// @inheritdoc ILendingPool
    function getDynamicInterestConfig()
        external
        view
        override
        returns (InterestModelTypes.DynamicInterestConfig memory)
    {
        return dynamicInterestConfig;
    }

    /// @inheritdoc ILendingPool
    function getTotalLent() external view returns (uint256) {
        return totalLent;
    }

    /// @inheritdoc ILendingPool
    function interestAtTargetBps() public view override returns (uint256) {
        return interestAtTargetScaled / Constants.INTEREST_MODEL_SCALE;
    }

    /// @inheritdoc ILendingPool
    function badDebtStressBps() public view override returns (uint256) {
        return badDebtStressScaled / Constants.INTEREST_MODEL_SCALE;
    }

    /// @inheritdoc ILendingPool
    function getAvailableLiquidity() public view override returns (uint256) {
        return usdc.balanceOf(address(this));
    }

    function _revertUnauthorized(address caller) internal pure override {
        revert LendingPool__Unauthorized(caller);
    }

    function _withdrawAvailableLiquidity(address recipient, uint256 amount) private returns (uint256) {
        _debitAvailableLiquidity(amount);

        usdc.safeTransfer(recipient, amount);

        _syncLiquidityCache();

        return totalPrincipal + totalExternalLiquidity;
    }

    function _debitAvailableLiquidity(uint256 amount) private {
        uint256 fromExternal = amount <= totalExternalLiquidity ? amount : totalExternalLiquidity;
        if (fromExternal > 0) {
            totalExternalLiquidity -= fromExternal;
        }

        uint256 fromPrincipal = amount - fromExternal;
        if (fromPrincipal > 0) {
            totalPrincipal -= fromPrincipal;
        }
    }

    function _syncLiquidityCache() private {
        uint256 liveBalance = usdc.balanceOf(address(this));
        uint256 accountedLiquidity = totalPrincipal + totalExternalLiquidity;

        if (liveBalance > accountedLiquidity) {
            uint256 donation = liveBalance - accountedLiquidity;
            totalExternalLiquidity += donation;
        }

        emit LiquidityCacheUpdated(totalPrincipal + totalExternalLiquidity);
    }

    // Slither timestamp: stress decay + lastInterestModelUpdate stamping; called before bad-debt accounting mutates.
    // slither-disable-next-line timestamp
    function _applyBadDebtStress(uint256 lossUsdc) private {
        InterestModelTypes.DynamicInterestConfig memory cfg = dynamicInterestConfig;

        uint256 totalLiquidityBefore = getAvailableLiquidity() + totalLent;
        uint256 sustainedU = _spotUtilization();

        uint256 driftedInterestAtTargetSc = _previewInterestAtTargetScaled(sustainedU, cfg);
        uint256 decayedStressSc = _previewStressScaled(cfg);

        uint256 scaledMaxBps = Constants.MAX_BPS * Constants.INTEREST_MODEL_SCALE;
        uint256 lossBpsScaled = totalLiquidityBefore == 0
            ? uint256(cfg.maxBadDebtStressBps) * Constants.INTEREST_MODEL_SCALE
            : Math.mulDiv(lossUsdc, scaledMaxBps, totalLiquidityBefore, Math.Rounding.Ceil);

        uint256 stressIncreaseSc = Math.mulDiv(lossBpsScaled, cfg.badDebtStressMultiplierBps, Constants.MAX_BPS);

        uint256 newStressSc = decayedStressSc + stressIncreaseSc;
        uint256 maxStressSc = uint256(cfg.maxBadDebtStressBps) * Constants.INTEREST_MODEL_SCALE;
        if (newStressSc > maxStressSc) newStressSc = maxStressSc;

        interestAtTargetScaled = SafeCast.toUint96(driftedInterestAtTargetSc);
        badDebtStressScaled = SafeCast.toUint96(newStressSc);
        lastInterestModelUpdate = uint64(block.timestamp);

        emit BadDebtStressIncreased(lossUsdc, totalLiquidityBefore, badDebtStressBps());
        emit InterestModelStateCommitted(sustainedU, interestAtTargetBps(), badDebtStressBps(), block.timestamp);
    }

    // Slither timestamp: drift and stress decay are elapsed-time state transitions.
    // slither-disable-next-line timestamp
    function _commitInterestModelState(uint256 sustainedU) private {
        InterestModelTypes.DynamicInterestConfig memory cfg = dynamicInterestConfig;

        interestAtTargetScaled = SafeCast.toUint96(_previewInterestAtTargetScaled(sustainedU, cfg));
        badDebtStressScaled = SafeCast.toUint96(_previewStressScaled(cfg));
        lastInterestModelUpdate = uint64(block.timestamp);

        emit InterestModelStateCommitted(sustainedU, interestAtTargetBps(), badDebtStressBps(), block.timestamp);
    }

    // Slither timestamp: drift preview reads block.timestamp; view quote is monotone-clamped to maxInterestBps.
    // slither-disable-next-line timestamp
    function _quoteInterestBps(uint256 usdcAmount, uint256 sustainedU) private view returns (uint256 interestBps) {
        InterestModelTypes.DynamicInterestConfig memory cfg = dynamicInterestConfig;
        uint256 driftedSc = _previewInterestAtTargetScaled(sustainedU, cfg);
        uint256 stressSc = _previewStressScaled(cfg);
        uint256 maxSc = uint256(cfg.maxInterestBps) * Constants.INTEREST_MODEL_SCALE;
        uint256 available = getAvailableLiquidity();
        uint256 totalLiquidity = available + totalLent;

        if (totalLiquidity == 0 || usdcAmount > available) return cfg.maxInterestBps;

        if (usdcAmount == 0) {
            uint256 interestSc = _kinkedInterestScaled(_spotUtilization(), driftedSc, cfg) + stressSc;
            if (interestSc > maxSc) interestSc = maxSc;
            return Math.ceilDiv(interestSc, Constants.INTEREST_MODEL_SCALE);
        }

        uint256 weightedBeforeSc =
            _cumulativeWeightedInterestScaled(totalLent, totalLiquidity, driftedSc, stressSc, cfg);
        uint256 weightedAfterSc =
            _cumulativeWeightedInterestScaled(totalLent + usdcAmount, totalLiquidity, driftedSc, stressSc, cfg);
        uint256 averageInterestSc = Math.ceilDiv(weightedAfterSc - weightedBeforeSc, usdcAmount);

        interestBps = Math.ceilDiv(averageInterestSc, Constants.INTEREST_MODEL_SCALE);
        if (interestBps > cfg.maxInterestBps) interestBps = cfg.maxInterestBps;
    }

    // Slither timestamp: drift uses elapsed time since last commit; bounded.
    // slither-disable-next-line timestamp
    function _previewInterestAtTargetScaled(uint256 sustainedU, InterestModelTypes.DynamicInterestConfig memory cfg)
        private
        view
        returns (uint256)
    {
        if (block.timestamp <= lastInterestModelUpdate) return interestAtTargetScaled;
        uint256 elapsed = block.timestamp - lastInterestModelUpdate;

        uint256 next = interestAtTargetScaled;
        uint256 minScaled = uint256(cfg.minInterestBps) * Constants.INTEREST_MODEL_SCALE;
        uint256 maxScaled = uint256(cfg.maxInterestBps) * Constants.INTEREST_MODEL_SCALE;

        if (sustainedU > cfg.targetUtilizationBps) {
            uint256 err = Math.mulDiv(
                sustainedU - cfg.targetUtilizationBps, Constants.MAX_BPS, Constants.MAX_BPS - cfg.targetUtilizationBps
            );

            uint256 dailyUpScaled =
                Math.mulDiv(uint256(cfg.adaptUpBpsPerDay) * Constants.INTEREST_MODEL_SCALE, err, Constants.MAX_BPS);
            uint256 upScaled = Math.mulDiv(dailyUpScaled, elapsed, Constants.SECONDS_PER_DAY);

            next += upScaled;
            if (next > maxScaled) next = maxScaled;
        } else if (sustainedU < cfg.targetUtilizationBps) {
            uint256 err =
                Math.mulDiv(cfg.targetUtilizationBps - sustainedU, Constants.MAX_BPS, cfg.targetUtilizationBps);

            uint256 dailyDownScaled =
                Math.mulDiv(uint256(cfg.adaptDownBpsPerDay) * Constants.INTEREST_MODEL_SCALE, err, Constants.MAX_BPS);
            uint256 downScaled = Math.mulDiv(dailyDownScaled, elapsed, Constants.SECONDS_PER_DAY);

            next = next > minScaled + downScaled ? next - downScaled : minScaled;
        }

        return next;
    }

    // Slither timestamp: stress decays with elapsed time since last commit.
    // slither-disable-next-line timestamp
    function _previewStressScaled(InterestModelTypes.DynamicInterestConfig memory cfg) private view returns (uint256) {
        if (block.timestamp <= lastInterestModelUpdate) return badDebtStressScaled;
        uint256 elapsed = block.timestamp - lastInterestModelUpdate;

        uint256 decayScaled = Math.mulDiv(
            uint256(cfg.stressDecayBpsPerDay) * Constants.INTEREST_MODEL_SCALE, elapsed, Constants.SECONDS_PER_DAY
        );

        return badDebtStressScaled > decayScaled ? badDebtStressScaled - decayScaled : 0;
    }

    // slither-disable-next-line incorrect-equality
    function _spotUtilization() private view returns (uint256) {
        uint256 availableBalance = getAvailableLiquidity();
        uint256 totalLiquidity = availableBalance + totalLent;
        if (totalLiquidity == 0) {
            return 0;
        }
        return (totalLent * Constants.MAX_BPS) / totalLiquidity;
    }

    function _validateLiquidityCapacity(uint256 amount) private view {
        uint256 accountedLiquidity = totalPrincipal + totalExternalLiquidity;
        if (amount > type(uint256).max - accountedLiquidity) {
            revert LendingPool__InvalidAmount(amount);
        }
    }

    function _safeRecipient() private view returns (address recipient) {
        address treasuryAddr = ITreasuryProvider(protocol).treasury();
        if (treasuryAddr == address(0)) {
            revert LendingPool__InvalidAddress(treasuryAddr);
        }
        recipient = ITreasury(treasuryAddr).safeWallet();
        if (recipient == address(0)) {
            revert LendingPool__InvalidAddress(recipient);
        }
    }

    function _validateUsdcDecimals(address token) private view {
        try IERC20Metadata(token).decimals() returns (uint8 reported) {
            if (reported != 6) {
                revert LendingPool__InvalidUSDCDecimals(reported);
            }
        } catch {
            revert LendingPool__InvalidUSDCDecimals(0);
        }
    }

    function _cumulativeWeightedInterestScaled(
        uint256 borrowedPrincipal,
        uint256 totalLiquidity,
        uint256 interestAtTargetScaled_,
        uint256 stressScaled,
        InterestModelTypes.DynamicInterestConfig memory cfg
    ) private pure returns (uint256) {
        uint256 utilizationDenominator = Constants.MAX_BPS * Constants.INTEREST_MODEL_SCALE;
        uint256 utilizationScaled = Math.mulDiv(borrowedPrincipal, utilizationDenominator, totalLiquidity);
        uint256 integrated = _cumulativeInterestIntegral(utilizationScaled, interestAtTargetScaled_, stressScaled, cfg);

        return Math.mulDiv(integrated, totalLiquidity, utilizationDenominator);
    }

    function _cumulativeInterestIntegral(
        uint256 utilizationScaled,
        uint256 interestAtTargetScaled_,
        uint256 stressScaled,
        InterestModelTypes.DynamicInterestConfig memory cfg
    ) private pure returns (uint256 integrated) {
        uint256 scale = Constants.INTEREST_MODEL_SCALE;
        uint256 targetScaled = uint256(cfg.targetUtilizationBps) * scale;
        uint256 capUtilizationScaled = uint256(cfg.interestCapUtilizationBps) * scale;
        uint256 maxUtilizationScaled = Constants.MAX_BPS * scale;
        if (utilizationScaled > maxUtilizationScaled) utilizationScaled = maxUtilizationScaled;

        uint256 minRateScaled = uint256(cfg.minInterestBps) * scale;
        uint256 maxRateScaled = uint256(cfg.maxInterestBps) * scale;
        uint256 belowTargetWidth = Math.min(utilizationScaled, targetScaled);

        integrated = _cappedLinearIntegral(
            belowTargetWidth,
            targetScaled,
            minRateScaled + stressScaled,
            interestAtTargetScaled_ + stressScaled,
            maxRateScaled
        );

        if (utilizationScaled > targetScaled) {
            uint256 aboveTargetWidth = Math.min(utilizationScaled, capUtilizationScaled) - targetScaled;
            integrated += _cappedLinearIntegral(
                aboveTargetWidth,
                capUtilizationScaled - targetScaled,
                interestAtTargetScaled_ + stressScaled,
                maxRateScaled + stressScaled,
                maxRateScaled
            );
        }

        if (utilizationScaled > capUtilizationScaled) {
            integrated += maxRateScaled * (utilizationScaled - capUtilizationScaled);
        }
    }

    // Slither incorrect-equality/timestamp: zero width is the integral identity; rate comparisons only clamp
    // bounded drift/stress inputs to the configured maximum and do not control a timestamp or deadline.
    // slither-disable-next-line incorrect-equality,timestamp
    function _cappedLinearIntegral(
        uint256 usedWidth,
        uint256 fullWidth,
        uint256 startRateScaled,
        uint256 endRateScaled,
        uint256 maxRateScaled
    ) private pure returns (uint256 integrated) {
        if (usedWidth == 0) return 0;
        if (startRateScaled >= maxRateScaled) return maxRateScaled * usedWidth;

        uint256 rateSpan = endRateScaled - startRateScaled;
        uint256 linearWidth = usedWidth;
        if (endRateScaled > maxRateScaled) {
            uint256 widthBeforeCap = Math.mulDiv(maxRateScaled - startRateScaled, fullWidth, rateSpan);
            if (linearWidth > widthBeforeCap) linearWidth = widthBeforeCap;
        }

        integrated = startRateScaled * linearWidth;
        if (rateSpan > 0 && linearWidth > 0) {
            integrated += Math.mulDiv(rateSpan, linearWidth * linearWidth, 2 * fullWidth);
        }
        if (usedWidth > linearWidth) {
            integrated += maxRateScaled * (usedWidth - linearWidth);
        }
    }

    function _kinkedInterestScaled(
        uint256 utilizationBps,
        uint256 interestAtTargetScaled_,
        InterestModelTypes.DynamicInterestConfig memory cfg
    ) private pure returns (uint256) {
        uint256 minScaled = uint256(cfg.minInterestBps) * Constants.INTEREST_MODEL_SCALE;
        uint256 maxScaled = uint256(cfg.maxInterestBps) * Constants.INTEREST_MODEL_SCALE;

        if (utilizationBps >= cfg.interestCapUtilizationBps) return maxScaled;

        if (utilizationBps <= cfg.targetUtilizationBps) {
            uint256 span = interestAtTargetScaled_ - minScaled;
            return minScaled + Math.mulDiv(span, utilizationBps, cfg.targetUtilizationBps);
        }

        uint256 above = utilizationBps - cfg.targetUtilizationBps;
        uint256 range = uint256(cfg.interestCapUtilizationBps) - uint256(cfg.targetUtilizationBps);
        uint256 spanUp = maxScaled - interestAtTargetScaled_;

        return interestAtTargetScaled_ + Math.mulDiv(spanUp, above, range);
    }

    function _validateAmount(uint256 amount) private pure {
        if (amount == 0) revert LendingPool__InvalidAmount(amount);
    }

    function _validateUtilization(uint256 utilizationBps) private pure {
        if (utilizationBps > Constants.MAX_BPS) {
            revert LendingPool__InvalidAmount(utilizationBps);
        }
    }

    function _validateAddress(address account) private pure {
        if (account == address(0)) revert LendingPool__InvalidAddress(account);
    }

    function _protocolOrRevert(address protocolAddress) private pure returns (address) {
        if (protocolAddress == address(0)) {
            revert LendingPool__InvalidAddress(protocolAddress);
        }
        return protocolAddress;
    }
}
