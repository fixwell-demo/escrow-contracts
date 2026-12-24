// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {Deploy} from "../script/Deploy.s.sol";
import {FixwellTestToken} from "../src/FixwellTestToken.sol";
import {JobEscrow} from "../src/JobEscrow.sol";

/// @dev The script with both of its directories moved into a scratch directory. `record`
/// runs on the two real chain ids only, so without this a test would read a real broadcast
/// and overwrite a real record.
contract DeployHarness is Deploy {
    string internal dir;

    constructor(string memory dir_) {
        dir = dir_;
    }

    function _deploymentsDir() internal view override returns (string memory) {
        return string.concat(dir, "/deployments");
    }

    function _broadcastDir() internal view override returns (string memory) {
        return string.concat(dir, "/broadcast");
    }
}

contract DeployTest is Test {
    uint256 internal constant SEPOLIA_CHAIN_ID = 11_155_111;
    uint256 internal constant ANVIL_CHAIN_ID = 31_337;
    uint256 internal constant MAINNET_CHAIN_ID = 1;

    /// @dev The one place these tests write to (see `fs_permissions` in foundry.toml).
    string internal constant SCRATCH = "cache/deploy-test/";

    /// @dev What a test puts in a broadcast file. The defaults describe a finished broadcast
    /// of the two contracts in `token` and `escrow`. `name` is the test's scratch directory.
    struct Broadcast {
        string name;
        uint256 chain;
        address token;
        address escrow;
        address admin;
        address arbiter;
        address deployer;
        uint256 tokenBlock;
        bool tokenReceipt;
        bool escrowReceipt;
        bool escrowSucceeded;
        bool escrowTransaction;
    }

    Deploy internal script;

    address internal admin = makeAddr("admin");
    address internal arbiter = makeAddr("arbiter");

    function setUp() public {
        script = new Deploy();
    }

    // ------------------------------------------------------------------ deploy

    function test_Deploy_EscrowUsesTheDeployedToken() public {
        (FixwellTestToken token, JobEscrow escrow) = script.deploy(admin, arbiter);

        assertEq(address(escrow.token()), address(token));
        assertEq(escrow.escrowCount(), 0);
    }

    function test_Deploy_TokenIsTheTestDollar() public {
        (FixwellTestToken token,) = script.deploy(admin, arbiter);

        assertEq(token.name(), "Fixwell Test Dollar");
        assertEq(token.symbol(), "fUSD");
        assertEq(token.decimals(), 6);
        assertEq(token.totalSupply(), 0);
    }

    function test_Deploy_GrantsAdminAndArbiterOneRoleEach() public {
        (, JobEscrow escrow) = script.deploy(admin, arbiter);

        assertTrue(escrow.hasRole(escrow.DEFAULT_ADMIN_ROLE(), admin));
        assertFalse(escrow.hasRole(escrow.ARBITER_ROLE(), admin));

        assertTrue(escrow.hasRole(escrow.ARBITER_ROLE(), arbiter));
        assertFalse(escrow.hasRole(escrow.DEFAULT_ADMIN_ROLE(), arbiter));
    }

    function test_Deploy_LeavesTheDeployerWithoutARole() public {
        (, JobEscrow escrow) = script.deploy(admin, arbiter);

        // Called directly, the script contract is the account that creates both contracts.
        assertFalse(escrow.hasRole(escrow.DEFAULT_ADMIN_ROLE(), address(script)));
        assertFalse(escrow.hasRole(escrow.ARBITER_ROLE(), address(script)));
    }

    function test_Deploy_OneAccountCanHoldBothRoles() public {
        (, JobEscrow escrow) = script.deploy(admin, admin);

        assertTrue(escrow.hasRole(escrow.DEFAULT_ADMIN_ROLE(), admin));
        assertTrue(escrow.hasRole(escrow.ARBITER_ROLE(), admin));
    }

    function test_Deploy_RevertsOnZeroAdmin() public {
        vm.expectRevert(JobEscrow.ZeroAddress.selector);
        script.deploy(address(0), arbiter);
    }

    function test_Deploy_RevertsOnZeroArbiter() public {
        vm.expectRevert(JobEscrow.ZeroAddress.selector);
        script.deploy(admin, address(0));
    }

    // --------------------------------------------------------------------- run

    function test_DeploymentPath_IsNamedAfterTheChainId() public {
        vm.chainId(SEPOLIA_CHAIN_ID);

        assertEq(script.deploymentPath(), "deployments/11155111.json");
        assertEq(
            new DeployHarness("cache/deploy-test/paths").deploymentPath(),
            "cache/deploy-test/paths/deployments/11155111.json"
        );
    }

    function test_BroadcastPath_IsForgesFileForTheChainId() public {
        vm.chainId(SEPOLIA_CHAIN_ID);

        assertEq(script.broadcastPath(), "broadcast/Deploy.s.sol/11155111/run-latest.json");
    }

    /// @dev One test for every case that reads the environment, on purpose. `vm.setEnv`
    /// changes the environment of the whole test process and tests run in parallel, so two
    /// tests that set these variables would race. Every variable `run` reads is set here, so
    /// a filled-in `.env` (which Forge loads by itself) does not change the result either.
    function test_Run_DeploysWithDefaultsThenFromTheEnvironment_AndNamesABadVariable() public {
        // Defaults, on a local node. An empty value counts as unset, like a `NAME=` line in
        // `.env`. With no key, the broadcasting account is the sender Forge was started with.
        vm.chainId(ANVIL_CHAIN_ID);
        vm.setEnv("DEPLOYER_PRIVATE_KEY", "");
        vm.setEnv("ESCROW_ADMIN", "");
        vm.setEnv("ESCROW_ARBITER", "");

        (FixwellTestToken token, JobEscrow escrow) = script.run();

        assertEq(address(escrow.token()), address(token));
        assertTrue(escrow.hasRole(escrow.DEFAULT_ADMIN_ROLE(), DEFAULT_SENDER));
        assertTrue(escrow.hasRole(escrow.ARBITER_ROLE(), DEFAULT_SENDER));

        // From the environment, on Sepolia's id. The key is derived at run time: none is
        // written down here.
        vm.chainId(SEPOLIA_CHAIN_ID);
        (address deployer, uint256 deployerKey) = makeAddrAndKey("deployer");
        string memory keyHex = vm.toString(bytes32(deployerKey));
        vm.setEnv("DEPLOYER_PRIVATE_KEY", keyHex);
        vm.setEnv("ESCROW_ADMIN", vm.toString(admin));
        vm.setEnv("ESCROW_ARBITER", vm.toString(arbiter));

        (FixwellTestToken token2, JobEscrow escrow2) = script.run();

        assertTrue(address(escrow2) != address(escrow), "second run deploys a new escrow");
        assertEq(address(escrow2.token()), address(token2));
        assertTrue(escrow2.hasRole(escrow2.DEFAULT_ADMIN_ROLE(), admin));
        assertTrue(escrow2.hasRole(escrow2.ARBITER_ROLE(), arbiter));
        assertFalse(escrow2.hasRole(escrow2.DEFAULT_ADMIN_ROLE(), deployer));
        assertFalse(escrow2.hasRole(escrow2.ARBITER_ROLE(), deployer));

        // A value that does not parse: the error names the variable and never shows the
        // value, which may be a key pasted on the wrong line.
        vm.setEnv("DEPLOYER_PRIVATE_KEY", "not-a-key-5f3a");
        bytes memory keyError = _runError();
        vm.setEnv("DEPLOYER_PRIVATE_KEY", "");
        vm.setEnv("ESCROW_ADMIN", keyHex);
        bytes memory adminError = _runError();

        vm.setEnv("ESCROW_ADMIN", "");
        vm.setEnv("ESCROW_ARBITER", "");

        assertTrue(_contains(keyError, "DEPLOYER_PRIVATE_KEY"), "names the key variable");
        assertFalse(_contains(keyError, "not-a-key-5f3a"), "does not show the key value");
        assertTrue(_contains(adminError, "ESCROW_ADMIN"), "names the admin variable");
        // With and without the 0x prefix.
        assertFalse(_contains(adminError, bytes(keyHex)), "does not show the admin value");
        assertFalse(_contains(adminError, bytes(vm.replace(keyHex, "0x", ""))), "does not show the admin value");
    }

    function test_Run_RevertsOnMainnet() public {
        _assertRunRevertsOn(MAINNET_CHAIN_ID);
    }

    function testFuzz_Run_RevertsOnAnyOtherChain(uint64 chainId) public {
        vm.assume(chainId != SEPOLIA_CHAIN_ID && chainId != ANVIL_CHAIN_ID);

        _assertRunRevertsOn(chainId);
    }

    // ------------------------------------------------------------------ record

    function test_Record_WritesWhatWasMined_OnAnvil() public {
        _assertRecordsOn(ANVIL_CHAIN_ID, "records-on-anvil");
    }

    function test_Record_WritesWhatWasMined_OnSepolia() public {
        _assertRecordsOn(SEPOLIA_CHAIN_ID, "records-on-sepolia");
    }

    /// @dev With a broadcast that would be recorded if the chain were allowed.
    function test_Record_RevertsOnMainnet() public {
        (DeployHarness h, Broadcast memory b) = _deployed("mainnet");
        b.chain = MAINNET_CHAIN_ID;
        vm.chainId(MAINNET_CHAIN_ID);

        _assertRecordFails(h, b, abi.encodeWithSelector(Deploy.ChainNotAllowed.selector, MAINNET_CHAIN_ID));
    }

    /// @dev On the script itself and without files: fuzz runs share a test's directory, and
    /// no broadcast or record exists under a chain id that is not one of the two real ones.
    function testFuzz_Record_RevertsOnAnyOtherChain(uint64 chainId) public {
        vm.assume(chainId != SEPOLIA_CHAIN_ID && chainId != ANVIL_CHAIN_ID);
        vm.chainId(chainId);

        vm.expectRevert(abi.encodeWithSelector(Deploy.ChainNotAllowed.selector, chainId));
        script.record();
    }

    function test_Record_RevertsWithoutABroadcastFile() public {
        DeployHarness h = _harness("no-broadcast-file");

        vm.expectRevert(abi.encodeWithSelector(Deploy.BroadcastNotFound.selector, h.broadcastPath()));
        h.record();

        _assertNothingRecorded(h, "no-broadcast-file");
    }

    function test_Record_RevertsOnABroadcastOfAnotherChain() public {
        (DeployHarness h, Broadcast memory b) = _deployed("broadcast-of-another-chain");
        b.chain = MAINNET_CHAIN_ID;

        _assertRecordFails(
            h, b, abi.encodeWithSelector(Deploy.BroadcastOfAnotherChain.selector, MAINNET_CHAIN_ID, ANVIL_CHAIN_ID)
        );
    }

    /// @dev A broadcast that stopped before its first transaction was mined.
    function test_Record_RevertsWhenTheTokenWasNotMined() public {
        (DeployHarness h, Broadcast memory b) = _deployed("token-not-mined");
        b.tokenReceipt = false;
        b.escrowReceipt = false;

        _assertRecordFails(h, b, abi.encodeWithSelector(Deploy.CreationNotMined.selector, "FixwellTestToken", b.token));
    }

    /// @dev A broadcast that stopped after its first transaction: the file names the address
    /// the escrow would get, and nothing was created there.
    function test_Record_RevertsWhenTheEscrowWasNotMined() public {
        (DeployHarness h, Broadcast memory b) = _deployed("escrow-not-mined");
        b.escrowReceipt = false;

        _assertRecordFails(h, b, abi.encodeWithSelector(Deploy.CreationNotMined.selector, "JobEscrow", b.escrow));
    }

    function test_Record_RevertsWhenACreationReverted() public {
        (DeployHarness h, Broadcast memory b) = _deployed("creation-reverted");
        b.escrowSucceeded = false;

        _assertRecordFails(h, b, abi.encodeWithSelector(Deploy.CreationNotMined.selector, "JobEscrow", b.escrow));
    }

    function test_Record_RevertsWhenACreationIsNotInTheBroadcast() public {
        (DeployHarness h, Broadcast memory b) = _deployed("creation-missing");
        b.escrowTransaction = false;

        _assertRecordFails(h, b, abi.encodeWithSelector(Deploy.CreationCount.selector, "JobEscrow", 0));
    }

    function test_Record_RevertsWhenTheTokenHasNoCode() public {
        (DeployHarness h, Broadcast memory b) = _deployed("token-without-code");
        vm.etch(b.token, "");

        _assertRecordFails(h, b, abi.encodeWithSelector(Deploy.NoCode.selector, "FixwellTestToken", b.token));
    }

    /// @dev What a record written from a simulation used to hold: an escrow address that
    /// was never created.
    function test_Record_RevertsWhenTheEscrowHasNoCode() public {
        (DeployHarness h, Broadcast memory b) = _deployed("escrow-without-code");
        b.escrow = makeAddr("never created");

        _assertRecordFails(h, b, abi.encodeWithSelector(Deploy.NoCode.selector, "JobEscrow", b.escrow));
    }

    function test_Record_RevertsWhenTheEscrowHoldsAnotherToken() public {
        (DeployHarness h, Broadcast memory b) = _deployed("another-token");
        address deployedToken = b.token;
        b.token = address(new FixwellTestToken());

        _assertRecordFails(h, b, abi.encodeWithSelector(Deploy.TokenMismatch.selector, deployedToken, b.token));
    }

    function test_Record_RevertsWhenTheAdminDoesNotHoldItsRole() public {
        (DeployHarness h, Broadcast memory b) = _deployed("admin-without-role");
        b.admin = makeAddr("not the admin");

        _assertRecordFails(h, b, abi.encodeWithSelector(Deploy.RoleNotHeld.selector, "DEFAULT_ADMIN_ROLE", b.admin));
    }

    function test_Record_RevertsWhenTheArbiterDoesNotHoldItsRole() public {
        (DeployHarness h, Broadcast memory b) = _deployed("arbiter-without-role");
        // The admin holds a role, but not this one.
        b.arbiter = admin;

        _assertRecordFails(h, b, abi.encodeWithSelector(Deploy.RoleNotHeld.selector, "ARBITER_ROLE", admin));
    }

    function test_Record_LeavesAnEarlierRecordUntouchedWhenItFails() public {
        (DeployHarness h, Broadcast memory b) = _deployed("earlier-record");
        b.escrowReceipt = false;
        _writeBroadcast(h, b);
        vm.createDir(string.concat(_dir("earlier-record"), "/deployments"), true);
        vm.writeFile(h.deploymentPath(), "the earlier record");

        vm.expectRevert(abi.encodeWithSelector(Deploy.CreationNotMined.selector, "JobEscrow", b.escrow));
        h.record();

        string memory after_ = vm.readFile(h.deploymentPath());
        vm.removeDir(_dir("earlier-record"), true);
        assertEq(after_, "the earlier record");
    }

    // ----------------------------------------------------------------- helpers

    function _assertRunRevertsOn(uint256 chainId) internal {
        vm.chainId(chainId);
        vm.startStateDiffRecording();

        vm.expectRevert(abi.encodeWithSelector(Deploy.ChainNotAllowed.selector, chainId));
        script.run();

        // The guard comes first: the script did not get as far as creating a contract.
        VmSafe.AccountAccess[] memory accesses = vm.stopAndReturnStateDiff();
        for (uint256 i = 0; i < accesses.length; ++i) {
            assertTrue(accesses[i].kind != VmSafe.AccountAccessKind.Create, "nothing is created");
        }
    }

    function _assertRecordsOn(uint256 chainId, string memory name) internal {
        vm.chainId(chainId);
        (DeployHarness h, Broadcast memory b) = _deployed(name);
        _writeBroadcast(h, b);
        // Not the block of the receipt: the record must not come from the chain's head.
        vm.roll(b.tokenBlock + 1000);

        h.record();

        // Read and remove before asserting anything, so a failed assertion leaves nothing behind.
        string memory json = vm.readFile(h.deploymentPath());
        vm.removeDir(_dir(name), true);

        assertEq(vm.parseJsonUint(json, ".chainId"), chainId, "chainId");
        assertEq(vm.parseJsonAddress(json, ".token"), b.token, "token");
        assertEq(vm.parseJsonAddress(json, ".escrow"), b.escrow, "escrow");
        assertEq(vm.parseJsonAddress(json, ".admin"), admin, "admin");
        assertEq(vm.parseJsonAddress(json, ".arbiter"), arbiter, "arbiter");
        assertEq(vm.parseJsonAddress(json, ".deployer"), address(h), "deployer");
        assertEq(vm.parseJsonUint(json, ".blockNumber"), b.tokenBlock, "blockNumber");

        // The JSON cheatcodes write an object's keys sorted by name, whatever order they were
        // serialized in, so the file is stable from one deployment to the next.
        string[] memory keys = new string[](7);
        keys[0] = "admin";
        keys[1] = "arbiter";
        keys[2] = "blockNumber";
        keys[3] = "chainId";
        keys[4] = "deployer";
        keys[5] = "escrow";
        keys[6] = "token";
        assertEq(vm.parseJsonKeys(json, "$"), keys, "keys");
        assertEq(bytes(json)[bytes(json).length - 1], bytes1("\n"), "ends with a newline");
    }

    /// @dev Writes `b` as the broadcast, expects `record` to revert with `error_` and checks
    /// that it wrote nothing. The cheatcodes write to disk at once, and a revert does not
    /// take a file back.
    function _assertRecordFails(DeployHarness h, Broadcast memory b, bytes memory error_) internal {
        _writeBroadcast(h, b);

        vm.expectRevert(error_);
        h.record();

        _assertNothingRecorded(h, b.name);
    }

    function _assertNothingRecorded(DeployHarness h, string memory name) internal {
        bool recorded = vm.exists(h.deploymentPath());
        vm.removeDir(_dir(name), true);
        assertFalse(recorded, "nothing is recorded");
    }

    function _dir(string memory name) internal pure returns (string memory) {
        return string.concat(SCRATCH, name);
    }

    /// @dev A script whose files live in an empty directory of its own: tests run in
    /// parallel, so each one passes a different `name`.
    function _harness(string memory name) internal returns (DeployHarness) {
        string memory dir = _dir(name);
        // Unconditional, so that what an earlier failed run left behind does not change the
        // calls made, and with them the gas in the snapshot.
        vm.createDir(dir, true);
        vm.removeDir(dir, true);
        vm.createDir(dir, true);
        return new DeployHarness(dir);
    }

    /// @dev A harness that has deployed both contracts, and the broadcast that describes it.
    function _deployed(string memory name) internal returns (DeployHarness h, Broadcast memory b) {
        h = _harness(name);
        (FixwellTestToken token, JobEscrow escrow) = h.deploy(admin, arbiter);
        b = Broadcast({
            name: name,
            chain: block.chainid,
            token: address(token),
            escrow: address(escrow),
            admin: admin,
            arbiter: arbiter,
            deployer: address(h),
            tokenBlock: 4242,
            tokenReceipt: true,
            escrowReceipt: true,
            escrowSucceeded: true,
            escrowTransaction: true
        });
    }

    /// @dev The fields `record` reads, laid out as Forge writes them. `make smoke` runs
    /// `record` on a file Forge wrote itself.
    function _writeBroadcast(DeployHarness h, Broadcast memory b) internal {
        string memory transactions = _transaction("FixwellTestToken", b.token, "null", b.deployer);
        if (b.escrowTransaction) {
            string memory arguments = string.concat(
                '["', vm.toString(b.token), '","', vm.toString(b.admin), '","', vm.toString(b.arbiter), '"]'
            );
            transactions = string.concat(transactions, ",", _transaction("JobEscrow", b.escrow, arguments, b.deployer));
        }

        string memory receipts;
        if (b.tokenReceipt) receipts = _receipt(b.token, b.tokenBlock, true);
        if (b.escrowReceipt) {
            if (b.tokenReceipt) receipts = string.concat(receipts, ",");
            receipts = string.concat(receipts, _receipt(b.escrow, b.tokenBlock + 1, b.escrowSucceeded));
        }

        // The directory Forge would have made: broadcast/Deploy.s.sol/<chainId>/.
        vm.createDir(vm.replace(h.broadcastPath(), "/run-latest.json", ""), true);
        vm.writeFile(
            h.broadcastPath(),
            string.concat(
                '{"transactions":[',
                transactions,
                '],"receipts":[',
                receipts,
                '],"libraries":[],"pending":[],"chain":',
                vm.toString(b.chain),
                "}"
            )
        );
    }

    function _transaction(string memory contractName, address created, string memory arguments, address from)
        internal
        pure
        returns (string memory)
    {
        return string.concat(
            '{"hash":"',
            vm.toString(keccak256(bytes(contractName))),
            '","transactionType":"CREATE","contractName":"',
            contractName,
            '","contractAddress":"',
            vm.toString(created),
            '","function":null,"arguments":',
            arguments,
            ',"transaction":{"from":"',
            vm.toString(from),
            '","to":null,"value":"0x0"}}'
        );
    }

    function _receipt(address created, uint256 blockNumber, bool succeeded) internal pure returns (string memory) {
        return string.concat(
            '{"status":"',
            succeeded ? "0x1" : "0x0",
            '","blockNumber":"',
            vm.toString(bytes32(blockNumber)),
            '","to":null,"contractAddress":"',
            vm.toString(created),
            '"}'
        );
    }

    /// @dev The revert data of `run`, which is expected to fail.
    function _runError() internal returns (bytes memory) {
        try script.run() {
            revert("run did not revert");
        } catch (bytes memory error_) {
            return error_;
        }
    }

    function _contains(bytes memory haystack, bytes memory needle) internal pure returns (bool) {
        if (needle.length > haystack.length) return false;
        for (uint256 i = 0; i <= haystack.length - needle.length; ++i) {
            uint256 j = 0;
            while (j < needle.length && haystack[i + j] == needle[j]) ++j;
            if (j == needle.length) return true;
        }
        return false;
    }
}
