// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

import {AccessManaged} from "@openzeppelin/contracts/access/manager/AccessManaged.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {IUniversalRouter} from "@uniswap/universal-router/contracts/interfaces/IUniversalRouter.sol";
import {Commands} from "@uniswap/universal-router/contracts/libraries/Commands.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {SafeCast} from "@uniswap/v4-core/src/libraries/SafeCast.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {IImmutableState} from "@uniswap/v4-periphery/src/interfaces/IImmutableState.sol";
import {IV4Router} from "@uniswap/v4-periphery/src/interfaces/IV4Router.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";

import {IERC20Burnable} from "../interfaces/IERC20Burnable.sol";
import {IReleaser} from "../interfaces/IReleaser.sol";
import {ITokenJar} from "../interfaces/ITokenJar.sol";
import {ITreasury} from "../interfaces/ITreasury.sol";
import {Constants} from "../libraries/Constants.sol";

/**
 * @title Releaser
 * @author 0xjoma.base.eth
 * @notice TokenJar policy: collect pays the Safe; buyback-keeper swaps burn SAABFI from pending USDC.
 * @custom:security-contact security@saabfi.com
 */
contract Releaser is IReleaser, AccessManaged, ReentrancyGuardTransient {
    using SafeERC20 for IERC20;
    using LPFeeLibrary for uint24;
    using SafeCast for uint256;

    /// @inheritdoc IReleaser
    ITokenJar public immutable tokenJar;

    /// @inheritdoc IReleaser
    IERC20 public immutable usdc;

    /// @inheritdoc IReleaser
    IERC20Burnable public immutable saabfi;

    /// @inheritdoc IReleaser
    ITreasury public immutable treasury;

    /// @inheritdoc IReleaser
    IUniversalRouter public immutable universalRouter;

    /// @inheritdoc IReleaser
    IPoolManager public immutable poolManager;

    /// @inheritdoc IReleaser
    uint24 public immutable poolFee;

    /// @inheritdoc IReleaser
    int24 public immutable tickSpacing;

    /// @inheritdoc IReleaser
    uint16 public buybackBps;

    /// @inheritdoc IReleaser
    uint256 public maxBuyUsdcPerTx;

    /// @inheritdoc IReleaser
    uint256 public pendingBuybackUsdc;

    /// @inheritdoc IReleaser
    bool public buybackPaused;

    /// @dev Reverts on invalid dependencies, pool identity, `buybackBps`, or cap.
    constructor(Config memory cfg) AccessManaged(cfg.initialAuthority) {
        if (
            cfg.tokenJar == address(0) || cfg.saabfi == address(0) || cfg.treasury == address(0)
                || cfg.universalRouter == address(0) || cfg.poolManager == address(0)
                || cfg.initialAuthority == address(0) || cfg.universalRouter.code.length == 0
                || cfg.poolManager.code.length == 0
        ) {
            revert Releaser__InvalidAddress();
        }

        // Constructor getter uses STATICCALL; runtime code does not exist until construction completes.
        // aderyn-fp-next-line(reentrancy-state-change)
        IERC20 jarUsdc = ITokenJar(cfg.tokenJar).usdc();
        if (address(jarUsdc) == address(0)) {
            revert Releaser__UsdcMismatch();
        }
        _requireValidBps(cfg.buybackBps);
        _requireValidPoolKey(cfg.poolFee, cfg.tickSpacing);
        _requireValidBuybackCap(cfg.maxBuyUsdcPerTx);

        // Constructor getter uses STATICCALL and the returned manager is equality-checked.
        // aderyn-fp-next-line(reentrancy-state-change)
        IPoolManager routerPoolManager = IImmutableState(cfg.universalRouter).poolManager();
        if (address(routerPoolManager) != cfg.poolManager) {
            revert Releaser__PoolManagerMismatch(cfg.poolManager, address(routerPoolManager));
        }

        tokenJar = ITokenJar(cfg.tokenJar);
        usdc = jarUsdc;
        saabfi = IERC20Burnable(cfg.saabfi);
        treasury = ITreasury(cfg.treasury);
        universalRouter = IUniversalRouter(cfg.universalRouter);
        poolManager = routerPoolManager;
        buybackBps = cfg.buybackBps;
        poolFee = cfg.poolFee;
        tickSpacing = cfg.tickSpacing;
        maxBuyUsdcPerTx = cfg.maxBuyUsdcPerTx;

        emit BuybackBpsUpdated(0, cfg.buybackBps);
        emit MaxBuyUsdcPerTxUpdated(0, cfg.maxBuyUsdcPerTx);
    }

    /// @inheritdoc IReleaser
    function collect() external override nonReentrant {
        // View STATICCALL inside the nonReentrant collection flow.
        // aderyn-fp-next-line(reentrancy-state-change)
        uint256 balBefore = usdc.balanceOf(address(this));
        // TokenJar and Releaser both reject reentrant release/collection calls.
        // aderyn-fp-next-line(reentrancy-state-change)
        tokenJar.release();
        // View STATICCALL inside the nonReentrant collection flow.
        // aderyn-fp-next-line(reentrancy-state-change)
        uint256 received = usdc.balanceOf(address(this)) - balBefore;

        uint256 pendingAdded = (received * buybackBps) / Constants.BASIS_POINTS;
        uint256 companyUsdc = received - pendingAdded;

        // View STATICCALL inside the nonReentrant collection flow.
        // aderyn-fp-next-line(reentrancy-state-change)
        address companyRecipient = treasury.safeWallet();
        if (companyUsdc > 0) {
            if (companyRecipient == address(0)) {
                revert Releaser__InvalidAddress();
            }
            usdc.safeTransfer(companyRecipient, companyUsdc);
        }

        pendingBuybackUsdc += pendingAdded;

        emit Collected(companyRecipient, companyUsdc, pendingAdded, pendingBuybackUsdc);
    }

    /// @inheritdoc IReleaser
    function executeBuyback(uint256 usdcAmount, uint256 minSaabfiOut, uint256 deadline)
        external
        override
        nonReentrant
        restricted
    {
        _requireBuybackReady(usdcAmount, minSaabfiOut);

        pendingBuybackUsdc -= usdcAmount;
        uint256 burned = _swapAndBurn(usdcAmount, minSaabfiOut, deadline);

        emit BuybackExecuted(usdcAmount, burned, minSaabfiOut);
    }

    /// @inheritdoc IReleaser
    function pauseBuyback() external override restricted {
        buybackPaused = true;
        emit BuybackPaused();
    }

    /// @inheritdoc IReleaser
    function unpauseBuyback() external override restricted {
        buybackPaused = false;
        emit BuybackUnpaused();
    }

    /// @inheritdoc IReleaser
    function setBuybackBps(uint16 newBuybackBps) external override restricted {
        _requireValidBps(newBuybackBps);
        uint16 previous = buybackBps;
        buybackBps = newBuybackBps;
        emit BuybackBpsUpdated(previous, newBuybackBps);
    }

    /// @inheritdoc IReleaser
    function setMaxBuyUsdcPerTx(uint256 newMaxBuyUsdcPerTx) external override restricted {
        _requireValidBuybackCap(newMaxBuyUsdcPerTx);
        uint256 previous = maxBuyUsdcPerTx;
        maxBuyUsdcPerTx = newMaxBuyUsdcPerTx;
        emit MaxBuyUsdcPerTxUpdated(previous, newMaxBuyUsdcPerTx);
    }

    function _swapAndBurn(uint256 buyUsdc, uint256 minSaabfiOut, uint256 deadline) private returns (uint256 burned) {
        Currency inputCurrency = Currency.wrap(address(usdc));
        Currency outputCurrency = Currency.wrap(address(saabfi));
        bool zeroForOne = inputCurrency < outputCurrency;
        PoolKey memory key = PoolKey({
            currency0: zeroForOne ? inputCurrency : outputCurrency,
            currency1: zeroForOne ? outputCurrency : inputCurrency,
            fee: poolFee,
            tickSpacing: tickSpacing,
            hooks: IHooks(address(0))
        });

        bytes memory actions =
            abi.encodePacked(uint8(Actions.SWAP_EXACT_IN_SINGLE), uint8(Actions.SETTLE), uint8(Actions.TAKE_ALL));
        bytes[] memory params = new bytes[](3);
        params[0] = abi.encode(
            IV4Router.ExactInputSingleParams({
                poolKey: key,
                zeroForOne: zeroForOne,
                amountIn: buyUsdc.toUint128(),
                amountOutMinimum: minSaabfiOut.toUint128(),
                minHopPriceX36: 0,
                hookData: bytes("")
            })
        );
        params[1] = abi.encode(inputCurrency, buyUsdc, false);
        params[2] = abi.encode(outputCurrency, minSaabfiOut);

        bytes[] memory inputs = new bytes[](1);
        inputs[0] = abi.encode(actions, params);

        usdc.safeTransfer(address(universalRouter), buyUsdc);
        universalRouter.execute(abi.encodePacked(uint8(Commands.V4_SWAP)), inputs, deadline);

        burned = saabfi.balanceOf(address(this));
        if (burned == 0) {
            revert Releaser__ZeroBurn();
        }
        saabfi.burn(burned);
    }

    function _requireBuybackReady(uint256 usdcAmount, uint256 minSaabfiOut) private view {
        if (buybackPaused) revert Releaser__BuybackPaused();
        if (usdcAmount == 0) revert Releaser__InvalidAmount();
        if (minSaabfiOut == 0) revert Releaser__MinAmountOutRequired();
        if (usdcAmount > pendingBuybackUsdc) {
            revert Releaser__InsufficientPending(usdcAmount, pendingBuybackUsdc);
        }
        if (usdcAmount > maxBuyUsdcPerTx) {
            revert Releaser__ExceedsTxCap(usdcAmount, maxBuyUsdcPerTx);
        }
    }

    function _requireValidBps(uint16 bps) private pure {
        if (bps > Constants.BASIS_POINTS) {
            revert Releaser__InvalidBps(bps);
        }
    }

    function _requireValidPoolKey(uint24 fee, int24 spacing) private pure {
        if (
            !fee.isValid() || fee.isDynamicFee() || spacing < TickMath.MIN_TICK_SPACING
                || spacing > TickMath.MAX_TICK_SPACING
        ) {
            revert Releaser__InvalidPoolKey(fee, spacing);
        }
    }

    function _requireValidBuybackCap(uint256 maxPerTx) private pure {
        if (maxPerTx == 0) {
            revert Releaser__InvalidBuybackCap();
        }
    }
}
