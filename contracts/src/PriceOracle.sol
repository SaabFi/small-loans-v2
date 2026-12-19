// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

import {AccessManaged} from "@openzeppelin/contracts/access/manager/AccessManaged.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {AggregatorV3Interface} from "chainlink/AggregatorV3Interface.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {IPriceOracle} from "../interfaces/IPriceOracle.sol";
import {Constants} from "../libraries/Constants.sol";
import {PriceMath} from "../libraries/PriceMath.sol";

interface IFeedBoundsView {
    function aggregator() external view returns (address);
    function minAnswer() external view returns (int192);
    function maxAnswer() external view returns (int192);
}

/**
 * @title PriceOracle
 * @author 0xjoma.base.eth
 * @notice Validates protocol price feeds and owns oracle-derived depeg and recovery state
 * @custom:security-contact security@saabfi.com
 */
contract PriceOracle is IPriceOracle, AccessManaged, ReentrancyGuardTransient {
    /// @notice Chainlink cbBTC/USD price feed (8 decimals)
    AggregatorV3Interface public cbBtcUsdFeed;
    /// @notice Chainlink BTC/USD price feed (8 decimals)
    AggregatorV3Interface public btcUsdFeed;
    /// @notice Chainlink USDC/USD price feed (8 decimals)
    AggregatorV3Interface public usdcPriceFeed;
    /// @notice Chainlink L2 sequencer uptime feed
    AggregatorV3Interface public sequencerUptimeFeed;

    /// @notice Timestamp of the last successful USDC feed check
    uint40 private _lastUsdcUpdateTime;
    /// @notice Timestamp of the last cbBTC depeg status report
    uint40 private _lastCbBtcDepegUpdate;
    /// @notice Whether the last reported status was a depeg (bypasses throttle for recovery)
    bool private lastReportedDepeg;
    /// @notice Whether the last reported USDC status was a depeg (bypasses throttle for state changes)
    bool private lastReportedUsdcDepeg;
    /// @notice Last USDC Chainlink round reported to the protocol
    uint80 private lastReportedUsdcRoundId;
    /// @notice Whether a USDC round has been reported for the current feed
    bool private hasReportedUsdcRound;

    /// @notice Whether USDC is outside the configured peg band.
    bool private usdcDepegged;
    /// @notice Whether cbBTC deviation from BTC is at or above the configured threshold.
    bool private cbBtcDepegged;
    /// @notice Consecutive healthy cbBTC prints observed during recovery.
    uint8 private cbBtcConsecutiveHealthyPrints;
    /// @notice Timestamp when the latest USDC depeg started.
    uint256 private lastUsdcDepegTrigger;
    /// @notice Timestamp when the latest cbBTC depeg started.
    uint256 private lastCbBtcDepegTrigger;
    /// @notice Timestamp when USDC most recently returned to its peg band.
    uint256 private usdcDepegRecoveryTime;
    /// @notice Timestamp when cbBTC most recently completed healthy-print recovery.
    uint256 private cbBtcDepegRecoveryTime;

    /// @dev Reverts if any feed address is zero.
    constructor(
        address _cbBtcUsdFeed,
        address _btcUsdFeed,
        address _usdcPriceFeed,
        address _sequencerUptimeFeed,
        address _initialAuthority
    ) AccessManaged(_initialAuthority) {
        if (
            _cbBtcUsdFeed == address(0) || _btcUsdFeed == address(0) || _usdcPriceFeed == address(0)
                || _sequencerUptimeFeed == address(0)
        ) revert PriceOracle__InvalidAddress();

        cbBtcUsdFeed = AggregatorV3Interface(_cbBtcUsdFeed);
        btcUsdFeed = AggregatorV3Interface(_btcUsdFeed);
        usdcPriceFeed = AggregatorV3Interface(_usdcPriceFeed);
        sequencerUptimeFeed = AggregatorV3Interface(_sequencerUptimeFeed);

        _validateConfiguredPriceFeed(cbBtcUsdFeed, Constants.PRICE_FRESHNESS_THRESHOLD);
        _validateConfiguredPriceFeed(btcUsdFeed, Constants.PRICE_FRESHNESS_THRESHOLD);
        _validateConfiguredPriceFeed(usdcPriceFeed, Constants.USDC_PRICE_FRESHNESS_THRESHOLD);
        _validateConfiguredSequencerFeed(sequencerUptimeFeed);
    }

    /// @inheritdoc IPriceOracle
    function updateUsdcPrice() external override nonReentrant returns (bool success) {
        _checkSequencer();
        success = _updateUsdcPriceIfNeeded();
    }

    /// @inheritdoc IPriceOracle
    /// @dev Depeg status updates bypass the push-interval throttle when deviation exceeds `CBBTC_DEPEG_THRESHOLD_BPS`.
    function updateAndFetchCbBtcPrice() external override nonReentrant returns (uint256 price, uint256 updatedAt) {
        _checkSequencer();
        // False means throttled or replayed; feed and sequencer validation failures revert.
        // aderyn-fp-next-line(unchecked-return)
        _updateUsdcPriceIfNeeded();

        (uint256 cbBtcPrice, uint256 cbBtcUpdatedAt) = _readFeed(cbBtcUsdFeed, Constants.PRICE_FRESHNESS_THRESHOLD);

        (uint256 btcPrice,) = _readFeed(btcUsdFeed, Constants.PRICE_FRESHNESS_THRESHOLD);

        _maybeReportCbBtcDepegStatus(PriceMath.deviationBps(cbBtcPrice, btcPrice));

        price = cbBtcPrice;
        updatedAt = cbBtcUpdatedAt;
    }

    /// @inheritdoc IPriceOracle
    function updateCbBtcOracle(address newOracle) external nonReentrant restricted {
        if (newOracle == address(0)) revert PriceOracle__InvalidAddress();

        AggregatorV3Interface newPriceFeed = AggregatorV3Interface(newOracle);
        _validateConfiguredPriceFeed(newPriceFeed, Constants.PRICE_FRESHNESS_THRESHOLD);

        address oldOracle = address(cbBtcUsdFeed);
        cbBtcUsdFeed = newPriceFeed;
        emit CbBtcOracleUpdated(oldOracle, newOracle, msg.sender);
    }

    /// @inheritdoc IPriceOracle
    function updateBtcUsdOracle(address newOracle) external nonReentrant restricted {
        if (newOracle == address(0)) revert PriceOracle__InvalidAddress();

        AggregatorV3Interface newPriceFeed = AggregatorV3Interface(newOracle);
        _validateConfiguredPriceFeed(newPriceFeed, Constants.PRICE_FRESHNESS_THRESHOLD);

        address oldOracle = address(btcUsdFeed);
        btcUsdFeed = newPriceFeed;
        emit BtcUsdOracleUpdated(oldOracle, newOracle, msg.sender);
    }

    /// @inheritdoc IPriceOracle
    function updateUsdcOracle(address newUsdcOracle) external nonReentrant restricted {
        if (newUsdcOracle == address(0)) revert PriceOracle__InvalidAddress();

        AggregatorV3Interface newPriceFeed = AggregatorV3Interface(newUsdcOracle);
        _validateConfiguredPriceFeed(newPriceFeed, Constants.USDC_PRICE_FRESHNESS_THRESHOLD);

        address oldOracle = address(usdcPriceFeed);
        usdcPriceFeed = newPriceFeed;
        lastReportedUsdcRoundId = 0;
        hasReportedUsdcRound = false;
        emit UsdcOracleUpdated(oldOracle, newUsdcOracle, msg.sender);
    }

    /// @inheritdoc IPriceOracle
    function updateSequencerFeed(address newFeed) external nonReentrant restricted {
        if (newFeed == address(0)) revert PriceOracle__InvalidAddress();

        AggregatorV3Interface newSequencerFeed = AggregatorV3Interface(newFeed);
        _validateConfiguredSequencerFeed(newSequencerFeed);

        address oldFeed = address(sequencerUptimeFeed);
        sequencerUptimeFeed = newSequencerFeed;
        emit SequencerFeedUpdated(oldFeed, newFeed, msg.sender);
    }

    /// @inheritdoc IPriceOracle
    function getValidatedCbBtcSpotPrice() external view override returns (uint256 price) {
        _checkSequencer();

        (price,) = _readFeed(cbBtcUsdFeed, Constants.PRICE_FRESHNESS_THRESHOLD);
        _validateFeedFreshness(btcUsdFeed, Constants.PRICE_FRESHNESS_THRESHOLD);
    }

    /// @inheritdoc IPriceOracle
    function previewOriginationOracleState()
        external
        view
        override
        returns (uint256 cbBtcPrice, bool usdcWouldDepeg, bool cbBtcWouldDepeg)
    {
        _checkSequencer();

        (uint256 usdcPrice,) = _readUsdcPrice();
        usdcWouldDepeg = _isUsdcDepegged(usdcPrice);

        uint256 btcPrice;
        (cbBtcPrice,) = _readFeed(cbBtcUsdFeed, Constants.PRICE_FRESHNESS_THRESHOLD);
        (btcPrice,) = _readFeed(btcUsdFeed, Constants.PRICE_FRESHNESS_THRESHOLD);
        cbBtcWouldDepeg = PriceMath.deviationBps(cbBtcPrice, btcPrice) >= Constants.CBBTC_DEPEG_THRESHOLD_BPS;
    }

    /// @inheritdoc IPriceOracle
    // Slither timestamp: view-only assembly of fixed recovery windows.
    // slither-disable-next-line timestamp
    function getDepegStatus() external view override returns (IPriceOracle.DepegStatus memory status) {
        status.usdcDepegged = usdcDepegged;
        status.cbBtcDepegged = cbBtcDepegged;
        status.lastUsdcDepegTrigger = lastUsdcDepegTrigger;
        status.lastCbBtcDepegTrigger = lastCbBtcDepegTrigger;
        status.usdcRecoveryTime = usdcDepegRecoveryTime;
        status.cbBtcRecoveryTime = cbBtcDepegRecoveryTime;
        status.cbBtcConsecutiveHealthyPrints = cbBtcConsecutiveHealthyPrints;
        status.requiredHealthyPrints = Constants.RECOVERY_CONSECUTIVE_PRINTS;

        if (usdcDepegRecoveryTime > 0 && !usdcDepegged) {
            uint256 stabilityEnd = usdcDepegRecoveryTime + Constants.DEPEG_STABILITY_PERIOD;
            status.usdcInStabilityPeriod = block.timestamp < stabilityEnd;
            status.usdcStabilityTimeRemaining = status.usdcInStabilityPeriod ? stabilityEnd - block.timestamp : 0;
        }

        if (cbBtcDepegRecoveryTime > 0 && !cbBtcDepegged) {
            uint256 stabilityEnd = cbBtcDepegRecoveryTime + Constants.DEPEG_STABILITY_PERIOD;
            status.cbBtcInStabilityPeriod = block.timestamp < stabilityEnd;
            status.cbBtcStabilityTimeRemaining = status.cbBtcInStabilityPeriod ? stabilityEnd - block.timestamp : 0;
        }
    }

    /// @notice Timestamp of the last successful USDC feed check.
    function lastUsdcUpdateTime() external view returns (uint256) {
        return _lastUsdcUpdateTime;
    }

    /// @notice Timestamp of the last cbBTC depeg status report.
    function lastCbBtcDepegUpdate() external view returns (uint256) {
        return _lastCbBtcDepegUpdate;
    }

    function _maybeReportCbBtcDepegStatus(uint256 deviationBps) private {
        bool isDepegDetected = deviationBps >= Constants.CBBTC_DEPEG_THRESHOLD_BPS;
        // slither-disable-next-line timestamp
        bool shouldUpdate = isDepegDetected || lastReportedDepeg
            || (block.timestamp >= _lastCbBtcDepegUpdate + Constants.PRICE_PUSH_INTERVAL);

        if (!shouldUpdate) return;

        _lastCbBtcDepegUpdate = SafeCast.toUint40(block.timestamp);
        lastReportedDepeg = isDepegDetected;
        _updateCbBtcDepegStatus(deviationBps);
        emit CbBtcDepegStatusReported(deviationBps);
    }

    function _updateUsdcPriceIfNeeded() private returns (bool) {
        (uint256 normalizedPrice, uint80 roundId) = _readUsdcPrice();
        if (!_isUsdcDepegged(normalizedPrice) && !_shouldUpdateUsdcPrice()) {
            return false;
        }

        // aderyn-fp-next-line(unchecked-return)
        return _reportUsdcPrice(normalizedPrice, roundId);
    }

    function _reportUsdcPrice(uint256 normalizedPrice, uint80 roundId) private returns (bool) {
        _lastUsdcUpdateTime = SafeCast.toUint40(block.timestamp);

        if (hasReportedUsdcRound && roundId <= lastReportedUsdcRoundId) {
            return false;
        }

        lastReportedUsdcRoundId = roundId;
        hasReportedUsdcRound = true;
        lastReportedUsdcDepeg = _isUsdcDepegged(normalizedPrice);

        _updateUsdcDepegStatus(normalizedPrice);

        emit UsdcPriceReported(normalizedPrice);
        return true;
    }

    // Slither timestamp: USDC depeg stability window.
    // slither-disable-next-line timestamp
    function _updateUsdcDepegStatus(uint256 newUsdcPrice) private {
        if (_isUsdcDepegged(newUsdcPrice)) {
            if (!usdcDepegged) {
                usdcDepegged = true;
                lastUsdcDepegTrigger = block.timestamp;
                emit USDCDepegTriggered(newUsdcPrice, Constants.USDC_DEPEG_THRESHOLD);
            }
            usdcDepegRecoveryTime = 0;
            return;
        }

        if (usdcDepegged) {
            usdcDepegged = false;
            usdcDepegRecoveryTime = block.timestamp;
            emit USDCPegRestored(newUsdcPrice);
        } else if (
            usdcDepegRecoveryTime > 0 && block.timestamp >= usdcDepegRecoveryTime + Constants.DEPEG_STABILITY_PERIOD
        ) {
            usdcDepegRecoveryTime = 0;
        }
    }

    // Slither timestamp: cbBTC depeg stability window.
    // slither-disable-next-line timestamp
    function _updateCbBtcDepegStatus(uint256 deviationBps) private {
        if (deviationBps >= Constants.CBBTC_DEPEG_THRESHOLD_BPS) {
            if (!cbBtcDepegged) {
                cbBtcDepegged = true;
                lastCbBtcDepegTrigger = block.timestamp;
                emit CbBtcDepegTriggered(deviationBps);
            }
            cbBtcDepegRecoveryTime = 0;
            cbBtcConsecutiveHealthyPrints = 0;
            return;
        }

        if (cbBtcDepegged) {
            uint8 prints = cbBtcConsecutiveHealthyPrints + 1;
            if (prints >= Constants.RECOVERY_CONSECUTIVE_PRINTS) {
                cbBtcDepegged = false;
                cbBtcConsecutiveHealthyPrints = 0;
                cbBtcDepegRecoveryTime = block.timestamp;
                emit CbBtcPegRestored(deviationBps);
            } else {
                cbBtcConsecutiveHealthyPrints = prints;
                emit CbBtcRecoveryProgress(prints, Constants.RECOVERY_CONSECUTIVE_PRINTS);
            }
        } else if (
            cbBtcDepegRecoveryTime > 0 && block.timestamp >= cbBtcDepegRecoveryTime + Constants.DEPEG_STABILITY_PERIOD
        ) {
            cbBtcDepegRecoveryTime = 0;
        }
    }

    function _validateFeedFreshness(AggregatorV3Interface feed, uint256 freshnessThreshold) private view {
        // slither-disable-next-line unused-return
        // aderyn-fp-next-line(unchecked-return)
        _readFeed(feed, freshnessThreshold);
    }

    /// @dev Reverts if the L2 sequencer is down or the grace period after recovery has not elapsed
    // Slither timestamp,unused-return: L2 sequencer pattern; partial unpack; grace window.
    // slither-disable-next-line timestamp,unused-return
    function _checkSequencer() private view {
        (, int256 answer, uint256 startedAt,,) = sequencerUptimeFeed.latestRoundData();

        if (answer != 0) revert PriceOracle__SequencerDown();

        uint256 timeSinceUp = block.timestamp - startedAt;
        if (timeSinceUp < Constants.SEQUENCER_GRACE_PERIOD) {
            revert PriceOracle__GracePeriodNotOver(timeSinceUp, Constants.SEQUENCER_GRACE_PERIOD);
        }
    }

    // Slither timestamp: update throttle.
    // slither-disable-next-line timestamp
    function _shouldUpdateUsdcPrice() private view returns (bool) {
        return lastReportedUsdcDepeg || block.timestamp >= _lastUsdcUpdateTime + Constants.PRICE_PUSH_INTERVAL;
    }

    // Slither timestamp: Chainlink heartbeat staleness check; minutes-scale tolerance.
    // slither-disable-next-line timestamp
    function _readUsdcPrice() private view returns (uint256 price, uint80 roundId) {
        try usdcPriceFeed.latestRoundData() returns (
            uint80 feedRoundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound
        ) {
            (bool ok, bool stale) = _isValidRoundData(
                feedRoundId, answer, startedAt, updatedAt, answeredInRound, Constants.USDC_PRICE_FRESHNESS_THRESHOLD
            );
            if (!ok || stale) revert PriceOracle__USDCUpdateFailed();
            if (!_hasExpectedDecimals(usdcPriceFeed)) {
                revert PriceOracle__USDCUpdateFailed();
            }
            _validateBounds(usdcPriceFeed, answer);
            price = SafeCast.toUint256(answer);
            roundId = feedRoundId;
        } catch {
            revert PriceOracle__USDCUpdateFailed();
        }
    }

    function _readFeed(AggregatorV3Interface feed, uint256 freshnessThreshold)
        private
        view
        returns (uint256 price, uint256 updatedAt)
    {
        try feed.latestRoundData() returns (
            uint80 roundId, int256 answer, uint256 startedAt, uint256 roundUpdatedAt, uint80 answeredInRound
        ) {
            (bool ok, bool stale) =
                _isValidRoundData(roundId, answer, startedAt, roundUpdatedAt, answeredInRound, freshnessThreshold);
            if (!ok) revert PriceOracle__IncompleteRound();
            if (stale) {
                revert PriceOracle__StalePrice(roundUpdatedAt, freshnessThreshold);
            }
            if (!_hasExpectedDecimals(feed)) {
                revert PriceOracle__IncompleteRound();
            }

            _validateBounds(feed, answer);
            price = SafeCast.toUint256(answer);
            updatedAt = roundUpdatedAt;
        } catch {
            revert PriceOracle__IncompleteRound();
        }
    }

    // Slither timestamp: admin-time freshness window.
    // slither-disable-next-line timestamp
    function _validateConfiguredPriceFeed(AggregatorV3Interface feed, uint256 freshnessThreshold) private view {
        try feed.decimals() returns (uint8 reportedDecimals) {
            if (reportedDecimals != uint8(Constants.PRICE_FEED_DECIMALS)) {
                revert PriceOracle__InvalidAddress();
            }
        } catch {
            revert PriceOracle__InvalidAddress();
        }

        try feed.latestRoundData() returns (
            uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound
        ) {
            if (
                answeredInRound < roundId || answer <= 0 || block.timestamp - updatedAt > freshnessThreshold
                    || updatedAt < startedAt
            ) {
                revert PriceOracle__InvalidAddress();
            }
            _validateBounds(feed, answer);
        } catch {
            revert PriceOracle__InvalidAddress();
        }
    }

    // Slither unused-return: partial tuple unpack.
    // slither-disable-next-line unused-return
    function _validateConfiguredSequencerFeed(AggregatorV3Interface feed) private view {
        try feed.latestRoundData() returns (uint80, int256 answer, uint256 startedAt, uint256 updatedAt, uint80) {
            if (answer != 0 || updatedAt < startedAt) {
                revert PriceOracle__InvalidAddress();
            }
        } catch {
            revert PriceOracle__InvalidAddress();
        }
    }

    // Slither timestamp: Chainlink heartbeat freshness.
    // slither-disable-next-line timestamp
    function _isValidRoundData(
        uint80 roundId,
        int256 answer,
        uint256 startedAt,
        uint256 updatedAt,
        uint80 answeredInRound,
        uint256 freshnessThreshold
    ) private view returns (bool ok, bool stale) {
        ok = answeredInRound >= roundId && answer > 0 && updatedAt >= startedAt;
        stale = block.timestamp - updatedAt > freshnessThreshold;
    }

    function _hasExpectedDecimals(AggregatorV3Interface feed) private view returns (bool) {
        try feed.decimals() returns (uint8 reportedDecimals) {
            return reportedDecimals == uint8(Constants.PRICE_FEED_DECIMALS);
        } catch {
            return false;
        }
    }

    function _validateBounds(AggregatorV3Interface feed, int256 answer) private view {
        (bool ok, bytes memory data) =
            address(feed).staticcall(abi.encodeWithSelector(IFeedBoundsView.aggregator.selector));
        if (ok && data.length >= Constants.ABI_WORD_SIZE) {
            address agg = abi.decode(data, (address));
            if (agg != address(0)) _probeBoundsAt(agg, answer);
        }

        _probeBoundsAt(address(feed), answer);
    }

    function _probeBoundsAt(address target, int256 answer) private view {
        (bool minOk, bytes memory minData) =
            target.staticcall(abi.encodeWithSelector(IFeedBoundsView.minAnswer.selector));
        if (minOk && minData.length >= Constants.ABI_WORD_SIZE) {
            int192 minA = abi.decode(minData, (int192));
            if (answer <= int256(minA)) {
                revert PriceOracle__OutOfBounds(answer, int256(minA), int256(0));
            }
        }

        (bool maxOk, bytes memory maxData) =
            target.staticcall(abi.encodeWithSelector(IFeedBoundsView.maxAnswer.selector));
        if (maxOk && maxData.length >= Constants.ABI_WORD_SIZE) {
            int192 maxA = abi.decode(maxData, (int192));
            if (answer >= int256(maxA)) {
                revert PriceOracle__OutOfBounds(answer, int256(0), int256(maxA));
            }
        }
    }

    function _isUsdcDepegged(uint256 normalizedPrice) private pure returns (bool) {
        return
            (normalizedPrice < Constants.USDC_DEPEG_THRESHOLD)
                || (normalizedPrice > Constants.USDC_UPPER_DEPEG_THRESHOLD);
    }
}
