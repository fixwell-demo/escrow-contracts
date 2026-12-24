// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";
import {FixwellTestToken} from "../../src/FixwellTestToken.sol";
import {JobEscrow} from "../../src/JobEscrow.sol";

/// @dev Shared deployment, actors and helpers for the JobEscrow test suites.
abstract contract JobEscrowBase is Test {
    address internal constant ETH = address(0);
    bytes32 internal constant JOB_ID = keccak256("fixwell-job-1042");
    uint256 internal constant ETH_AMOUNT = 1 ether;
    uint256 internal constant TOKEN_AMOUNT = 250e6;
    uint64 internal constant DURATION = 7 days;

    FixwellTestToken internal token;
    JobEscrow internal escrow;

    address internal admin = makeAddr("admin");
    address internal arbiter = makeAddr("arbiter");
    address internal customer = makeAddr("customer");
    address internal contractor = makeAddr("contractor");
    address internal stranger = makeAddr("stranger");

    function setUp() public virtual {
        // A realistic clock, so "deadline in the past" is expressible.
        vm.warp(1_800_000_000);

        token = new FixwellTestToken();
        escrow = new JobEscrow(token, admin, arbiter);

        vm.deal(customer, 100 ether);
        token.mint(customer, 10_000e6);
        vm.prank(customer);
        token.approve(address(escrow), type(uint256).max);
    }

    function _deadline() internal view returns (uint64) {
        return uint64(vm.getBlockTimestamp() + DURATION);
    }

    function _createEth(uint256 amount) internal returns (uint256 id) {
        return _createEth(customer, contractor, amount);
    }

    function _createEth(address customer_, address contractor_, uint256 amount) internal returns (uint256 id) {
        vm.prank(customer_);
        id = escrow.create{value: amount}(contractor_, ETH, amount, _deadline(), JOB_ID);
    }

    function _createToken(uint256 amount) internal returns (uint256 id) {
        vm.prank(customer);
        id = escrow.create(contractor, address(token), amount, _deadline(), JOB_ID);
    }

    function _confirm(uint256 id) internal {
        vm.prank(escrow.getEscrow(id).customer);
        escrow.confirm(id);
    }

    function _release(uint256 id) internal {
        vm.prank(escrow.getEscrow(id).contractor);
        escrow.release(id);
    }

    function _confirmAndRelease(uint256 id) internal {
        _confirm(id);
        _release(id);
    }

    /// @dev Moves the clock to the escrow's deadline, then refunds.
    function _refundAtDeadline(uint256 id) internal {
        JobEscrow.Escrow memory e = escrow.getEscrow(id);
        if (vm.getBlockTimestamp() < e.deadline) vm.warp(e.deadline);
        vm.prank(e.customer);
        escrow.refund(id);
    }

    function _dispute(uint256 id) internal {
        vm.prank(escrow.getEscrow(id).customer);
        escrow.dispute(id);
    }

    function _resolve(uint256 id, uint256 contractorBps) internal {
        vm.prank(arbiter);
        escrow.resolve(id, contractorBps);
    }

    /// @dev A fresh ETH escrow between `customer` and `contractor`, driven to `target`.
    function _escrowIn(JobEscrow.State target) internal returns (uint256 id) {
        id = _createEth(ETH_AMOUNT);
        if (target == JobEscrow.State.Funded) return id;

        if (target == JobEscrow.State.Confirmed) {
            _confirm(id);
        } else if (target == JobEscrow.State.Released) {
            _confirmAndRelease(id);
        } else if (target == JobEscrow.State.Refunded) {
            _refundAtDeadline(id);
        } else if (target == JobEscrow.State.Disputed) {
            _dispute(id);
        } else if (target == JobEscrow.State.Resolved) {
            _dispute(id);
            _resolve(id, 5_000);
        } else {
            revert("unreachable state");
        }
    }

    function _assertState(uint256 id, JobEscrow.State expected) internal view {
        assertEq(uint256(escrow.getEscrow(id).state), uint256(expected), "escrow state");
    }

    function _invalidState(uint256 id, JobEscrow.State current) internal pure returns (bytes memory) {
        return abi.encodeWithSelector(JobEscrow.InvalidState.selector, id, current);
    }

    function _notFound(uint256 id) internal pure returns (bytes memory) {
        return abi.encodeWithSelector(JobEscrow.EscrowNotFound.selector, id);
    }
}
