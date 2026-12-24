// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";
import {Deploy} from "../script/Deploy.s.sol";
import {FixwellTestToken} from "../src/FixwellTestToken.sol";
import {JobEscrow} from "../src/JobEscrow.sol";

contract DeployTest is Test {
    /// @dev Not a real network, and not Anvil's 31337: `run` records to a file named after
    /// the chain id, and the test must not overwrite the record of a local deployment.
    uint256 internal constant SCRATCH_CHAIN_ID = 31_337_001;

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
        vm.chainId(SCRATCH_CHAIN_ID);

        assertEq(script.deploymentPath(), "deployments/31337001.json");
    }

    /// @dev One test for both cases, on purpose. `vm.setEnv` changes the environment of the
    /// whole test process and tests run in parallel, so two tests that set these variables
    /// would race. Every variable `run` reads is set here, so a filled-in `.env` (which
    /// Forge loads by itself) does not change the result either.
    function test_Run_RecordsTheDeployment_WithDefaultsThenFromTheEnvironment() public {
        vm.chainId(SCRATCH_CHAIN_ID);
        vm.roll(4242);

        // Defaults. An empty value counts as unset, like a `NAME=` line in `.env`. With no
        // key, the broadcasting account is the sender Forge was started with.
        vm.setEnv("DEPLOYER_PRIVATE_KEY", "");
        vm.setEnv("ESCROW_ADMIN", "");
        vm.setEnv("ESCROW_ARBITER", "");

        (FixwellTestToken token, JobEscrow escrow) = script.run();

        _assertRecorded(token, escrow, DEFAULT_SENDER, DEFAULT_SENDER, DEFAULT_SENDER);
        assertTrue(escrow.hasRole(escrow.DEFAULT_ADMIN_ROLE(), DEFAULT_SENDER));
        assertTrue(escrow.hasRole(escrow.ARBITER_ROLE(), DEFAULT_SENDER));

        // From the environment. The key is derived at run time: none is written down here.
        (address deployer, uint256 deployerKey) = makeAddrAndKey("deployer");
        vm.setEnv("DEPLOYER_PRIVATE_KEY", vm.toString(bytes32(deployerKey)));
        vm.setEnv("ESCROW_ADMIN", vm.toString(admin));
        vm.setEnv("ESCROW_ARBITER", vm.toString(arbiter));

        (FixwellTestToken token2, JobEscrow escrow2) = script.run();

        vm.setEnv("DEPLOYER_PRIVATE_KEY", "");
        vm.setEnv("ESCROW_ADMIN", "");
        vm.setEnv("ESCROW_ARBITER", "");

        assertTrue(address(escrow2) != address(escrow), "second run deploys a new escrow");
        _assertRecorded(token2, escrow2, admin, arbiter, deployer);
        assertTrue(escrow2.hasRole(escrow2.DEFAULT_ADMIN_ROLE(), admin));
        assertTrue(escrow2.hasRole(escrow2.ARBITER_ROLE(), arbiter));
        assertFalse(escrow2.hasRole(escrow2.DEFAULT_ADMIN_ROLE(), deployer));
        assertFalse(escrow2.hasRole(escrow2.ARBITER_ROLE(), deployer));
    }

    /// @dev Reads the file `run` wrote and removes it before asserting anything, so a failed
    /// assertion leaves nothing behind in `deployments/`.
    function _assertRecorded(
        FixwellTestToken token,
        JobEscrow escrow,
        address admin_,
        address arbiter_,
        address deployer
    ) internal {
        string memory path = script.deploymentPath();
        string memory json = vm.readFile(path);
        vm.removeFile(path);

        assertEq(address(escrow.token()), address(token));
        assertEq(vm.parseJsonUint(json, ".chainId"), SCRATCH_CHAIN_ID, "chainId");
        assertEq(vm.parseJsonAddress(json, ".token"), address(token), "token");
        assertEq(vm.parseJsonAddress(json, ".escrow"), address(escrow), "escrow");
        assertEq(vm.parseJsonAddress(json, ".admin"), admin_, "admin");
        assertEq(vm.parseJsonAddress(json, ".arbiter"), arbiter_, "arbiter");
        assertEq(vm.parseJsonAddress(json, ".deployer"), deployer, "deployer");
        assertEq(vm.parseJsonUint(json, ".blockNumber"), 4242, "blockNumber");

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
    }
}
