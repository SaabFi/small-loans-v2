// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

/**
 * @title ITwapOracle
 * @author 0xjoma.base.eth
 * @notice Interface for time-weighted average cbBTC price calculator
 * @custom:security-contact security@saabfi.com
 */
interface ITwapOracle {
    /// @notice Emitted when a new cbBTC price is recorded
    /// @param price Latest cbBTC price
    event PriceUpdated(uint256 indexed price);

    /// @notice Emitted when the oracle starts rebuilding a fresh observation window
    /// @param timestamp When warm-up started
    event ObservationWarmupStarted(uint256 indexed timestamp);

    /// @notice Emitted when the oracle finishes rebuilding a fresh observation window
    /// @param timestamp When warm-up completed
    /// @param observations Number of observations recorded during warm-up
    event ObservationWarmupCompleted(uint256 indexed timestamp, uint16 observations);

    /// @notice Thrown when a TWAP request uses a period other than the protocol TWAP period
    error TwapOracle__InvalidPeriod();

    /// @notice Thrown when not enough price history is available
    error TwapOracle__InsufficientHistory();

    /// @notice Thrown when price update fails
    error TwapOracle__UpdateFailed();

    /// @notice Thrown when price data is too old to use
    /// @param lastUpdate When prices were last updated
    /// @param maxAge How old data can be before it's considered stale
    error TwapOracle__StaleData(uint256 lastUpdate, uint256 maxAge);

    /// @notice Thrown when cbBTC is depegged or in its stability cooldown
    error TwapOracle__DepegActive();

    /// @notice Thrown when TWAP reads are blocked while the observation window is rebuilding
    /// @param currentObservations Observations recorded during the current rebuild
    /// @param required Observations needed to exit warm-up
    error TwapOracle__ObservationWarmup(uint16 currentObservations, uint16 required);

    /// @notice Updates the price history with current cbBTC price
    function updatePrice() external;

    /// @notice Returns average cbBTC price over the protocol TWAP period
    /// @param period Must equal the protocol TWAP period
    /// @return twapPrice Time-weighted average cbBTC price
    function getTwap(uint256 period) external view returns (uint256 twapPrice);

    /// @notice Returns average cbBTC price over the default time period
    /// @return twapPrice Time-weighted average cbBTC price
    function getDefaultTwap() external view returns (uint256 twapPrice);

    /// @notice Returns cbBTC price for collateral calculations
    /// @return twapPrice Time-weighted average cbBTC price
    function getPriceForCollateral() external view returns (uint256 twapPrice);

    /// @notice Checks if average price can be calculated for the protocol TWAP period
    /// @param period Must equal the protocol TWAP period
    /// @return canCalculate True if calculation is possible
    /// @return reason Why calculation failed (if it did)
    function canCalculateTwap(uint256 period) external view returns (bool canCalculate, string memory reason);

    /// @notice Returns when prices were last updated
    /// @return lastUpdate Timestamp of most recent price update
    function lastUpdateTime() external view returns (uint256 lastUpdate);

    /// @notice Returns freshness status of TWAP data
    /// @return isFresh True if data is within MAX_TWAP_AGE
    /// @return lastUpdate Timestamp of most recent price update
    /// @return maxAge Maximum allowed age before data is considered stale
    function getTwapFreshnessStatus() external view returns (bool isFresh, uint256 lastUpdate, uint256 maxAge);

    /// @notice Returns whether the oracle is rebuilding a fresh observation window
    /// @dev Reports only the oracle's locally synced warm-up state.
    /// @return warmingUp True if warm-up is active
    /// @return currentCount Observations recorded during the current rebuild
    /// @return requiredCount Observations needed to exit warm-up
    function getObservationWarmupStatus()
        external
        view
        returns (bool warmingUp, uint16 currentCount, uint16 requiredCount);

    /// @notice Returns the latest cbBTC depeg trigger that the TWAP oracle has handled
    /// @return triggerTimestamp Timestamp of the latest handled cbBTC depeg trigger
    function lastHandledCbBtcDepegTrigger() external view returns (uint256 triggerTimestamp);

    /// @notice Returns the default time period for price averaging
    /// @return defaultPeriod Default period in seconds
    function defaultTwapPeriod() external pure returns (uint256 defaultPeriod);
}
