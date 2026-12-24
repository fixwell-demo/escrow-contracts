// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Script, console2} from "forge-std/Script.sol";
import {FixwellTestToken} from "../src/FixwellTestToken.sol";
import {JobEscrow} from "../src/JobEscrow.sol";

/// @title Deploys the test token and the escrow, then records what was mined
/// @notice TESTNET DEMO. Runs on the Sepolia testnet and on a local Anvil node only, and
/// reverts on every other chain, going by the chain id the node itself reports.
/// @dev Two entry points, run one after the other:
/// - `run()` with `--broadcast` sends the two deployments. It writes no file.
/// - `record()` (`--sig 'record()'`, with `--rpc-url` and without `--broadcast`) reads the
///   receipts Forge saved, checks them against the chain and writes
///   `deployments/<chainId>.json`.
///
/// `run()` reads from the environment; an empty value counts as unset, so a `NAME=` line left
/// blank in `.env` behaves like a missing one:
/// - `DEPLOYER_PRIVATE_KEY`: the key to broadcast with, as 0x-prefixed hex. Without it the
///   sender comes from the command line (`--sender` with `--unlocked`, or `--account`).
/// - `ESCROW_ADMIN`, `ESCROW_ARBITER`: who gets `DEFAULT_ADMIN_ROLE` and `ARBITER_ROLE`.
///   Each defaults to the broadcasting account.
contract Deploy is Script {
    uint256 internal constant SEPOLIA_CHAIN_ID = 11_155_111;
    uint256 internal constant ANVIL_CHAIN_ID = 31_337;

    /// @notice The chain is neither Sepolia nor a local Anvil node.
    error ChainNotAllowed(uint256 chainId);
    /// @notice Forge was told one chain id (`FOUNDRY_CHAIN_ID`, `--chain`) and the node it
    /// would send to reports another.
    error NodeIsAnotherChain(uint256 nodeChainId, uint256 chainId);
    /// @notice Forge saved no broadcast for this chain at `path`.
    error BroadcastNotFound(string path);
    /// @notice The broadcast file describes `inFile`, and the node is `chainId`.
    error BroadcastOfAnotherChain(uint256 inFile, uint256 chainId);
    /// @notice The broadcast does not hold exactly one creation of `contractName`.
    error CreationCount(string contractName, uint256 found);
    /// @notice The broadcast has no successful receipt for the creation of `contractName`.
    error CreationNotMined(string contractName, address expectedAt);
    /// @notice The chain has no code at the address the receipt names.
    error NoCode(string contractName, address account);
    /// @notice The escrow on the chain was built for another token.
    error TokenMismatch(address escrowToken, address deployedToken);
    /// @notice `account` was passed to the constructor for `role` and does not hold it.
    error RoleNotHeld(string role, address account);

    modifier onlyAllowedChain() {
        if (block.chainid != SEPOLIA_CHAIN_ID && block.chainid != ANVIL_CHAIN_ID) {
            revert ChainNotAllowed(block.chainid);
        }
        // `block.chainid` is what Forge was configured with, and `FOUNDRY_CHAIN_ID` (which
        // Forge also reads from `.env`) or `--chain` can set it to an allowed id while the
        // transactions go to the node behind `--rpc-url`. So with a node, the node is asked.
        // Without one (a test, or a run with no `--rpc-url`) there is nothing to send to.
        try vm.activeFork() returns (uint256) {
            uint256 nodeChainId = _toUint(vm.rpc("eth_chainId", "[]"));
            if (nodeChainId != block.chainid) revert NodeIsAnotherChain(nodeChainId, block.chainid);
        } catch {}
        _;
    }

    /// @notice Deploy both contracts with the configuration from the environment.
    /// @dev Writes nothing: the script executes before Forge sends the transactions, so
    /// anything written here would describe the simulation and not the chain. Run `record()`
    /// once the broadcast has finished.
    function run() external onlyAllowedChain returns (FixwellTestToken token, JobEscrow escrow) {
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

    /// @notice Write `deployments/<chainId>.json` from the receipts of the last broadcast.
    /// @dev Nothing here trusts the simulation. The addresses come from the receipts in
    /// Forge's broadcast file, and before anything is written the chain itself is asked
    /// whether both have code, whether the escrow holds this token, and whether the admin
    /// and the arbiter passed to the constructor hold their roles. Any failure reverts and
    /// leaves the record untouched.
    ///
    /// `blockNumber` is the block the token was created in, the first of the two, so it is
    /// the block to start reading the escrow's events from.
    function record() external onlyAllowedChain {
        string memory source = broadcastPath();
        if (!vm.isFile(source)) revert BroadcastNotFound(source);
        string memory json = vm.readFile(source);

        uint256 inFile = vm.parseJsonUint(json, ".chain");
        if (inFile != block.chainid) revert BroadcastOfAnotherChain(inFile, block.chainid);

        (, address token, uint256 tokenBlock) = _minedCreation(json, "FixwellTestToken");
        (string memory escrowTx, address escrow,) = _minedCreation(json, "JobEscrow");
        // The constructor arguments as Forge decoded them: token, admin, arbiter.
        address admin = vm.parseJsonAddress(json, string.concat(escrowTx, ".arguments[1]"));
        address arbiter = vm.parseJsonAddress(json, string.concat(escrowTx, ".arguments[2]"));
        address deployer = vm.parseJsonAddress(json, string.concat(escrowTx, ".transaction.from"));

        if (token.code.length == 0) revert NoCode("FixwellTestToken", token);
        if (escrow.code.length == 0) revert NoCode("JobEscrow", escrow);
        JobEscrow deployed = JobEscrow(escrow);
        if (address(deployed.token()) != token) revert TokenMismatch(address(deployed.token()), token);
        if (!deployed.hasRole(deployed.DEFAULT_ADMIN_ROLE(), admin)) revert RoleNotHeld("DEFAULT_ADMIN_ROLE", admin);
        if (!deployed.hasRole(deployed.ARBITER_ROLE(), arbiter)) revert RoleNotHeld("ARBITER_ROLE", arbiter);

        string memory obj = "deployment";
        vm.serializeUint(obj, "chainId", block.chainid);
        vm.serializeAddress(obj, "token", token);
        vm.serializeAddress(obj, "escrow", escrow);
        vm.serializeAddress(obj, "admin", admin);
        vm.serializeAddress(obj, "arbiter", arbiter);
        vm.serializeAddress(obj, "deployer", deployer);
        string memory out = vm.serializeUint(obj, "blockNumber", tokenBlock);

        string memory path = deploymentPath();
        vm.createDir(_deploymentsDir(), true);
        vm.writeJson(out, path);
        // `writeJson` ends the file without a newline.
        vm.writeLine(path, "");
        console2.log("recorded in", path);
    }

    /// @notice Where `record` writes the deployment on the current chain.
    function deploymentPath() public view returns (string memory) {
        return string.concat(_deploymentsDir(), "/", vm.toString(block.chainid), ".json");
    }

    /// @notice Where Forge saves the transactions and receipts of this script's last
    /// broadcast on the current chain.
    function broadcastPath() public view returns (string memory) {
        return string.concat(_broadcastDir(), "/Deploy.s.sol/", vm.toString(block.chainid), "/run-latest.json");
    }

    /// @dev Virtual, like `_broadcastDir`, so that a test can move both into a scratch
    /// directory and never touch a real record.
    function _deploymentsDir() internal view virtual returns (string memory) {
        return "deployments";
    }

    /// @dev Forge's `broadcast` directory (its default; foundry.toml does not change it).
    function _broadcastDir() internal view virtual returns (string memory) {
        return "broadcast";
    }

    /// @dev Finds the one creation of `contractName` in a broadcast file and its receipt.
    /// @return txKey The JSON path of the transaction, for reading its other fields.
    /// @return created The address the receipt names.
    /// @return minedIn The block of the receipt.
    function _minedCreation(string memory json, string memory contractName)
        private
        view
        returns (string memory txKey, address created, uint256 minedIn)
    {
        uint256 found;
        for (uint256 i = 0;; ++i) {
            string memory key = string.concat(".transactions[", vm.toString(i), "]");
            if (!vm.keyExistsJson(json, key)) break;
            if (!_equal(vm.parseJsonString(json, string.concat(key, ".transactionType")), "CREATE")) continue;
            if (!_equal(vm.parseJsonString(json, string.concat(key, ".contractName")), contractName)) continue;
            ++found;
            txKey = key;
        }
        if (found != 1) revert CreationCount(contractName, found);

        // The transaction carries the address Forge predicted, also when it was never sent.
        // Only a receipt shows that the contract was created there.
        address expected = vm.parseJsonAddress(json, string.concat(txKey, ".contractAddress"));
        for (uint256 i = 0;; ++i) {
            string memory key = string.concat(".receipts[", vm.toString(i), "]");
            if (!vm.keyExistsJson(json, key)) break;
            if (vm.parseJsonAddress(json, string.concat(key, ".contractAddress")) != expected) continue;
            if (vm.parseJsonUint(json, string.concat(key, ".status")) != 1) break;
            return (txKey, expected, vm.parseJsonUint(json, string.concat(key, ".blockNumber")));
        }
        revert CreationNotMined(contractName, expected);
    }

    function _envAddressOr(string memory name, address fallback_) private view returns (address) {
        // `envAddress` and not `parseAddress` on the string: when the value is not an address,
        // `envAddress` names the variable in its error and `parseAddress` prints the value,
        // which would show a key pasted on the wrong line.
        return bytes(vm.envOr(name, string(""))).length == 0 ? fallback_ : vm.envAddress(name);
    }

    /// @dev A JSON-RPC quantity as `vm.rpc` returns it: big-endian bytes without padding.
    function _toUint(bytes memory quantity) private pure returns (uint256 value) {
        for (uint256 i = 0; i < quantity.length; ++i) {
            value = (value << 8) | uint8(quantity[i]);
        }
    }

    function _equal(string memory a, string memory b) private pure returns (bool) {
        return keccak256(bytes(a)) == keccak256(bytes(b));
    }
}
