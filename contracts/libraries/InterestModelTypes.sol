// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

/**
 * @title InterestModelTypes
 * @author 0xjoma.base.eth
 * @notice Shared value types for the LendingPool-owned utilization interest model
 * @custom:security-contact security@saabfi.com
 */
library InterestModelTypes {
    /// @notice Configuration for the marginal utilization, drift, and bad-debt-stress interest model.
    /// @dev Interest-rate, drift, and stress fields are basis points of the fixed 60-day term.
    ///      Utilization fields use `Constants.MAX_BPS = 10000`; `badDebtStressMultiplierBps`
    ///      scales loss-bps by ratio (default 20000 = 2x). Each loan locks the blended incremental
    ///      rate produced by integrating the capped marginal curve over its utilization interval.
    struct DynamicInterestConfig {
        uint16 targetUtilizationBps;
        uint16 interestCapUtilizationBps;
        uint16 minInterestBps;
        uint16 maxInterestBps;
        uint16 adaptUpBpsPerDay;
        uint16 adaptDownBpsPerDay;
        uint16 maxBadDebtStressBps;
        uint16 stressDecayBpsPerDay;
        uint16 badDebtStressMultiplierBps;
    }
}
