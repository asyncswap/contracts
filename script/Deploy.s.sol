// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script, console} from "forge-std/Script.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";
import {AsyncSwap} from "src/AsyncSwap.sol";

/// @notice Deploys AsyncSwap at an address whose low bits carry its hook permissions.
///         POOL_MANAGER and FEE_RECIPIENT are required: both are fixed forever.
contract Deploy is Script {
    function run() external returns (AsyncSwap swap) {
        address manager = vm.envAddress("POOL_MANAGER");
        address feeRecipient = vm.envAddress("FEE_RECIPIENT");
        require(manager.code.length != 0, "no PoolManager here");
        require(feeRecipient.code.length != 0, "fee recipient should be the Safe, deployed on this chain");

        bytes memory initCode = abi.encodePacked(type(AsyncSwap).creationCode, abi.encode(manager, feeRecipient));
        bytes32 hash = keccak256(initCode);
        uint160 flags = Hooks.BEFORE_SWAP_FLAG | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG;
        uint256 salt;
        address at;
        do {
            at = vm.computeCreate2Address(bytes32(++salt), hash, CREATE2_FACTORY);
        } while (uint160(at) & Hooks.ALL_HOOK_MASK != flags || at.code.length != 0);

        vm.broadcast();
        (bool ok,) = CREATE2_FACTORY.call(abi.encodePacked(bytes32(salt), initCode));
        require(ok && at.code.length != 0, "deployment failed");
        swap = AsyncSwap(at);
        require(address(swap.poolManager()) == manager && swap.feeRecipient() == feeRecipient, "wrong settings");
        console.log("AsyncSwap", at);
    }
}
