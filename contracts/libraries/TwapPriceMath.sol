// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";

import {Constants} from "./Constants.sol";
import {TickMath} from "./TickMath.sol";

/**
 * @title TwapPriceMath
 * @author 0xjoma.base.eth
 * @notice Converts cbBTC/USD prices (8-decimal fixed-point) to and from Uniswap V3 tick coordinates.
 *         Adopts V3's log-base-1.0001 tick encoding so the representable price range matches a V3 pool —
 *         `int24` ticks span prices from ~2^-128 to ~2^128 of the unit price (~38 orders of magnitude).
 * @dev `Constants.PRICE_SCALE = 1e8` is the 8-decimal price scaling factor. Its square root `1e4` is
 *      exact, which avoids a runtime `Math.sqrt` on the scale factor and keeps the forward conversion
 *      deterministic.
 * @custom:security-contact security@saabfi.com
 */
library TwapPriceMath {
    /// @dev sqrt(Constants.PRICE_SCALE = 1e8) = 1e4. Precomputed.
    uint256 private constant SQRT_PRICE_SCALE = 1e4;

    /// @dev Smallest sqrtPriceX96 whose round-trip via `tickToPrice` yields a non-zero
    /// 8-decimal price. Equals `ceil(2^96 / sqrt(PRICE_SCALE)) = 7922816251426433759354396`.
    /// Below this, `sqrtPriceX96^2 * PRICE_SCALE / 2^192` floors to 0 and `tickToPrice`
    /// reverts. `priceToTick` enforces the matching lower bound post-flooring.
    uint256 private constant MIN_SQRT_PRICE_X96_NONZERO_RT = ((1 << 96) + SQRT_PRICE_SCALE - 1) / SQRT_PRICE_SCALE;

    /// @notice Thrown when the input price's sqrtPriceX96 falls outside V3's representable range
    error TwapPriceMath__PriceOutOfRange(uint256 price);

    /// @notice Thrown when `tickToPrice` would round down to 0.
    /// @dev Unreachable from protocol entry points; `priceToTick` filters inputs upstream.
    error TwapPriceMath__TickUnderflow(int24 tick);

    /// @notice Converts an 8-decimal cbBTC/USD price into a Uniswap V3 tick.
    /// @dev sqrtPriceX96 = mulDiv(Math.sqrt(price), 2^96, SQRT_PRICE_SCALE).
    /// Reverts with `TwapPriceMath__PriceOutOfRange` when sqrtPriceX96 is outside V3 range
    /// or when the floored tick's sqrtPriceX96 falls below `MIN_SQRT_PRICE_X96_NONZERO_RT`.
    /// @param price 8-decimal cbBTC/USD price
    /// @return tick Greatest V3 tick whose ratio ≤ implied price
    function priceToTick(uint256 price) internal pure returns (int24) {
        if (price == 0) {
            revert TwapPriceMath__PriceOutOfRange(price);
        }

        uint256 sqrtPriceX96 = Math.mulDiv(Math.sqrt(price), 1 << 96, SQRT_PRICE_SCALE);

        if (sqrtPriceX96 < TickMath.MIN_SQRT_RATIO || sqrtPriceX96 >= TickMath.MAX_SQRT_RATIO) {
            revert TwapPriceMath__PriceOutOfRange(price);
        }

        int24 tick = TickMath.getTickAtSqrtRatio(SafeCast.toUint160(sqrtPriceX96));

        // getTickAtSqrtRatio floors; the stored tick can fall below MIN_SQRT_PRICE_X96_NONZERO_RT
        // even when input did not. Reject so TwapOracle._calculateTwap callers can rely on tickToPrice totality.
        if (uint256(TickMath.getSqrtRatioAtTick(tick)) < MIN_SQRT_PRICE_X96_NONZERO_RT) {
            revert TwapPriceMath__PriceOutOfRange(price);
        }

        return tick;
    }

    /// @notice Converts a Uniswap V3 tick into an 8-decimal cbBTC/USD price.
    /// @dev price = sqrtPriceX96^2 * PRICE_SCALE / 2^192. Two branches mirror V3's
    /// OracleLibrary.getQuoteAtTick: if sqrtPriceX96 ≤ type(uint128).max the square fits uint256
    /// and we mulDiv with 2^192; otherwise shrink in two steps to avoid overflow.
    /// @param tick V3 tick in [MIN_TICK, MAX_TICK]
    /// @return price 8-decimal cbBTC/USD price (rounds toward zero)
    function tickToPrice(int24 tick) internal pure returns (uint256 price) {
        uint160 sqrtPriceX96 = TickMath.getSqrtRatioAtTick(tick);

        if (sqrtPriceX96 <= type(uint128).max) {
            uint256 ratioX192 = uint256(sqrtPriceX96) * sqrtPriceX96;
            price = Math.mulDiv(ratioX192, Constants.PRICE_SCALE, 1 << 192);
        } else {
            uint256 ratioX128 = Math.mulDiv(sqrtPriceX96, sqrtPriceX96, 1 << 64);
            price = Math.mulDiv(ratioX128, Constants.PRICE_SCALE, 1 << 128);
        }

        if (price == 0) {
            revert TwapPriceMath__TickUnderflow(tick);
        }
    }
}
