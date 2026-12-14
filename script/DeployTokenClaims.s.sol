// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script} from "forge-std/Script.sol";
import {TokenClaims} from "src/TokenClaims.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";

/// @notice Deploy TokenClaims for the PoolManager in the chain's deployment registry.
contract DeployTokenClaims is Script {
    function run() external returns (TokenClaims claims) {
        string memory id = vm.toString(block.chainid);
        string memory registry = vm.readFile(string.concat("deployments/", id, "/", id, ".json"));
        IPoolManager manager = IPoolManager(vm.parseJsonAddress(registry, ".contracts.PoolManager.address"));
        require(address(manager).code.length != 0, "Missing PoolManager");
        vm.startBroadcast();
        claims = new TokenClaims(manager);
        vm.stopBroadcast();
    }
}
