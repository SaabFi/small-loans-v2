// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

/**
 * @title IPriceOracle
 * @author 0xjoma.base.eth
 * @notice Interface for validated price feeds and oracle-derived depeg state
 * @custom:security-contact security@saabfi.com
 */
interface IPriceOracle {
    /// @notice Oracle-derived depeg and recovery state.
    struct DepegStatus {
        bool usdcDepegged;
        bool cbBtcDepegged;
        bool usdcInStabilityPeriod;
        bool cbBtcInStabilityPeriod;
        uint256 usdcStabilityTimeRemaining;
        uint256 cbBtcStabilityTimeRemaining;
        uint256 lastUsdcDepegTrigger;
        uint256 lastCbBtcDepegTrigger;
        uint256 usdcRecoveryTime;
        uint256 cbBtcRecoveryTime;
        uint8 cbBtcConsecutiveHealthyPrints;
        uint8 requiredHealthyPrints;
    }

    /// @notice Emitted when cbBTC/USD oracle is updated
    /// @param oldOracle Previous oracle address
    /// @param newOracle New oracle address
    /// @param caller Address that initiated the update
    event CbBtcOracleUpdated(address indexed oldOracle, address indexed newOracle, address indexed caller);

    /// @notice Emitted when BTC/USD oracle is updated
    /// @param oldOracle Previous oracle address
    /// @param newOracle New oracle address
    /// @param caller Address that initiated the update
    event BtcUsdOracleUpdated(address indexed oldOracle, address indexed newOracle, address indexed caller);

    /// @notice Emitted when USDC oracle is updated
    /// @param oldOracle Previous oracle address
    /// @param newOracle New oracle address
    /// @param caller Address that initiated the update
    event UsdcOracleUpdated(address indexed oldOracle, address indexed newOracle, address indexed caller);

    /// @notice Emitted when USDC price is reported
    /// @param price USDC price in USD (8 decimals)
    event UsdcPriceReported(uint256 indexed price);

    /// @notice Emitted when cbBTC depeg status is reported
    /// @param deviationBps Deviation in basis points from BTC price
    event CbBtcDepegStatusReported(uint256 indexed deviationBps);

    /// @notice Emitted when USDC leaves the configured peg band.
    event USDCDepegTriggered(uint256 indexed usdcPrice, uint256 indexed threshold);

    /// @notice Emitted when USDC returns to the configured peg band.
    event USDCPegRestored(uint256 indexed usdcPrice);

    /// @notice Emitted when cbBTC deviation from BTC reaches the configured threshold.
    event CbBtcDepegTriggered(uint256 indexed deviationBps);

    /// @notice Emitted when the required healthy cbBTC prints restore the peg.
    event CbBtcPegRestored(uint256 indexed deviationBps);

    /// @notice Emitted for each in-band cbBTC print before recovery is confirmed.
    event CbBtcRecoveryProgress(uint8 healthyPrintCount, uint8 required);

    /// @notice Emitted when the sequencer uptime feed is updated
    /// @param oldFeed Previous sequencer feed address
    /// @param newFeed New sequencer feed address
    /// @param caller Address that initiated the update
    event SequencerFeedUpdated(address indexed oldFeed, address indexed newFeed, address indexed caller);

    /// @notice Thrown when an invalid address is provided for price feed
    error PriceOracle__InvalidAddress();

    /// @notice Thrown when price data is too old to use
    /// @param lastUpdate When the price was last updated
    /// @param maxAge How old price data can be before it's stale
    error PriceOracle__StalePrice(uint256 lastUpdate, uint256 maxAge);

    /// @notice Thrown when price feed data is incomplete or corrupted
    error PriceOracle__IncompleteRound();

    /// @notice Thrown when Chainlink reports an answer at or beyond configured aggregator bounds
    /// @param answer Reported feed answer
    /// @param minAnswer Minimum feed answer that triggered the guard, or 0 when not checked
    /// @param maxAnswer Maximum feed answer that triggered the guard, or 0 when not checked
    error PriceOracle__OutOfBounds(int256 answer, int256 minAnswer, int256 maxAnswer);

    /// @notice Thrown when USDC price update fails during depeg monitoring
    error PriceOracle__USDCUpdateFailed();

    /// @notice Thrown when the L2 sequencer is down
    error PriceOracle__SequencerDown();

    /// @notice Thrown when the sequencer grace period has not elapsed after recovery
    /// @param timeSinceUp Seconds since the sequencer came back up
    /// @param gracePeriod Required grace period in seconds
    error PriceOracle__GracePeriodNotOver(uint256 timeSinceUp, uint256 gracePeriod);

    /// @notice Updates depeg status and returns the current cbBTC/USD price
    /// @return price Current cbBTC price (8 decimals)
    /// @return updatedAt Timestamp of the cbBTC/USD feed round used for `price`
    function updateAndFetchCbBtcPrice() external returns (uint256 price, uint256 updatedAt);

    /// @notice Updates USDC price for depeg monitoring
    /// @return success True if a newer USDC round was reported; false when throttled or the round is not newer
    function updateUsdcPrice() external returns (bool success);

    /// @notice Updates the cbBTC/USD price feed
    /// @param newOracle New cbBTC/USD price feed address
    function updateCbBtcOracle(address newOracle) external;

    /// @notice Updates the BTC/USD price feed
    /// @param newOracle New BTC/USD price feed address
    function updateBtcUsdOracle(address newOracle) external;

    /// @notice Updates the USDC price feed
    /// @param newUsdcOracle New USDC price feed address
    function updateUsdcOracle(address newUsdcOracle) external;

    /// @notice Updates the L2 sequencer uptime feed
    /// @param newFeed New sequencer uptime feed address
    function updateSequencerFeed(address newFeed) external;

    /// @notice Returns the current validated cbBTC/USD spot price without state updates
    /// @dev Checks L2 sequencer health and Chainlink freshness for both cbBTC/USD and BTC/USD;
    /// BTC/USD is validated but not returned, so callers see the same feed-health assumptions as origination.
    /// @return price Current cbBTC/USD spot price (8 decimals)
    function getValidatedCbBtcSpotPrice() external view returns (uint256 price);

    /// @notice Returns view-only oracle data used to preview loan origination
    /// @dev Reverts on sequencer/feed failures. Always reads the live USDC price so origination is not throttled.
    /// @return cbBtcPrice Current cbBTC/USD spot price (8 decimals)
    /// @return usdcWouldDepeg True if the current USDC price would block origination as a depeg
    /// @return cbBtcWouldDepeg True if the current cbBTC/BTC deviation would block origination as a depeg
    function previewOriginationOracleState()
        external
        view
        returns (uint256 cbBtcPrice, bool usdcWouldDepeg, bool cbBtcWouldDepeg);

    /// @notice Returns oracle-derived depeg and recovery state.
    function getDepegStatus() external view returns (DepegStatus memory status);
}
