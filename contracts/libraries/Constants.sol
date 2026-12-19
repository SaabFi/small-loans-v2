// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

/**
 * @title Constants
 * @author 0xjoma.base.eth
 * @notice All fixed values used throughout the protocol
 * @custom:security-contact security@saabfi.com
 */
library Constants {
    // Token Decimals
    uint256 internal constant USDC_DECIMALS = 6;
    uint256 internal constant CBBTC_DECIMALS = 8;
    uint256 internal constant PRICE_FEED_DECIMALS = 8;

    // Mathematical Constants
    uint256 internal constant ONE_E6 = 1e6;
    uint256 internal constant BASIS_POINTS = 1e4;
    uint256 internal constant MAX_BPS = 1e4; // alias for BASIS_POINTS
    uint256 internal constant ABI_WORD_SIZE = 32;

    // Collateral Ratios
    uint256 internal constant MIN_COLLATERAL_RATIO_BPS = 12_500; // 125% collateral, at most 80% LTV at origination
    uint256 internal constant MAX_COLLATERAL_RATIO_BPS = 2 * BASIS_POINTS; // 200%

    // Time
    uint256 internal constant INTEREST_PERIOD = 30 days;
    uint256 internal constant MICRO_LOAN_MATURITY = 60 days;
    uint256 internal constant PAYMENT_GRACE_PERIOD = 7 days;
    uint256 internal constant INTEREST_ACCRUAL_DENOMINATOR = BASIS_POINTS * MICRO_LOAN_MATURITY;

    // Protocol Limits
    uint256 internal constant MICRO_LOAN_MAX = 1000 * 10 ** USDC_DECIMALS;
    uint256 internal constant MICRO_LOAN_MIN = 1 * 10 ** USDC_DECIMALS;
    uint256 internal constant MAX_PAGE_SIZE = 100;

    // TWAP / Oracle
    uint8 internal constant RECOVERY_CONSECUTIVE_PRINTS = 3;
    uint256 internal constant TWAP_PERIOD = 1 hours;
    uint256 internal constant UPDATE_INTERVAL = 1 minutes;
    uint16 internal constant TWAP_OBSERVATION_BUFFER_SIZE = 61; // 1h @ 1min + 1
    uint256 internal constant MAX_TWAP_AGE = 5 minutes;
    uint256 internal constant PRICE_FRESHNESS_THRESHOLD = 1320; // seconds (22 min); cbBTC/BTC Chainlink heartbeat
    uint256 internal constant USDC_PRICE_FRESHNESS_THRESHOLD = 25 hours; // USDC/USD Chainlink heartbeat
    uint256 internal constant PRICE_PUSH_INTERVAL = 5 minutes;
    uint256 internal constant SEQUENCER_GRACE_PERIOD = 3600; // seconds (1 h)
    uint256 internal constant PRICE_SCALE = 1e8;

    // Emergency
    uint256 internal constant USDC_DEPEG_THRESHOLD = 98e6; // $0.98 in 8-decimal Chainlink USDC/USD price
    uint256 internal constant USDC_UPPER_DEPEG_THRESHOLD = 102e6; // $1.02 in 8-decimal Chainlink USDC/USD price
    uint256 internal constant DEPEG_STABILITY_PERIOD = 15 minutes;
    uint256 internal constant CBBTC_DEPEG_THRESHOLD_BPS = 500;

    // Fixed upfront commitment fee
    uint256 internal constant COMMITMENT_FEE_MIN_BPS = 200;
    uint256 internal constant COMMITMENT_FEE_DEFAULT_BPS = 200;
    uint256 internal constant COMMITMENT_FEE_MAX_BPS = 400;

    // Dynamic interest model
    uint256 internal constant INTEREST_MODEL_SCALE = 1e18;

    uint256 internal constant MIN_INTEREST_BPS = 0;
    uint256 internal constant MAX_INTEREST_BPS = 1600;
    uint256 internal constant TARGET_UTILIZATION_BPS = 8000;
    uint256 internal constant INTEREST_CAP_UTILIZATION_BPS = 9500;
    uint256 internal constant INITIAL_INTEREST_AT_TARGET_BPS = 800;

    uint256 internal constant ADAPT_UP_BPS_PER_DAY = 150;
    uint256 internal constant ADAPT_DOWN_BPS_PER_DAY = 50;

    uint256 internal constant MAX_BAD_DEBT_STRESS_BPS = 600;
    /// @dev 200% (2x principal lost); scales bad-debt stress surcharge.
    uint256 internal constant BAD_DEBT_STRESS_MULTIPLIER_BPS = 2 * BASIS_POINTS;
    uint256 internal constant STRESS_DECAY_BPS_PER_DAY = 50;

    uint256 internal constant SECONDS_PER_DAY = 1 days;

    // Roles (AccessManager uint64 IDs; 0 = ADMIN_ROLE reserved by OZ, max = PUBLIC_ROLE)
    uint64 internal constant PARAMS_ADMIN_ROLE = 1;
    uint64 internal constant CRITICAL_ADMIN_ROLE = 2;
    uint64 internal constant GUARDIAN_ROLE = 3;
    uint64 internal constant DEFAULT_KEEPER_ROLE = 4;
    uint64 internal constant TREASURY_REPLENISHER_ROLE = 5;
    uint64 internal constant UNPAUSE_ROLE = 6;
    uint64 internal constant BUYBACK_KEEPER_ROLE = 7;

    // Role delays
    uint32 internal constant PARAMS_DELAY = 24 hours;
    uint32 internal constant CRITICAL_DELAY = 48 hours;
    uint32 internal constant UNPAUSE_DELAY = 1 hours;

    // Treasury safeWallet rotation timelock
    uint256 internal constant SAFE_WALLET_TIMELOCK = 7 days;
    uint256 internal constant SAFE_WALLET_GRACE_PERIOD = 14 days;
}
