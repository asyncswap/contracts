// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity 0.8.26;

import {TokenTransfers} from "./libraries/TokenTransfers.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {Currency} from "v4-core/types/Currency.sol";

interface IFeeOwner {
    function owner() external view returns (address);
}

/// @notice Holds and redeems protocol fee claims, never maker escrow.
contract FeeVault {
    IPoolManager public immutable poolManager;
    IFeeOwner public immutable hook;

    error Unauthorized();
    error ZeroAddress();

    event FeesCollected(Currency indexed currency, address indexed recipient, uint256 amount);

    constructor(IPoolManager manager) {
        poolManager = manager;
        hook = IFeeOwner(msg.sender);
    }

    /// @notice The current protocol owner may redeem all fees of one currency.
    /// @dev Fees belong to whoever owns the hook when they are collected, not to the owner when they accrued: an
    ///      outgoing owner must collect every fee-bearing currency (see `collectMany`) before the successor calls
    ///      `acceptOwnership`, or the successor can collect them.
    function collect(Currency currency, address recipient) external {
        if (msg.sender != hook.owner()) revert Unauthorized();
        if (recipient == address(0)) revert ZeroAddress();
        poolManager.unlock(abi.encode(currency, recipient));
    }

    /// @notice The current protocol owner may redeem all fees of several currencies in one call, for example to drain
    ///         the vault before an ownership handoff. Fees accrue in native ETH (MEV tax), the numeraire (priority bids
    ///         and protocol fees) and both currencies of every pool that has traded; the vault keeps no list of them,
    ///         so the caller supplies it. A currency with no fees is skipped with a zero `FeesCollected`.
    function collectMany(Currency[] calldata currencies, address recipient) external {
        if (msg.sender != hook.owner()) revert Unauthorized();
        if (recipient == address(0)) revert ZeroAddress();
        for (uint256 i; i < currencies.length; ++i) {
            poolManager.unlock(abi.encode(currencies[i], recipient));
        }
    }

    /// @dev PoolManager only calls this vault back during its own collection unlock.
    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(poolManager)) revert Unauthorized();
        (Currency currency, address recipient) = abi.decode(data, (Currency, address));
        uint256 id = currency.toId();
        uint256 amount = poolManager.balanceOf(address(this), id);
        if (amount != 0) {
            poolManager.burn(address(this), id, amount);
            TokenTransfers.take(poolManager, currency, recipient, amount);
        }
        emit FeesCollected(currency, recipient, amount);
        return "";
    }
}
