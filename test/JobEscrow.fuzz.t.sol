// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {JobEscrow} from "../src/JobEscrow.sol";
import {JobEscrowBase} from "./utils/JobEscrowBase.sol";

contract JobEscrowFuzzTest is JobEscrowBase {
    uint256 internal constant MAX_AMOUNT = 1e27;

    /// @dev Funds the customer with exactly `amount` of `asset` and opens an escrow
    /// whose deadline is `offset` seconds away. The customer ends with a zero balance.
    function _fund(address asset, uint256 amount, uint256 offset) internal returns (uint256 id, uint64 deadline) {
        deadline = uint64(vm.getBlockTimestamp() + offset);
        if (asset == ETH) {
            vm.deal(customer, amount);
            vm.prank(customer);
            id = escrow.create{value: amount}(contractor, ETH, amount, deadline, JOB_ID);
        } else {
            deal(asset, customer, amount);
            vm.prank(customer);
            id = escrow.create(contractor, asset, amount, deadline, JOB_ID);
        }
    }

    function _balance(address asset, address account) internal view returns (uint256) {
        return asset == ETH ? account.balance : token.balanceOf(account);
    }

    function _withdrawIfOwed(address account, address asset) internal {
        if (escrow.withdrawable(account, asset) == 0) return;
        vm.prank(account);
        escrow.withdraw(asset);
    }

    function _boundAmount(uint256 amount) internal pure returns (uint256) {
        return bound(amount, 1, MAX_AMOUNT);
    }

    function _boundOffset(uint256 offset) internal view returns (uint256) {
        return bound(offset, 1, escrow.MAX_DURATION());
    }

    // ------------------------------------------------------- what goes in comes out

    function _assertReleasePaysTheContractor(address asset, uint256 amount, uint256 offset) internal {
        (uint256 id,) = _fund(asset, amount, offset);

        _confirmAndRelease(id);
        assertEq(escrow.withdrawable(contractor, asset), amount);
        assertEq(escrow.withdrawable(customer, asset), 0);

        vm.prank(contractor);
        escrow.withdraw(asset);

        assertEq(_balance(asset, contractor), amount);
        assertEq(_balance(asset, customer), 0);
        assertEq(_balance(asset, address(escrow)), 0);
        assertEq(escrow.withdrawable(contractor, asset), 0);
    }

    function testFuzz_Release_EthInEqualsEthOutToTheContractor(uint256 amount, uint256 offset) public {
        _assertReleasePaysTheContractor(ETH, _boundAmount(amount), _boundOffset(offset));
    }

    function testFuzz_Release_TokenInEqualsTokenOutToTheContractor(uint256 amount, uint256 offset) public {
        _assertReleasePaysTheContractor(address(token), _boundAmount(amount), _boundOffset(offset));
    }

    function _assertRefundPaysTheCustomer(address asset, uint256 amount, uint256 offset, uint256 late) internal {
        (uint256 id, uint64 deadline) = _fund(asset, amount, offset);

        vm.warp(deadline + bound(late, 0, 3650 days));
        vm.prank(customer);
        escrow.refund(id);
        assertEq(escrow.withdrawable(customer, asset), amount);
        assertEq(escrow.withdrawable(contractor, asset), 0);

        vm.prank(customer);
        escrow.withdraw(asset);

        assertEq(_balance(asset, customer), amount);
        assertEq(_balance(asset, contractor), 0);
        assertEq(_balance(asset, address(escrow)), 0);
        assertEq(escrow.withdrawable(customer, asset), 0);
    }

    function testFuzz_Refund_EthInEqualsEthOutToTheCustomer(uint256 amount, uint256 offset, uint256 late) public {
        _assertRefundPaysTheCustomer(ETH, _boundAmount(amount), _boundOffset(offset), late);
    }

    function testFuzz_Refund_TokenInEqualsTokenOutToTheCustomer(uint256 amount, uint256 offset, uint256 late) public {
        _assertRefundPaysTheCustomer(address(token), _boundAmount(amount), _boundOffset(offset), late);
    }

    function _assertResolveSplitsExactly(address asset, uint256 amount, uint256 offset, uint256 contractorBps)
        internal
    {
        (uint256 id,) = _fund(asset, amount, offset);
        _dispute(id);

        _resolve(id, contractorBps);

        uint256 toContractor = escrow.withdrawable(contractor, asset);
        uint256 toCustomer = escrow.withdrawable(customer, asset);
        assertEq(toContractor, amount * contractorBps / 10_000);
        assertEq(toContractor + toCustomer, amount);

        _withdrawIfOwed(contractor, asset);
        _withdrawIfOwed(customer, asset);

        assertEq(_balance(asset, contractor), toContractor);
        assertEq(_balance(asset, customer), toCustomer);
        assertEq(_balance(asset, address(escrow)), 0);
        assertEq(escrow.withdrawable(contractor, asset), 0);
        assertEq(escrow.withdrawable(customer, asset), 0);
    }

    function testFuzz_Resolve_EthSharesSumToTheAmountAndDrainTheContract(
        uint256 amount,
        uint256 offset,
        uint256 contractorBps
    ) public {
        _assertResolveSplitsExactly(ETH, _boundAmount(amount), _boundOffset(offset), bound(contractorBps, 0, 10_000));
    }

    function testFuzz_Resolve_TokenSharesSumToTheAmountAndDrainTheContract(
        uint256 amount,
        uint256 offset,
        uint256 contractorBps
    ) public {
        _assertResolveSplitsExactly(
            address(token), _boundAmount(amount), _boundOffset(offset), bound(contractorBps, 0, 10_000)
        );
    }

    function testFuzz_Resolve_RevertsAboveFullBps(uint256 contractorBps) public {
        contractorBps = bound(contractorBps, 10_001, type(uint256).max);
        uint256 id = _escrowIn(JobEscrow.State.Disputed);

        vm.expectRevert(abi.encodeWithSelector(JobEscrow.InvalidBps.selector, contractorBps));
        vm.prank(arbiter);
        escrow.resolve(id, contractorBps);
    }

    // ------------------------------------------------------------------- the caller

    function testFuzz_Confirm_RevertsForAnyoneButTheCustomer(address caller) public {
        vm.assume(caller != customer);
        uint256 id = _escrowIn(JobEscrow.State.Funded);

        vm.expectRevert(JobEscrow.NotCustomer.selector);
        vm.prank(caller);
        escrow.confirm(id);
    }

    function testFuzz_Release_RevertsForAnyoneButTheContractor(address caller) public {
        vm.assume(caller != contractor);
        uint256 id = _escrowIn(JobEscrow.State.Confirmed);

        vm.expectRevert(JobEscrow.NotContractor.selector);
        vm.prank(caller);
        escrow.release(id);
    }

    function testFuzz_Refund_RevertsForAnyoneButTheCustomer(address caller) public {
        vm.assume(caller != customer);
        uint256 id = _escrowIn(JobEscrow.State.Funded);
        vm.warp(escrow.getEscrow(id).deadline);

        vm.expectRevert(JobEscrow.NotCustomer.selector);
        vm.prank(caller);
        escrow.refund(id);
    }

    function testFuzz_Dispute_RevertsForAnyoneButAParty(address caller) public {
        vm.assume(caller != customer && caller != contractor);
        uint256 id = _escrowIn(JobEscrow.State.Funded);

        vm.expectRevert(JobEscrow.NotParty.selector);
        vm.prank(caller);
        escrow.dispute(id);
    }

    function testFuzz_Resolve_RevertsForAnyoneButTheArbiter(address caller, uint256 contractorBps) public {
        vm.assume(caller != arbiter);
        uint256 id = _escrowIn(JobEscrow.State.Disputed);
        bytes32 role = escrow.ARBITER_ROLE();

        vm.expectRevert(abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, caller, role));
        vm.prank(caller);
        escrow.resolve(id, bound(contractorBps, 0, 10_000));
    }

    function testFuzz_Withdraw_RevertsForAnyoneWithoutACredit(address caller) public {
        vm.assume(caller != contractor);
        _confirmAndRelease(_createEth(ETH_AMOUNT));

        vm.expectRevert(JobEscrow.NothingToWithdraw.selector);
        vm.prank(caller);
        escrow.withdraw(ETH);

        assertEq(address(escrow).balance, ETH_AMOUNT);
    }

    // --------------------------------------------------------------------- the clock

    function testFuzz_Refund_RevertsAtAnyTimeBeforeTheDeadline(uint256 offset, uint256 time) public {
        (uint256 id, uint64 deadline) = _fund(ETH, ETH_AMOUNT, _boundOffset(offset));
        time = bound(time, vm.getBlockTimestamp(), deadline - 1);
        vm.warp(time);

        vm.expectRevert(abi.encodeWithSelector(JobEscrow.DeadlineNotReached.selector, id, deadline));
        vm.prank(customer);
        escrow.refund(id);
    }

    function testFuzz_Refund_SucceedsAtAnyTimeFromTheDeadline(uint256 offset, uint256 time) public {
        (uint256 id, uint64 deadline) = _fund(ETH, ETH_AMOUNT, _boundOffset(offset));
        time = bound(time, deadline, type(uint64).max);
        vm.warp(time);

        vm.prank(customer);
        escrow.refund(id);

        _assertState(id, JobEscrow.State.Refunded);
        assertEq(escrow.withdrawable(customer, ETH), ETH_AMOUNT);
    }

    function testFuzz_Create_RevertsWhenDeadlineIsNotInTheFuture(uint64 deadline) public {
        deadline = uint64(bound(deadline, 0, vm.getBlockTimestamp()));

        vm.expectRevert(abi.encodeWithSelector(JobEscrow.InvalidDeadline.selector, deadline));
        vm.prank(customer);
        escrow.create{value: ETH_AMOUNT}(contractor, ETH, ETH_AMOUNT, deadline, JOB_ID);
    }

    function testFuzz_Create_RevertsWhenDeadlineIsBeyondTheMaxDuration(uint64 deadline) public {
        deadline = uint64(bound(deadline, vm.getBlockTimestamp() + escrow.MAX_DURATION() + 1, type(uint64).max));

        vm.expectRevert(abi.encodeWithSelector(JobEscrow.InvalidDeadline.selector, deadline));
        vm.prank(customer);
        escrow.create{value: ETH_AMOUNT}(contractor, ETH, ETH_AMOUNT, deadline, JOB_ID);
    }
}
