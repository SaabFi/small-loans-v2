// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {Constants} from "./Constants.sol";

/**
 * @title PriceMath
 * @author 0xjoma.base.eth
 * @notice Pure math for cbBTC/BTC depeg detection
 * @custom:security-contact security@saabfi.com
 */
library PriceMath {
    /// @notice Ratio of cbBTC price to BTC price, expressed in basis points
    /// @param cbBtcPrice cbBTC/USD price (8 decimals)
    /// @param btcPrice BTC/USD price (8 decimals)
    /// @return ratio basis points (10000 == parity)
    // Named, directly tested primitive also consumed by the formal depeg harness.
    // aderyn-fp-next-line(internal-function-used-once)
    function ratioBps(uint256 cbBtcPrice, uint256 btcPrice) internal pure returns (uint256) {
        return Math.mulDiv(cbBtcPrice, Constants.BASIS_POINTS, btcPrice);
    }

    /// @notice Absolute deviation of cbBTC from BTC parity, in basis points
    /// @param cbBtcPrice cbBTC/USD price (8 decimals)
    /// @param btcPrice BTC/USD price (8 decimals)
    /// @return deviation |ratio - 10000| in basis points
    function deviationBps(uint256 cbBtcPrice, uint256 btcPrice) internal pure returns (uint256) {
        uint256 ratio = ratioBps(cbBtcPrice, btcPrice);
        return ratio > Constants.BASIS_POINTS ? ratio - Constants.BASIS_POINTS : Constants.BASIS_POINTS - ratio;
    }
}
