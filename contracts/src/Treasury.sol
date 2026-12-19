// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.35;

import {AccessManaged} from "@openzeppelin/contracts/access/manager/AccessManaged.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {ILendingPool} from "../interfaces/ILendingPool.sol";
import {ITreasury} from "../interfaces/ITreasury.sol";
import {Constants} from "../libraries/Constants.sol";

import {ProtocolOwned} from "./base/ProtocolOwned.sol";

interface ILendingPoolProvider {
    function lendingPool() external view returns (address);
}

/**
 * @title Treasury
 * @author 0xjoma.base.eth
 * @notice Records default losses, holds seized collateral, and routes recoverable assets.
 * @custom:security-contact security@saabfi.com
 */
contract Treasury is ITreasury, AccessManaged, ReentrancyGuardTransient, ProtocolOwned {
    using SafeERC20 for IERC20;

    uint256 private constant RECENT_LOANS_BUFFER_SIZE = 10;

    /// @notice cbBTC token accepted as collateral
    IERC20 public immutable cbBtc;

    /// @notice USDC used to replenish pool deficits and recover residual Treasury balances
    IERC20 public immutable usdc;

    /// @notice Safe wallet that receives commitments, seized collateral, and residual recoveries
    address public safeWallet;

    /// @notice Total cbBTC collateral seized from defaults
    uint256 public totalDefaultedCollateralAccrued;

    /// @notice Count of defaults recorded
    uint256 public defaultedLoansCountRecorded;

    /// @notice Lifetime USDC bad debt accrued from defaults; never decreases
    uint256 public totalDefaultDebtAccrued;

    /// @notice Current USDC the company still owes the pool to make it whole
    uint256 public outstandingDefaultDeficit;

    /// @notice Lifetime USDC restored to the pool via replenishments
    uint256 public totalDefaultDeficitRepaid;

    /// @notice Per-loan USDC debt recorded at default
    mapping(uint256 loanId => uint256 amount) public defaultDebtByLoan;

    uint256[RECENT_LOANS_BUFFER_SIZE] private recentDefaultedLoans;

    mapping(uint256 loanId => bool recorded) private defaultRecorded;

    /// @dev Pointer for ring buffer writes
    uint256 private recentDefaultPtr;

    /// @notice Pending Safe wallet rotation target; address(0) when no rotation is scheduled
    address public pendingSafeWallet;

    /// @notice Earliest timestamp at which a pending rotation may be finalized; zero when no rotation is scheduled
    uint40 private _safeWalletUnlockTime;

    /// @dev Reverts if any of `_protocol`, `_usdc`, `_cbBtc`, or `_safeWallet` is zero.
    constructor(address _protocol, address _usdc, address _cbBtc, address _safeWallet, address _initialAuthority)
        ProtocolOwned(_protocolOrRevert(_protocol))
        AccessManaged(_initialAuthority)
    {
        if (_usdc == address(0) || _cbBtc == address(0) || _safeWallet == address(0)) {
            revert Treasury__InvalidAddress();
        }

        usdc = IERC20(_usdc);
        cbBtc = IERC20(_cbBtc);
        safeWallet = _safeWallet;
    }

    /// @inheritdoc ITreasury
    function recordDefaultedCollateral(
        uint256 loanId,
        address borrower,
        uint256 collateralAmount,
        uint256 remainingBalance,
        uint256 cbBtcPriceAtDefault
    ) external override nonReentrant onlyProtocol {
        if (borrower == address(0)) revert Treasury__InvalidAddress();
        if (collateralAmount == 0) revert Treasury__InvalidAmount();
        if (remainingBalance == 0) revert Treasury__InvalidAmount();

        if (defaultRecorded[loanId]) revert Treasury__DefaultRecordExists(loanId);
        defaultRecorded[loanId] = true;

        totalDefaultedCollateralAccrued += collateralAmount;
        defaultedLoansCountRecorded += 1;

        defaultDebtByLoan[loanId] = remainingBalance;
        totalDefaultDebtAccrued += remainingBalance;
        outstandingDefaultDeficit += remainingBalance;

        recentDefaultedLoans[recentDefaultPtr] = loanId;
        unchecked {
            recentDefaultPtr = (recentDefaultPtr + 1) % recentDefaultedLoans.length;
        }

        emit DefaultedCollateralReceived(loanId, borrower, collateralAmount, remainingBalance, cbBtcPriceAtDefault);
    }

    /// @inheritdoc ITreasury
    function replenishDefaultDeficit(uint256 amount) external override nonReentrant restricted {
        if (amount == 0) revert Treasury__InvalidAmount();
        if (amount > outstandingDefaultDeficit) {
            revert Treasury__OverReplenishment(amount, outstandingDefaultDeficit);
        }

        usdc.safeTransferFrom(msg.sender, address(this), amount);
        _creditPrincipalToLendingPool(amount);

        outstandingDefaultDeficit -= amount;
        totalDefaultDeficitRepaid += amount;

        emit DefaultDeficitReplenished(msg.sender, amount, outstandingDefaultDeficit);
    }

    /// @inheritdoc ITreasury
    function forwardCollateralToSafe(uint256 amount) external override nonReentrant onlyProtocol {
        if (amount == 0) revert Treasury__InvalidAmount();

        cbBtc.safeTransfer(safeWallet, amount);

        emit CollateralForwardedToSafe(safeWallet, amount);
    }

    /// @inheritdoc ITreasury
    /// @dev Reverts on zero balance.
    // Slither incorrect-equality: zero-balance revert guard; tested.
    // slither-disable-next-line incorrect-equality
    function sweepFeesToSafe() external override nonReentrant restricted {
        uint256 balance = usdc.balanceOf(address(this));
        if (balance == 0) revert Treasury__InvalidAmount();

        usdc.safeTransfer(safeWallet, balance);
        emit FeesSweptToSafe(safeWallet, balance);
    }

    /// @inheritdoc ITreasury
    /// @dev Reverts on zero balance.
    // Slither incorrect-equality: zero-balance revert guard; tested.
    // slither-disable-next-line incorrect-equality
    function sweepCollateralToSafe() external override nonReentrant restricted {
        uint256 balance = cbBtc.balanceOf(address(this));
        if (balance == 0) revert Treasury__InvalidAmount();

        cbBtc.safeTransfer(safeWallet, balance);
        emit CollateralSweptToSafe(safeWallet, balance);
    }

    /// @inheritdoc ITreasury
    function scheduleSafeWalletUpdate(address newSafeWallet) external override restricted {
        if (newSafeWallet == address(0) || newSafeWallet == address(this) || newSafeWallet == safeWallet) {
            revert Treasury__InvalidAddress();
        }
        if (pendingSafeWallet != address(0)) {
            revert Treasury__SafeWalletUpdatePending(pendingSafeWallet);
        }

        uint40 unlockTime = SafeCast.toUint40(block.timestamp + Constants.SAFE_WALLET_TIMELOCK);
        pendingSafeWallet = newSafeWallet;
        _safeWalletUnlockTime = unlockTime;

        emit SafeWalletUpdateScheduled(newSafeWallet, unlockTime);
    }

    /// @inheritdoc ITreasury
    // Slither timestamp: 7d unlock + 14d grace window; multi-day tolerance vs. seconds-of-block manipulation.
    // slither-disable-next-line timestamp
    function executeSafeWalletUpdate() external override {
        address pending = pendingSafeWallet;
        if (pending == address(0)) revert Treasury__NoPendingSafeWalletUpdate();

        uint256 readyAt = _safeWalletUnlockTime;
        if (block.timestamp < readyAt) {
            revert Treasury__SafeWalletUpdateNotReady(readyAt);
        }
        uint256 expiredAt = readyAt + Constants.SAFE_WALLET_GRACE_PERIOD;
        if (block.timestamp > expiredAt) {
            revert Treasury__SafeWalletUpdateExpired(expiredAt);
        }

        address oldWallet = safeWallet;
        safeWallet = pending;
        delete pendingSafeWallet;
        delete _safeWalletUnlockTime;

        emit SafeWalletUpdated(oldWallet, pending);
    }

    /// @inheritdoc ITreasury
    function cancelSafeWalletUpdate() external override restricted {
        address pending = pendingSafeWallet;
        if (pending == address(0)) revert Treasury__NoPendingSafeWalletUpdate();

        delete pendingSafeWallet;
        delete _safeWalletUnlockTime;

        emit SafeWalletUpdateCancelled(pending);
    }

    /// @inheritdoc ITreasury
    function safeWalletUnlockTime() external view override returns (uint256) {
        return _safeWalletUnlockTime;
    }

    /// @inheritdoc ITreasury
    function getRecentDefaults() external view override returns (uint256[RECENT_LOANS_BUFFER_SIZE] memory recent) {
        recent = recentDefaultedLoans;
    }

    function _revertUnauthorized(address caller) internal pure override {
        revert Treasury__Unauthorized(caller);
    }

    function _creditPrincipalToLendingPool(uint256 amount) private {
        address pool = ILendingPoolProvider(protocol).lendingPool();
        usdc.forceApprove(pool, amount);
        ILendingPool(pool).creditPrincipal(amount);
        usdc.forceApprove(pool, 0);
    }

    function _protocolOrRevert(address protocolAddress) private pure returns (address) {
        if (protocolAddress == address(0)) {
            revert Treasury__InvalidAddress();
        }
        return protocolAddress;
    }
}
