// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Script, console2} from "forge-std/Script.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {FixwellTestToken} from "../src/FixwellTestToken.sol";
import {JobEscrow} from "../src/JobEscrow.sol";

/// @title Deploys the test token and the escrow
/// @notice TESTNET DEMO. For a local node and public test networks only, never mainnet.
/// @dev Read from the environment; an empty value counts as unset, so a `NAME=` line left
/// blank in `.env` behaves like a missing one:
/// - `DEPLOYER_PRIVATE_KEY`: the key to broadcast with, as 0x-prefixed hex. Without it the
///   sender comes from the command line (`--sender` with `--unlocked`, or `--account`).
/// - `ESCROW_ADMIN`, `ESCROW_ARBITER`: who gets `DEFAULT_ADMIN_ROLE` and `ARBITER_ROLE`.
///   Each defaults to the broadcasting account.
contract Deploy is Script {
    /// @notice Deploy both contracts with the configuration from the environment and record
    /// the result in `deployments/<chainId>.json`.
    function run() external returns (FixwellTestToken token, JobEscrow escrow) {
        if (bytes(vm.envOr("DEPLOYER_PRIVATE_KEY", string(""))).length == 0) {
            vm.startBroadcast();
        } else {
            // `envUint` and not `parseUint` on the string read above: when a value does not
            // parse, `envUint` names the variable in its error and `parseUint` prints the value.
            vm.startBroadcast(vm.envUint("DEPLOYER_PRIVATE_KEY"));
        }
        (, address deployer,) = vm.readCallers();
        address admin = _envAddressOr("ESCROW_ADMIN", deployer);
        address arbiter = _envAddressOr("ESCROW_ARBITER", deployer);

        (token, escrow) = deploy(admin, arbiter);
        vm.stopBroadcast();

        console2.log("chain id:", block.chainid);
        console2.log("token:   ", address(token));
        console2.log("escrow:  ", address(escrow));
        console2.log("admin:   ", admin);
        console2.log("arbiter: ", arbiter);
        console2.log("deployer:", deployer);

        // A run without `--broadcast` deploys nothing, so it must not replace the record of
        // a real deployment with addresses that only exist in the simulation.
        if (vm.isContext(VmSafe.ForgeContext.ScriptDryRun)) {
            console2.log("dry run: nothing recorded");
            return (token, escrow);
        }
        _record(token, escrow, admin, arbiter, deployer);
    }

    /// @notice The deployment itself, without environment or broadcast, so that a test can
    /// call it. The caller, or the account being broadcast for, creates both contracts and
    /// keeps no role unless it is passed as `admin` or `arbiter`.
    /// @param admin Receives `DEFAULT_ADMIN_ROLE` on the escrow.
    /// @param arbiter Receives `ARBITER_ROLE` on the escrow.
    function deploy(address admin, address arbiter) public returns (FixwellTestToken token, JobEscrow escrow) {
        token = new FixwellTestToken();
        escrow = new JobEscrow(token, admin, arbiter);
    }

    /// @notice Where `run` records a deployment on the current chain.
    function deploymentPath() public view returns (string memory) {
        return string.concat("deployments/", vm.toString(block.chainid), ".json");
    }

    /// @dev `blockNumber` is the chain's head when the script ran. The transactions are mined
    /// after it, so it is a safe block to start reading the escrow's events from.
    ///
    /// The file is written while the script executes, which is before Forge sends the
    /// transactions: if the broadcast then fails, it names contracts that were never created.
    function _record(FixwellTestToken token, JobEscrow escrow, address admin, address arbiter, address deployer)
        private
    {
        string memory obj = "deployment";
        vm.serializeUint(obj, "chainId", block.chainid);
        vm.serializeAddress(obj, "token", address(token));
        vm.serializeAddress(obj, "escrow", address(escrow));
        vm.serializeAddress(obj, "admin", admin);
        vm.serializeAddress(obj, "arbiter", arbiter);
        vm.serializeAddress(obj, "deployer", deployer);
        string memory json = vm.serializeUint(obj, "blockNumber", block.number);

        string memory path = deploymentPath();
        vm.createDir("deployments", true);
        vm.writeJson(json, path);
        // `writeJson` ends the file without a newline.
        vm.writeLine(path, "");
        console2.log("recorded in", path);
    }

    function _envAddressOr(string memory name, address fallback_) private view returns (address) {
        string memory value = vm.envOr(name, string(""));
        return bytes(value).length == 0 ? fallback_ : vm.parseAddress(value);
    }
}
