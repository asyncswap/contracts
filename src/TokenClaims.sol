// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {CurrencySettler} from "./libraries/CurrencySettler.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {Currency} from "v4-core/types/Currency.sol";

/// @notice Deposits the caller's tokens or ETH as PoolManager currency claims, and redeems the caller's claims.
/// @dev Approve this contract for the ERC-20 before depositing, and for the currency claim ID on PoolManager before
/// redeeming. Claim ownership and allowances are enforced by PoolManager. This contract keeps no balance, and no hook
/// escrow is accessible.
contract TokenClaims {
    using CurrencySettler for Currency;

    IPoolManager public immutable poolManager;
    bool private _entered;

    error OnlyPoolManager();
    error InvalidDeposit();
    error InvalidRedemption();
    error ReentrantCall();
    event ClaimsDeposited(address indexed payer, address indexed recipient, Currency indexed currency, uint256 amount);
    event ClaimsRedeemed(address indexed owner, address indexed recipient, Currency indexed currency, uint256 amount);

    modifier nonReentrant() {
        if (_entered) revert ReentrantCall();
        _entered = true;
        _;
        _entered = false;
    }

    constructor(IPoolManager manager) {
        poolManager = manager;
    }

    /// @notice Credit `recipient` with `amount` claims of `currency`, paid by the caller.
    /// @dev Native ETH (address zero) needs `msg.value == amount`; an ERC-20 deposit needs `msg.value == 0`.
    function deposit(Currency currency, address recipient, uint256 amount) external payable nonReentrant {
        if (recipient == address(0) || amount == 0) revert InvalidDeposit();
        if (msg.value != (currency.isAddressZero() ? amount : 0)) revert InvalidDeposit();
        poolManager.unlock(abi.encode(true, msg.sender, currency, recipient, amount));
    }

    /// @notice Burn `amount` of the caller's `currency` claims and pay the currency to `recipient`.
    function redeem(Currency currency, address recipient, uint256 amount) external nonReentrant {
        if (recipient == address(0) || amount == 0) revert InvalidRedemption();
        poolManager.unlock(abi.encode(false, msg.sender, currency, recipient, amount));
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != address(poolManager)) revert OnlyPoolManager();
        (bool isDeposit, address owner, Currency currency, address recipient, uint256 amount) =
            abi.decode(data, (bool, address, Currency, address, uint256));
        // A deposit pays in and mints claims; a redemption burns claims and pays out. PoolManager credits only what it
        // received, so a short transfer leaves the mint unpaid and reverts. A failed payout restores the claims.
        currency.settle(poolManager, owner, amount, !isDeposit);
        currency.take(poolManager, recipient, amount, isDeposit);
        if (isDeposit) emit ClaimsDeposited(owner, recipient, currency, amount);
        else emit ClaimsRedeemed(owner, recipient, currency, amount);
        return "";
    }
}
