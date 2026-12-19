// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";

import {IPriceOracle} from "../interfaces/IPriceOracle.sol";
import {ITwapOracle} from "../interfaces/ITwapOracle.sol";
import {IBtc4Stable} from "../interfaces/IBtc4Stable.sol";
import {Constants} from "../libraries/Constants.sol";
import {TwapPriceMath} from "../libraries/TwapPriceMath.sol";

/**
 * @title TwapOracle
 * @author 0xjoma.base.eth
 * @notice Calculates time-weighted average cbBTC prices to prevent manipulation
 * @custom:security-contact security@saabfi.com
 */
contract TwapOracle is ITwapOracle, ReentrancyGuardTransient {
    /// @dev V3-style log-tick observation packed into one storage slot.
    struct Observation {
        uint32 blockTimestamp;
        int56 tickCumulative;
        bool initialized;
    }

    /// @notice Maximum number of price observations stored (1 hour @ 1min + 1)
    uint16 private constant BUFFER_SIZE = 61;

    /// @notice Reference to main protocol contract to check depeg status
    IBtc4Stable private immutable btc4Stable;
    /// @notice Upstream price provider used to fetch the current cbBTC spot price
    IPriceOracle public immutable priceOracle;
    /// @dev Circular buffer storing historical price observations
    Observation[BUFFER_SIZE] private priceObservations;
    /// @dev Current position in the circular buffer for next observation
    uint16 private observationIndex;
    /// @dev Total number of valid observations stored (max: BUFFER_SIZE)
    uint16 private observationsCount;
    /// @dev Timestamp of the last price update
    uint40 private lastUpdateTimestamp;
    /// @dev Last V3-style log tick used for cumulative extrapolation.
    int24 private lastTick;
    /// @inheritdoc ITwapOracle
    uint256 public lastHandledCbBtcDepegTrigger;
    /// @dev Number of fresh observations recorded during the active observation rebuild.
    uint16 private observationWarmupCount;
    /// @dev Whether TWAP reads are blocked while rebuilding a contiguous observation window.
    bool private inObservationWarmup;

    /// @notice Initializes the TWAP oracle with price feed and protocol reference
    /// @param _priceOracle Address of the upstream PriceOracle contract
    /// @param _btc4Stable Address of the main Btc4Stable protocol contract
    constructor(address _priceOracle, address _btc4Stable) {
        if (_priceOracle == address(0) || _btc4Stable == address(0)) {
            revert ITwapOracle.TwapOracle__UpdateFailed();
        }
        priceOracle = IPriceOracle(_priceOracle);
        btc4Stable = IBtc4Stable(_btc4Stable);
        observationIndex = BUFFER_SIZE - 1;
        observationsCount = 0;

        _initializeFirstObservation();
    }

    /// @inheritdoc ITwapOracle
    // Slither reentrancy-benign,timestamp: nonReentrant; rate-limit window.
    // slither-disable-next-line reentrancy-benign,timestamp
    function updatePrice() external override nonReentrant {
        if (block.timestamp < lastUpdateTimestamp + Constants.UPDATE_INTERVAL) {
            return;
        }

        uint32 currentTimestamp = SafeCast.toUint32(block.timestamp);
        uint40 previousUpdateTimestamp = lastUpdateTimestamp;

        uint256 price = _fetchLatestPrice();

        // The fetch can report cbBTC depeg synchronously; resync before writing the fetched price.
        // aderyn-fp-next-line(reentrancy-state-change) view call to immutable in-protocol contract; nonReentrant
        IBtc4Stable.EmergencyStatus memory state = btc4Stable.getSystemState();
        _syncObservationWarmup(state);
        if (state.cbBtcDepegged || state.cbBtcInStabilityPeriod) {
            return;
        }

        if (block.timestamp > uint256(previousUpdateTimestamp) + Constants.MAX_TWAP_AGE) {
            _startObservationWarmup();
        }

        lastUpdateTimestamp = SafeCast.toUint40(block.timestamp);

        int24 tick = _priceToTick(price);
        _writeObservation(tick, currentTimestamp);

        if (inObservationWarmup) {
            // Resets on warm-up start and cannot exceed BUFFER_SIZE before the gate closes.
            unchecked {
                ++observationWarmupCount;
            }
            if (observationWarmupCount >= BUFFER_SIZE) {
                inObservationWarmup = false;
                emit ObservationWarmupCompleted(block.timestamp, observationWarmupCount);
            }
        }

        emit PriceUpdated(price);
    }

    /// @inheritdoc ITwapOracle
    function getTwap(uint256 period) external view override returns (uint256 twapPrice) {
        if (period != Constants.TWAP_PERIOD) {
            revert ITwapOracle.TwapOracle__InvalidPeriod();
        }
        _requireObservationDensity();

        _validateTwapFreshness();
        return _calculateTwap(SafeCast.toUint32(period));
    }

    /// @inheritdoc ITwapOracle
    function getPriceForCollateral() external view override returns (uint256 twapPrice) {
        return getDefaultTwap();
    }

    /// @inheritdoc ITwapOracle
    // Slither timestamp: TWAP freshness window.
    // slither-disable-next-line timestamp
    function canCalculateTwap(uint256 period) external view override returns (bool, string memory) {
        if (period != Constants.TWAP_PERIOD) {
            return (false, "Invalid period");
        }
        if (block.timestamp > lastUpdateTimestamp + Constants.MAX_TWAP_AGE) {
            return (false, "TWAP data is stale");
        }

        IBtc4Stable.EmergencyStatus memory state = btc4Stable.getSystemState();
        if (state.cbBtcDepegged || state.cbBtcInStabilityPeriod) {
            return (false, "cbBTC depeg active");
        }

        if (_isObservationWarmupActive(state)) {
            return (false, "Observation warmup in progress");
        }

        if (observationsCount < BUFFER_SIZE) {
            return (false, "Insufficient observations");
        }

        uint32 oldestTime = _getOldestObservationTimestamp();
        if (uint32(block.timestamp) - oldestTime < period) {
            return (false, "Insufficient price history");
        }
        return (true, "");
    }

    /// @inheritdoc ITwapOracle
    function lastUpdateTime() external view override returns (uint256) {
        return lastUpdateTimestamp;
    }

    /// @inheritdoc ITwapOracle
    // Slither timestamp: freshness status window.
    // slither-disable-next-line timestamp
    function getTwapFreshnessStatus() external view returns (bool, uint256, uint256) {
        return
            (
                block.timestamp <= lastUpdateTimestamp + Constants.MAX_TWAP_AGE,
                lastUpdateTimestamp,
                Constants.MAX_TWAP_AGE
            );
    }

    /// @notice Number of price observations currently stored.
    function observationCardinality() external view returns (uint16) {
        return observationsCount;
    }

    /// @inheritdoc ITwapOracle
    function getObservationWarmupStatus()
        external
        view
        override
        returns (bool warmingUp, uint16 currentCount, uint16 requiredCount)
    {
        return (inObservationWarmup, observationWarmupCount, BUFFER_SIZE);
    }

    /// @notice Returns a stored price observation by buffer index.
    function observations(uint256 index) external view returns (Observation memory) {
        return priceObservations[index];
    }

    /// @inheritdoc ITwapOracle
    function defaultTwapPeriod() external pure override returns (uint256) {
        return Constants.TWAP_PERIOD;
    }

    /// @inheritdoc ITwapOracle
    function getDefaultTwap() public view override returns (uint256 twapPrice) {
        _requireObservationDensity();

        _validateTwapFreshness();
        return _calculateTwap(SafeCast.toUint32(Constants.TWAP_PERIOD));
    }

    function _priceToTick(uint256 price) internal pure returns (int24) {
        return TwapPriceMath.priceToTick(price);
    }

    function _tickToPrice(int24 tick) internal pure returns (uint256) {
        return TwapPriceMath.tickToPrice(tick);
    }

    function _initializeFirstObservation() private {
        priceObservations[observationIndex] =
            Observation({blockTimestamp: SafeCast.toUint32(block.timestamp), tickCumulative: 0, initialized: false});
        lastUpdateTimestamp = SafeCast.toUint40(block.timestamp);
    }

    // Slither timestamp: observation timestamp assignment.
    // slither-disable-next-line timestamp
    function _writeObservation(int24 tick, uint32 blockTimestamp) private {
        Observation memory last = priceObservations[observationIndex];

        int56 tickCumulative = last.tickCumulative;
        if (last.initialized && blockTimestamp > last.blockTimestamp) {
            unchecked {
                tickCumulative += int56(lastTick) * int56(uint56(blockTimestamp - last.blockTimestamp));
            }
        }

        uint16 indexUpdated = (observationIndex + 1) % BUFFER_SIZE;

        priceObservations[indexUpdated] =
            Observation({blockTimestamp: blockTimestamp, tickCumulative: tickCumulative, initialized: true});

        observationIndex = indexUpdated;
        lastTick = tick;

        if (observationsCount < BUFFER_SIZE) {
            unchecked {
                ++observationsCount;
            }
        }
    }

    // Slither timestamp: freshness guard.
    // slither-disable-next-line timestamp
    function _fetchLatestPrice() private returns (uint256) {
        try priceOracle.updateAndFetchCbBtcPrice() returns (uint256 fetchedPrice, uint256 cbBtcUpdatedAt) {
            if (fetchedPrice == 0) {
                revert ITwapOracle.TwapOracle__UpdateFailed();
            }
            if (cbBtcUpdatedAt > block.timestamp) {
                revert ITwapOracle.TwapOracle__UpdateFailed();
            }
            return fetchedPrice;
        } catch {
            revert ITwapOracle.TwapOracle__UpdateFailed();
        }
    }

    function _syncObservationWarmup(IBtc4Stable.EmergencyStatus memory state) private {
        uint256 trigger = state.lastCbBtcDepegTrigger;
        if (trigger <= lastHandledCbBtcDepegTrigger) {
            return;
        }

        lastHandledCbBtcDepegTrigger = trigger;
        _startObservationWarmup();
    }

    function _startObservationWarmup() private {
        delete observationWarmupCount;
        inObservationWarmup = true;
        emit ObservationWarmupStarted(block.timestamp);
    }

    // Slither timestamp: MAX_TWAP_AGE check.
    // slither-disable-next-line timestamp
    function _validateTwapFreshness() private view {
        if (block.timestamp > lastUpdateTimestamp + Constants.MAX_TWAP_AGE) {
            revert ITwapOracle.TwapOracle__StaleData(lastUpdateTimestamp, Constants.MAX_TWAP_AGE);
        }

        IBtc4Stable.EmergencyStatus memory state = btc4Stable.getSystemState();
        if (state.cbBtcDepegged || state.cbBtcInStabilityPeriod) {
            revert ITwapOracle.TwapOracle__DepegActive();
        }

        if (_isObservationWarmupActive(state)) {
            uint16 count = state.lastCbBtcDepegTrigger > lastHandledCbBtcDepegTrigger ? 0 : observationWarmupCount;
            revert ITwapOracle.TwapOracle__ObservationWarmup(count, BUFFER_SIZE);
        }
    }

    function _isObservationWarmupActive(IBtc4Stable.EmergencyStatus memory state) private view returns (bool) {
        return inObservationWarmup || (state.lastCbBtcDepegTrigger > lastHandledCbBtcDepegTrigger);
    }

    function _requireObservationDensity() private view {
        if (observationsCount < BUFFER_SIZE) {
            revert ITwapOracle.TwapOracle__InsufficientHistory();
        }
    }

    // Slither timestamp: TWAP period window.
    // slither-disable-next-line timestamp
    function _calculateTwap(uint32 secondsAgo) private view returns (uint256) {
        uint32 oldestTime = _getOldestObservationTimestamp();
        uint32 currentTime = SafeCast.toUint32(block.timestamp);
        if ((currentTime <= oldestTime) || ((currentTime - oldestTime) < secondsAgo)) {
            revert ITwapOracle.TwapOracle__InsufficientHistory();
        }

        int56 before = _observeSingle(currentTime, secondsAgo);
        int56 latest = _observeSingle(currentTime, 0);
        int56 tickCumulativesDelta = latest - before;
        int56 denominator = int56(uint56(secondsAgo));
        int56 meanTick = tickCumulativesDelta / denominator;
        if (tickCumulativesDelta < 0 && tickCumulativesDelta % denominator != 0) {
            --meanTick;
        }

        // priceToTick stores only V3 ticks in [-887272, 887272], so their
        // arithmetic mean fits int24. Negative ticks represent sub-unit prices,
        // not negative prices.
        return _tickToPrice(SafeCast.toInt24(meanTick));
    }

    // Slither incorrect-equality,timestamp: Uniswap-V3 binary-search exact-match branches.
    // slither-disable-next-line incorrect-equality,timestamp
    function _observeSingle(uint32 time, uint32 secondsAgo) private view returns (int56) {
        if (secondsAgo == 0) {
            Observation memory last = priceObservations[observationIndex];
            if (last.initialized && time > last.blockTimestamp) {
                unchecked {
                    int56 delta = int56(lastTick) * int56(uint56(time - last.blockTimestamp));
                    return last.tickCumulative + delta;
                }
            }
            return last.tickCumulative;
        }

        uint32 target = time - secondsAgo;
        (Observation memory beforeOrAt, Observation memory atOrAfter) = _getSurroundingObservations(target);

        if (target == beforeOrAt.blockTimestamp) {
            return beforeOrAt.tickCumulative;
        } else if (target == atOrAfter.blockTimestamp) {
            return atOrAfter.tickCumulative;
        } else {
            uint32 observationTimeDelta = atOrAfter.blockTimestamp - beforeOrAt.blockTimestamp;
            uint32 targetDelta = target - beforeOrAt.blockTimestamp;
            int56 tickCumulativeDelta = atOrAfter.tickCumulative - beforeOrAt.tickCumulative;

            unchecked {
                int256 numerator = int256(tickCumulativeDelta) * int256(uint256(targetDelta));
                int256 denominator = int256(uint256(observationTimeDelta));
                int256 fraction = numerator / denominator;
                int256 sum = int256(beforeOrAt.tickCumulative) + fraction;

                return SafeCast.toInt56(sum);
            }
        }
    }

    // Slither timestamp: observation bracket search.
    // slither-disable-next-line timestamp
    function _getSurroundingObservations(uint32 target)
        private
        view
        returns (Observation memory beforeOrAt, Observation memory atOrAfter)
    {
        uint16 logicalCount = observationsCount;

        uint16 oldestIndex = observationsCount < BUFFER_SIZE ? uint16(0) : uint16((observationIndex + 1) % BUFFER_SIZE);

        uint16 low = 0;
        uint16 high = logicalCount - 2;
        // _calculateTwap enforces target in [oldest, newest], so the bracket
        // always exists; the loop is bounded by binary-search collapse.
        while (true) {
            uint16 mid = uint16((low + high) >> 1);
            uint16 beforePhysicalIndex = uint16((oldestIndex + mid) % BUFFER_SIZE);
            uint16 afterPhysicalIndex = uint16((oldestIndex + mid + 1) % BUFFER_SIZE);

            beforeOrAt = priceObservations[beforePhysicalIndex];
            atOrAfter = priceObservations[afterPhysicalIndex];

            bool targetAtOrAfter = beforeOrAt.blockTimestamp <= target;
            bool targetBefore = target <= atOrAfter.blockTimestamp;

            if (targetAtOrAfter && targetBefore) {
                return (beforeOrAt, atOrAfter);
            }

            if (!targetAtOrAfter) {
                high = mid - 1;
            } else {
                low = uint16(mid + 1);
            }
        }
    }

    function _getOldestObservationTimestamp() private view returns (uint32) {
        return observationsCount < BUFFER_SIZE
            ? priceObservations[0].blockTimestamp
            : priceObservations[(observationIndex + 1) % BUFFER_SIZE].blockTimestamp;
    }
}
