// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUniversalRouter} from "@uniswap/universal-router/contracts/interfaces/IUniversalRouter.sol";

import {IERC20Burnable} from "./IERC20Burnable.sol";
import {ITokenJar} from "./ITokenJar.sol";
import {ITreasury} from "./ITreasury.sol";

/**
 * @title IReleaser
 * @author 0xjoma.base.eth
 * @notice TokenJar policy: collect pays the Safe; buyback-keeper swaps burn SAABFI from pending USDC.
 * @custom:security-contact security@saabfi.com
 */
interface IReleaser {
    /// @notice Deploy-time configuration
    /// @param tokenJar TokenJar this policy drains
    /// @param saabfi SAABFI token burned after each buy
    /// @param treasury Treasury whose `safeWallet()` receives the company cut
    /// @param universalRouter Uniswap Universal Router with V4 support
    /// @param poolManager Uniswap V4 PoolManager used by `universalRouter`
    /// @param initialAuthority AccessManager
    /// @param buybackBps Share of each collect credited to pending buyback, in basis points
    /// @param poolFee Static Uniswap V4 LP fee
    /// @param tickSpacing Tick spacing of the hookless USDC/SAABFI V4 pool
    /// @param maxBuyUsdcPerTx Maximum USDC per `executeBuyback`
    struct Config {
        address tokenJar;
        address saabfi;
        address treasury;
        address universalRouter;
        address poolManager;
        address initialAuthority;
        uint16 buybackBps;
        uint24 poolFee;
        int24 tickSpacing;
        uint256 maxBuyUsdcPerTx;
    }

    /// @notice Emitted after TokenJar is drained and the company cut is paid
    /// @param companyRecipient `Treasury.safeWallet()` at execution
    /// @param companyUsdc USDC sent to the company recipient (6 decimals)
    /// @param pendingAdded USDC added to `pendingBuybackUsdc` (6 decimals)
    /// @param pendingBuybackUsdc Pending buyback USDC after this collect
    event Collected(
        address indexed companyRecipient, uint256 companyUsdc, uint256 pendingAdded, uint256 pendingBuybackUsdc
    );

    /// @notice Emitted after a buyback-keeper swap and burn
    /// @param usdcSpent USDC spent on the swap (6 decimals)
    /// @param saabfiBurned SAABFI burned
    /// @param minSaabfiOut Floor supplied by the buyback keeper
    event BuybackExecuted(uint256 usdcSpent, uint256 saabfiBurned, uint256 minSaabfiOut);

    /// @notice Emitted when buybacks are paused
    event BuybackPaused();

    /// @notice Emitted when buybacks are unpaused
    event BuybackUnpaused();

    /// @notice Emitted when the buyback share is updated
    /// @param previous Previous `buybackBps`
    /// @param next New `buybackBps`
    event BuybackBpsUpdated(uint16 previous, uint16 next);

    /// @notice Emitted when the per-transaction buyback cap is updated
    /// @param previous Previous `maxBuyUsdcPerTx`
    /// @param next New `maxBuyUsdcPerTx`
    event MaxBuyUsdcPerTxUpdated(uint256 previous, uint256 next);

    /// @notice Thrown when an address argument is zero
    error Releaser__InvalidAddress();

    /// @notice Thrown when `buybackBps` is greater than 10_000
    error Releaser__InvalidBps(uint16 buybackBps);

    /// @notice Thrown when the V4 fee or tick spacing does not identify a valid static pool
    error Releaser__InvalidPoolKey(uint24 poolFee, int24 tickSpacing);

    /// @notice Thrown when `universalRouter` does not use the configured V4 PoolManager
    error Releaser__PoolManagerMismatch(address expected, address actual);

    /// @notice Thrown when the per-transaction buyback cap is zero
    error Releaser__InvalidBuybackCap();

    /// @notice Thrown when `executeBuyback` is called with a zero `usdcAmount`
    error Releaser__InvalidAmount();

    /// @notice Thrown when `minSaabfiOut` is zero
    error Releaser__MinAmountOutRequired();

    /// @notice Thrown when `tokenJar.usdc()` is the zero address
    error Releaser__UsdcMismatch();

    /// @notice Thrown when the swap leaves this contract with zero SAABFI to burn
    error Releaser__ZeroBurn();

    /// @notice Thrown when buybacks are paused
    error Releaser__BuybackPaused();

    /// @notice Thrown when `usdcAmount` exceeds `pendingBuybackUsdc`
    /// @param requested Requested USDC
    /// @param pending Current pending USDC
    error Releaser__InsufficientPending(uint256 requested, uint256 pending);

    /// @notice Thrown when `usdcAmount` exceeds `maxBuyUsdcPerTx`
    /// @param requested Requested USDC
    /// @param maxPerTx Configured cap
    error Releaser__ExceedsTxCap(uint256 requested, uint256 maxPerTx);

    /// @notice Drains TokenJar and pays the company cut; credits the rest to pending buyback
    function collect() external;

    /// @notice Buys and burns SAABFI from pending buyback USDC
    /// @param usdcAmount USDC to spend; must be within pending and the per-transaction cap
    /// @param minSaabfiOut Minimum SAABFI accepted; the buyback keeper quotes this off-chain
    /// @param deadline Timestamp after which the Universal Router rejects the swap
    function executeBuyback(uint256 usdcAmount, uint256 minSaabfiOut, uint256 deadline) external;

    /// @notice Pauses `executeBuyback`
    function pauseBuyback() external;

    /// @notice Unpauses `executeBuyback`
    function unpauseBuyback() external;

    /// @notice Sets the fraction of each collect credited to pending buyback, in basis points
    /// @param newBuybackBps Value in `[0, 10_000]`
    function setBuybackBps(uint16 newBuybackBps) external;

    /// @notice Sets the maximum USDC spent in one `executeBuyback`
    /// @param newMaxBuyUsdcPerTx New per-transaction cap (6 decimals)
    function setMaxBuyUsdcPerTx(uint256 newMaxBuyUsdcPerTx) external;

    /// @notice TokenJar this policy drains
    function tokenJar() external view returns (ITokenJar);

    /// @notice USDC token, equal to `tokenJar.usdc()`
    function usdc() external view returns (IERC20);

    /// @notice SAABFI token burned after each buy
    function saabfi() external view returns (IERC20Burnable);

    /// @notice Treasury whose `safeWallet()` receives the company slice
    function treasury() external view returns (ITreasury);

    /// @notice Uniswap Universal Router used for hookless V4 swaps
    function universalRouter() external view returns (IUniversalRouter);

    /// @notice Uniswap V4 PoolManager used by `universalRouter`
    function poolManager() external view returns (IPoolManager);

    /// @notice Share of each collect credited to pending buyback, in basis points
    function buybackBps() external view returns (uint16);

    /// @notice Static Uniswap V4 LP fee for the USDC/SAABFI pool
    function poolFee() external view returns (uint24);

    /// @notice Tick spacing for the hookless USDC/SAABFI V4 pool
    function tickSpacing() external view returns (int24);

    /// @notice Maximum USDC per `executeBuyback` (6 decimals)
    function maxBuyUsdcPerTx() external view returns (uint256);

    /// @notice USDC collected for buyback and not yet spent (6 decimals)
    function pendingBuybackUsdc() external view returns (uint256);

    /// @notice True when `executeBuyback` is paused
    function buybackPaused() external view returns (bool);
}
