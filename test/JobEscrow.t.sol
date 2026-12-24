// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {JobEscrow} from "../src/JobEscrow.sol";
import {FeeOnTransferToken} from "./mocks/FeeOnTransferToken.sol";
import {JobEscrowBase} from "./utils/JobEscrowBase.sol";

contract JobEscrowTest is JobEscrowBase {
    // ---------------------------------------------------------------- constructor

    function test_Constructor_StoresTokenAndStartsEmpty() public view {
        assertEq(address(escrow.token()), address(token));
        assertEq(escrow.escrowCount(), 0);
        assertEq(escrow.MAX_DURATION(), 365 days);
        assertEq(escrow.BPS(), 10_000);
        assertEq(escrow.ARBITER_ROLE(), keccak256("ARBITER_ROLE"));
    }

    function test_Constructor_GrantsAdminAndArbiterRoles() public view {
        assertTrue(escrow.hasRole(escrow.DEFAULT_ADMIN_ROLE(), admin));
        assertTrue(escrow.hasRole(escrow.ARBITER_ROLE(), arbiter));

        assertFalse(escrow.hasRole(escrow.ARBITER_ROLE(), admin));
        assertFalse(escrow.hasRole(escrow.DEFAULT_ADMIN_ROLE(), arbiter));
        // The deployer keeps nothing.
        assertFalse(escrow.hasRole(escrow.DEFAULT_ADMIN_ROLE(), address(this)));
        assertFalse(escrow.hasRole(escrow.ARBITER_ROLE(), address(this)));
    }

    function test_Constructor_RevertsOnZeroToken() public {
        vm.expectRevert(JobEscrow.ZeroAddress.selector);
        new JobEscrow(IERC20(address(0)), admin, arbiter);
    }

    function test_Constructor_RevertsOnZeroAdmin() public {
        vm.expectRevert(JobEscrow.ZeroAddress.selector);
        new JobEscrow(token, address(0), arbiter);
    }

    function test_Constructor_RevertsOnZeroArbiter() public {
        vm.expectRevert(JobEscrow.ZeroAddress.selector);
        new JobEscrow(token, admin, address(0));
    }

    // --------------------------------------------------------------------- create

    function test_Create_EthStoresEscrowAndHoldsTheFunds() public {
        uint64 deadline = _deadline();
        uint256 customerBefore = customer.balance;

        vm.prank(customer);
        uint256 id = escrow.create{value: ETH_AMOUNT}(contractor, ETH, ETH_AMOUNT, deadline, JOB_ID);

        assertEq(id, 1);
        assertEq(escrow.escrowCount(), 1);

        JobEscrow.Escrow memory e = escrow.getEscrow(id);
        assertEq(e.customer, customer);
        assertEq(e.contractor, contractor);
        assertEq(e.asset, ETH);
        assertEq(e.amount, ETH_AMOUNT);
        assertEq(e.deadline, deadline);
        assertEq(e.jobId, JOB_ID);
        assertEq(uint256(e.state), uint256(JobEscrow.State.Funded));

        assertEq(address(escrow).balance, ETH_AMOUNT);
        assertEq(customer.balance, customerBefore - ETH_AMOUNT);
        assertEq(escrow.withdrawable(customer, ETH), 0);
        assertEq(escrow.withdrawable(contractor, ETH), 0);
    }

    function test_Create_EthEmitsEscrowFunded() public {
        uint64 deadline = _deadline();

        vm.expectEmit(address(escrow));
        emit JobEscrow.EscrowFunded(1, customer, contractor, ETH, ETH_AMOUNT, deadline, JOB_ID);
        vm.prank(customer);
        escrow.create{value: ETH_AMOUNT}(contractor, ETH, ETH_AMOUNT, deadline, JOB_ID);
    }

    function test_Create_TokenStoresEscrowAndPullsTheTokens() public {
        uint64 deadline = _deadline();
        uint256 customerBefore = token.balanceOf(customer);

        vm.prank(customer);
        uint256 id = escrow.create(contractor, address(token), TOKEN_AMOUNT, deadline, JOB_ID);

        assertEq(id, 1);
        assertEq(escrow.escrowCount(), 1);

        JobEscrow.Escrow memory e = escrow.getEscrow(id);
        assertEq(e.customer, customer);
        assertEq(e.contractor, contractor);
        assertEq(e.asset, address(token));
        assertEq(e.amount, TOKEN_AMOUNT);
        assertEq(e.deadline, deadline);
        assertEq(e.jobId, JOB_ID);
        assertEq(uint256(e.state), uint256(JobEscrow.State.Funded));

        assertEq(token.balanceOf(address(escrow)), TOKEN_AMOUNT);
        assertEq(token.balanceOf(customer), customerBefore - TOKEN_AMOUNT);
        assertEq(address(escrow).balance, 0);
        assertEq(escrow.withdrawable(customer, address(token)), 0);
        assertEq(escrow.withdrawable(contractor, address(token)), 0);
    }

    function test_Create_TokenEmitsEscrowFunded() public {
        uint64 deadline = _deadline();

        vm.expectEmit(address(escrow));
        emit JobEscrow.EscrowFunded(1, customer, contractor, address(token), TOKEN_AMOUNT, deadline, JOB_ID);
        vm.prank(customer);
        escrow.create(contractor, address(token), TOKEN_AMOUNT, deadline, JOB_ID);
    }

    function test_Create_IdsCountUpFromOne() public {
        assertEq(_createEth(ETH_AMOUNT), 1);
        assertEq(_createToken(TOKEN_AMOUNT), 2);
        assertEq(_createEth(2 ether), 3);

        assertEq(escrow.escrowCount(), 3);
        assertEq(escrow.getEscrow(2).asset, address(token));
        assertEq(escrow.getEscrow(3).amount, 2 ether);
        assertEq(address(escrow).balance, 3 ether);
        assertEq(token.balanceOf(address(escrow)), TOKEN_AMOUNT);
    }

    function test_Create_AcceptsExactlyTheMaxDuration() public {
        uint64 deadline = uint64(vm.getBlockTimestamp() + escrow.MAX_DURATION());

        vm.prank(customer);
        uint256 id = escrow.create{value: ETH_AMOUNT}(contractor, ETH, ETH_AMOUNT, deadline, JOB_ID);

        assertEq(escrow.getEscrow(id).deadline, deadline);
    }

    function test_Create_AcceptsADeadlineOneSecondAhead() public {
        uint64 deadline = uint64(vm.getBlockTimestamp() + 1);

        vm.prank(customer);
        uint256 id = escrow.create{value: ETH_AMOUNT}(contractor, ETH, ETH_AMOUNT, deadline, JOB_ID);

        assertEq(escrow.getEscrow(id).deadline, deadline);
    }

    function test_Create_RevertsOnZeroContractor() public {
        uint64 deadline = _deadline();

        vm.expectRevert(JobEscrow.ZeroAddress.selector);
        vm.prank(customer);
        escrow.create{value: ETH_AMOUNT}(address(0), ETH, ETH_AMOUNT, deadline, JOB_ID);
    }

    function test_Create_RevertsOnUnsupportedAsset() public {
        uint64 deadline = _deadline();
        address other = address(new FeeOnTransferToken());

        vm.expectRevert(abi.encodeWithSelector(JobEscrow.UnsupportedAsset.selector, other));
        vm.prank(customer);
        escrow.create(contractor, other, TOKEN_AMOUNT, deadline, JOB_ID);
    }

    function test_Create_RevertsOnZeroAmountOfEth() public {
        uint64 deadline = _deadline();

        vm.expectRevert(JobEscrow.ZeroAmount.selector);
        vm.prank(customer);
        escrow.create(contractor, ETH, 0, deadline, JOB_ID);
    }

    function test_Create_RevertsOnZeroAmountOfToken() public {
        uint64 deadline = _deadline();

        vm.expectRevert(JobEscrow.ZeroAmount.selector);
        vm.prank(customer);
        escrow.create(contractor, address(token), 0, deadline, JOB_ID);
    }

    function test_Create_RevertsWhenDeadlineIsNow() public {
        uint64 deadline = uint64(vm.getBlockTimestamp());

        vm.expectRevert(abi.encodeWithSelector(JobEscrow.InvalidDeadline.selector, deadline));
        vm.prank(customer);
        escrow.create{value: ETH_AMOUNT}(contractor, ETH, ETH_AMOUNT, deadline, JOB_ID);
    }

    function test_Create_RevertsWhenDeadlineIsInThePast() public {
        uint64 deadline = uint64(vm.getBlockTimestamp() - 1);

        vm.expectRevert(abi.encodeWithSelector(JobEscrow.InvalidDeadline.selector, deadline));
        vm.prank(customer);
        escrow.create{value: ETH_AMOUNT}(contractor, ETH, ETH_AMOUNT, deadline, JOB_ID);
    }

    function test_Create_RevertsWhenDeadlineIsBeyondTheMaxDuration() public {
        uint64 deadline = uint64(vm.getBlockTimestamp() + escrow.MAX_DURATION() + 1);

        vm.expectRevert(abi.encodeWithSelector(JobEscrow.InvalidDeadline.selector, deadline));
        vm.prank(customer);
        escrow.create{value: ETH_AMOUNT}(contractor, ETH, ETH_AMOUNT, deadline, JOB_ID);
    }

    function test_Create_RevertsWhenEthSentIsLessThanTheAmount() public {
        uint64 deadline = _deadline();

        vm.expectRevert(abi.encodeWithSelector(JobEscrow.ValueMismatch.selector, ETH_AMOUNT - 1, ETH_AMOUNT));
        vm.prank(customer);
        escrow.create{value: ETH_AMOUNT - 1}(contractor, ETH, ETH_AMOUNT, deadline, JOB_ID);
    }

    function test_Create_RevertsWhenEthSentIsMoreThanTheAmount() public {
        uint64 deadline = _deadline();

        vm.expectRevert(abi.encodeWithSelector(JobEscrow.ValueMismatch.selector, ETH_AMOUNT + 1, ETH_AMOUNT));
        vm.prank(customer);
        escrow.create{value: ETH_AMOUNT + 1}(contractor, ETH, ETH_AMOUNT, deadline, JOB_ID);
    }

    function test_Create_RevertsWhenNoEthSentForAnEthEscrow() public {
        uint64 deadline = _deadline();

        vm.expectRevert(abi.encodeWithSelector(JobEscrow.ValueMismatch.selector, 0, ETH_AMOUNT));
        vm.prank(customer);
        escrow.create(contractor, ETH, ETH_AMOUNT, deadline, JOB_ID);
    }

    function test_Create_RevertsWhenEthSentWithATokenEscrow() public {
        uint64 deadline = _deadline();

        vm.expectRevert(abi.encodeWithSelector(JobEscrow.ValueMismatch.selector, 1 wei, 0));
        vm.prank(customer);
        escrow.create{value: 1 wei}(contractor, address(token), TOKEN_AMOUNT, deadline, JOB_ID);
    }

    function test_Create_RevertsWithoutTokenAllowance() public {
        uint64 deadline = _deadline();
        token.mint(stranger, TOKEN_AMOUNT);

        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, address(escrow), 0, TOKEN_AMOUNT)
        );
        vm.prank(stranger);
        escrow.create(contractor, address(token), TOKEN_AMOUNT, deadline, JOB_ID);

        assertEq(escrow.escrowCount(), 0);
        assertEq(token.balanceOf(stranger), TOKEN_AMOUNT);
    }

    function test_Create_RevertsWithoutTokenBalance() public {
        uint64 deadline = _deadline();
        vm.prank(stranger);
        token.approve(address(escrow), TOKEN_AMOUNT);

        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, stranger, 0, TOKEN_AMOUNT)
        );
        vm.prank(stranger);
        escrow.create(contractor, address(token), TOKEN_AMOUNT, deadline, JOB_ID);
    }

    function test_Create_RevertsWhenAFeeOnTransferTokenUnderFunds() public {
        FeeOnTransferToken feeToken = new FeeOnTransferToken();
        JobEscrow feeEscrow = new JobEscrow(feeToken, admin, arbiter);
        uint256 amount = 1_000e18;
        uint256 received = amount - feeToken.feeOn(amount);
        uint64 deadline = _deadline();
        feeToken.mint(customer, amount);
        vm.prank(customer);
        feeToken.approve(address(feeEscrow), amount);

        vm.expectRevert(abi.encodeWithSelector(JobEscrow.ValueMismatch.selector, received, amount));
        vm.prank(customer);
        feeEscrow.create(contractor, address(feeToken), amount, deadline, JOB_ID);

        assertLt(received, amount);
        assertEq(feeEscrow.escrowCount(), 0);
        assertEq(feeToken.balanceOf(address(feeEscrow)), 0);
        assertEq(feeToken.balanceOf(customer), amount);
    }

    // ------------------------------------------------------------------ getEscrow

    function test_GetEscrow_RevertsForUnknownIds() public {
        _createEth(ETH_AMOUNT);

        vm.expectRevert(_notFound(0));
        escrow.getEscrow(0);

        vm.expectRevert(_notFound(2));
        escrow.getEscrow(2);
    }

    function test_Transitions_RevertForUnknownIds() public {
        _createEth(ETH_AMOUNT);
        uint256 unknown = 2;

        vm.expectRevert(_notFound(unknown));
        vm.prank(customer);
        escrow.confirm(unknown);

        vm.expectRevert(_notFound(unknown));
        vm.prank(contractor);
        escrow.release(unknown);

        vm.expectRevert(_notFound(unknown));
        vm.prank(customer);
        escrow.refund(unknown);

        vm.expectRevert(_notFound(unknown));
        vm.prank(customer);
        escrow.dispute(unknown);

        vm.expectRevert(_notFound(unknown));
        vm.prank(arbiter);
        escrow.resolve(unknown, 5_000);

        vm.expectRevert(_notFound(0));
        vm.prank(arbiter);
        escrow.resolve(0, 5_000);
    }

    // -------------------------------------------------------------------- confirm

    function test_Confirm_MovesFundedToConfirmed() public {
        uint256 id = _createEth(ETH_AMOUNT);

        vm.expectEmit(address(escrow));
        emit JobEscrow.EscrowConfirmed(id);
        vm.prank(customer);
        escrow.confirm(id);

        _assertState(id, JobEscrow.State.Confirmed);
        // Confirming alone pays nobody.
        assertEq(escrow.withdrawable(contractor, ETH), 0);
        assertEq(escrow.withdrawable(customer, ETH), 0);
        assertEq(address(escrow).balance, ETH_AMOUNT);
    }

    function test_Confirm_WorksAfterTheDeadlineWhileStillFunded() public {
        uint256 id = _createEth(ETH_AMOUNT);
        vm.warp(escrow.getEscrow(id).deadline + 30 days);

        vm.prank(customer);
        escrow.confirm(id);

        _assertState(id, JobEscrow.State.Confirmed);
    }

    function test_Confirm_RevertsForTheContractor() public {
        uint256 id = _createEth(ETH_AMOUNT);

        vm.expectRevert(JobEscrow.NotCustomer.selector);
        vm.prank(contractor);
        escrow.confirm(id);
    }

    function test_Confirm_RevertsForAStranger() public {
        uint256 id = _createEth(ETH_AMOUNT);

        vm.expectRevert(JobEscrow.NotCustomer.selector);
        vm.prank(stranger);
        escrow.confirm(id);
    }

    function test_Confirm_RevertsForTheArbiter() public {
        uint256 id = _createEth(ETH_AMOUNT);

        vm.expectRevert(JobEscrow.NotCustomer.selector);
        vm.prank(arbiter);
        escrow.confirm(id);
    }

    function test_Confirm_RevertsFromEveryStateButFunded() public {
        JobEscrow.State[5] memory states = [
            JobEscrow.State.Confirmed,
            JobEscrow.State.Disputed,
            JobEscrow.State.Released,
            JobEscrow.State.Refunded,
            JobEscrow.State.Resolved
        ];
        for (uint256 i = 0; i < states.length; ++i) {
            uint256 id = _escrowIn(states[i]);

            vm.expectRevert(_invalidState(id, states[i]));
            vm.prank(customer);
            escrow.confirm(id);
        }
    }

    // -------------------------------------------------------------------- release

    function test_Release_CreditsTheContractorWithEth() public {
        uint256 id = _createEth(ETH_AMOUNT);
        _confirm(id);

        vm.expectEmit(address(escrow));
        emit JobEscrow.EscrowReleased(id, contractor, ETH_AMOUNT);
        vm.prank(contractor);
        escrow.release(id);

        _assertState(id, JobEscrow.State.Released);
        assertEq(escrow.withdrawable(contractor, ETH), ETH_AMOUNT);
        assertEq(escrow.withdrawable(customer, ETH), 0);
        // Pull payment: nothing has left the contract yet.
        assertEq(address(escrow).balance, ETH_AMOUNT);
        assertEq(contractor.balance, 0);
    }

    function test_Release_CreditsTheContractorWithTokens() public {
        uint256 id = _createToken(TOKEN_AMOUNT);
        _confirm(id);

        vm.expectEmit(address(escrow));
        emit JobEscrow.EscrowReleased(id, contractor, TOKEN_AMOUNT);
        vm.prank(contractor);
        escrow.release(id);

        _assertState(id, JobEscrow.State.Released);
        assertEq(escrow.withdrawable(contractor, address(token)), TOKEN_AMOUNT);
        assertEq(escrow.withdrawable(contractor, ETH), 0);
        assertEq(escrow.withdrawable(customer, address(token)), 0);
        assertEq(token.balanceOf(address(escrow)), TOKEN_AMOUNT);
        assertEq(token.balanceOf(contractor), 0);
    }

    function test_Release_RevertsForTheCustomer() public {
        uint256 id = _escrowIn(JobEscrow.State.Confirmed);

        vm.expectRevert(JobEscrow.NotContractor.selector);
        vm.prank(customer);
        escrow.release(id);
    }

    function test_Release_RevertsForAStranger() public {
        uint256 id = _escrowIn(JobEscrow.State.Confirmed);

        vm.expectRevert(JobEscrow.NotContractor.selector);
        vm.prank(stranger);
        escrow.release(id);
    }

    function test_Release_RevertsForTheArbiter() public {
        uint256 id = _escrowIn(JobEscrow.State.Confirmed);

        vm.expectRevert(JobEscrow.NotContractor.selector);
        vm.prank(arbiter);
        escrow.release(id);
    }

    function test_Release_RevertsFromEveryStateButConfirmed() public {
        JobEscrow.State[5] memory states = [
            JobEscrow.State.Funded,
            JobEscrow.State.Disputed,
            JobEscrow.State.Released,
            JobEscrow.State.Refunded,
            JobEscrow.State.Resolved
        ];
        for (uint256 i = 0; i < states.length; ++i) {
            uint256 id = _escrowIn(states[i]);

            vm.expectRevert(_invalidState(id, states[i]));
            vm.prank(contractor);
            escrow.release(id);
        }
    }

    // --------------------------------------------------------------------- refund

    function test_Refund_CreditsTheCustomerExactlyAtTheDeadline() public {
        uint256 id = _createEth(ETH_AMOUNT);
        vm.warp(escrow.getEscrow(id).deadline);

        vm.expectEmit(address(escrow));
        emit JobEscrow.EscrowRefunded(id, customer, ETH_AMOUNT);
        vm.prank(customer);
        escrow.refund(id);

        _assertState(id, JobEscrow.State.Refunded);
        assertEq(escrow.withdrawable(customer, ETH), ETH_AMOUNT);
        assertEq(escrow.withdrawable(contractor, ETH), 0);
        assertEq(address(escrow).balance, ETH_AMOUNT);
    }

    function test_Refund_CreditsTheCustomerWithTokens() public {
        uint256 id = _createToken(TOKEN_AMOUNT);
        vm.warp(escrow.getEscrow(id).deadline + 1 days);

        vm.expectEmit(address(escrow));
        emit JobEscrow.EscrowRefunded(id, customer, TOKEN_AMOUNT);
        vm.prank(customer);
        escrow.refund(id);

        _assertState(id, JobEscrow.State.Refunded);
        assertEq(escrow.withdrawable(customer, address(token)), TOKEN_AMOUNT);
        assertEq(escrow.withdrawable(customer, ETH), 0);
        assertEq(escrow.withdrawable(contractor, address(token)), 0);
        assertEq(token.balanceOf(address(escrow)), TOKEN_AMOUNT);
    }

    function test_Refund_RevertsOneSecondBeforeTheDeadline() public {
        uint256 id = _createEth(ETH_AMOUNT);
        uint64 deadline = escrow.getEscrow(id).deadline;
        vm.warp(deadline - 1);

        vm.expectRevert(abi.encodeWithSelector(JobEscrow.DeadlineNotReached.selector, id, deadline));
        vm.prank(customer);
        escrow.refund(id);

        _assertState(id, JobEscrow.State.Funded);
        assertEq(escrow.withdrawable(customer, ETH), 0);
    }

    function test_Refund_RevertsForTheContractor() public {
        uint256 id = _createEth(ETH_AMOUNT);
        vm.warp(escrow.getEscrow(id).deadline);

        vm.expectRevert(JobEscrow.NotCustomer.selector);
        vm.prank(contractor);
        escrow.refund(id);
    }

    function test_Refund_RevertsForAStranger() public {
        uint256 id = _createEth(ETH_AMOUNT);
        vm.warp(escrow.getEscrow(id).deadline);

        vm.expectRevert(JobEscrow.NotCustomer.selector);
        vm.prank(stranger);
        escrow.refund(id);
    }

    function test_Refund_RevertsFromEveryStateButFunded() public {
        JobEscrow.State[5] memory states = [
            JobEscrow.State.Confirmed,
            JobEscrow.State.Disputed,
            JobEscrow.State.Released,
            JobEscrow.State.Refunded,
            JobEscrow.State.Resolved
        ];
        for (uint256 i = 0; i < states.length; ++i) {
            uint256 id = _escrowIn(states[i]);
            // Past the deadline, so the state is the only thing in the way.
            vm.warp(escrow.getEscrow(id).deadline + 1);

            vm.expectRevert(_invalidState(id, states[i]));
            vm.prank(customer);
            escrow.refund(id);
        }
    }

    // -------------------------------------------------------------------- dispute

    function test_Dispute_ByTheCustomer() public {
        uint256 id = _createEth(ETH_AMOUNT);

        vm.expectEmit(address(escrow));
        emit JobEscrow.EscrowDisputed(id, customer);
        vm.prank(customer);
        escrow.dispute(id);

        _assertState(id, JobEscrow.State.Disputed);
        assertEq(escrow.withdrawable(customer, ETH), 0);
        assertEq(escrow.withdrawable(contractor, ETH), 0);
        assertEq(address(escrow).balance, ETH_AMOUNT);
    }

    function test_Dispute_ByTheContractor() public {
        uint256 id = _createEth(ETH_AMOUNT);

        vm.expectEmit(address(escrow));
        emit JobEscrow.EscrowDisputed(id, contractor);
        vm.prank(contractor);
        escrow.dispute(id);

        _assertState(id, JobEscrow.State.Disputed);
    }

    function test_Dispute_AfterTheDeadline() public {
        uint256 id = _createEth(ETH_AMOUNT);
        vm.warp(escrow.getEscrow(id).deadline + 1 days);

        vm.expectEmit(address(escrow));
        emit JobEscrow.EscrowDisputed(id, contractor);
        vm.prank(contractor);
        escrow.dispute(id);

        _assertState(id, JobEscrow.State.Disputed);
    }

    function test_Dispute_BlocksTheRefundAfterTheDeadline() public {
        uint256 id = _createEth(ETH_AMOUNT);
        vm.prank(contractor);
        escrow.dispute(id);
        vm.warp(escrow.getEscrow(id).deadline);

        vm.expectRevert(_invalidState(id, JobEscrow.State.Disputed));
        vm.prank(customer);
        escrow.refund(id);
    }

    function test_Dispute_RevertsForAStranger() public {
        uint256 id = _createEth(ETH_AMOUNT);

        vm.expectRevert(JobEscrow.NotParty.selector);
        vm.prank(stranger);
        escrow.dispute(id);
    }

    function test_Dispute_RevertsForTheArbiter() public {
        uint256 id = _createEth(ETH_AMOUNT);

        vm.expectRevert(JobEscrow.NotParty.selector);
        vm.prank(arbiter);
        escrow.dispute(id);
    }

    function test_Dispute_RevertsFromEveryStateButFunded() public {
        JobEscrow.State[5] memory states = [
            JobEscrow.State.Confirmed,
            JobEscrow.State.Disputed,
            JobEscrow.State.Released,
            JobEscrow.State.Refunded,
            JobEscrow.State.Resolved
        ];
        for (uint256 i = 0; i < states.length; ++i) {
            uint256 id = _escrowIn(states[i]);

            vm.expectRevert(_invalidState(id, states[i]));
            vm.prank(customer);
            escrow.dispute(id);

            vm.expectRevert(_invalidState(id, states[i]));
            vm.prank(contractor);
            escrow.dispute(id);
        }
    }

    // -------------------------------------------------------------------- resolve

    function test_Resolve_ZeroBpsGivesEverythingToTheCustomer() public {
        uint256 id = _escrowIn(JobEscrow.State.Disputed);

        vm.expectEmit(address(escrow));
        emit JobEscrow.EscrowResolved(id, 0, ETH_AMOUNT);
        vm.prank(arbiter);
        escrow.resolve(id, 0);

        _assertState(id, JobEscrow.State.Resolved);
        assertEq(escrow.withdrawable(contractor, ETH), 0);
        assertEq(escrow.withdrawable(customer, ETH), ETH_AMOUNT);
        assertEq(address(escrow).balance, ETH_AMOUNT);
    }

    function test_Resolve_FullBpsGivesEverythingToTheContractor() public {
        uint256 id = _escrowIn(JobEscrow.State.Disputed);

        vm.expectEmit(address(escrow));
        emit JobEscrow.EscrowResolved(id, ETH_AMOUNT, 0);
        vm.prank(arbiter);
        escrow.resolve(id, 10_000);

        _assertState(id, JobEscrow.State.Resolved);
        assertEq(escrow.withdrawable(contractor, ETH), ETH_AMOUNT);
        assertEq(escrow.withdrawable(customer, ETH), 0);
    }

    function test_Resolve_UnevenSplitLosesNoDust() public {
        uint256 amount = 1_001 wei;
        uint256 id = _createEth(amount);
        _dispute(id);
        // 1001 * 3333 / 10000 = 333.63..., rounded down for the contractor.
        uint256 toContractor = 333;
        uint256 toCustomer = 668;

        vm.expectEmit(address(escrow));
        emit JobEscrow.EscrowResolved(id, toContractor, toCustomer);
        vm.prank(arbiter);
        escrow.resolve(id, 3_333);

        assertEq(escrow.withdrawable(contractor, ETH), toContractor);
        assertEq(escrow.withdrawable(customer, ETH), toCustomer);
        assertEq(escrow.withdrawable(contractor, ETH) + escrow.withdrawable(customer, ETH), amount);
    }

    function test_Resolve_SplitsTokens() public {
        uint256 id = _createToken(TOKEN_AMOUNT);
        _dispute(id);

        vm.expectEmit(address(escrow));
        emit JobEscrow.EscrowResolved(id, 175e6, 75e6);
        vm.prank(arbiter);
        escrow.resolve(id, 7_000);

        _assertState(id, JobEscrow.State.Resolved);
        assertEq(escrow.withdrawable(contractor, address(token)), 175e6);
        assertEq(escrow.withdrawable(customer, address(token)), 75e6);
        assertEq(escrow.withdrawable(contractor, ETH), 0);
        assertEq(escrow.withdrawable(customer, ETH), 0);
    }

    function test_Resolve_DoesNotOverflowOnAHugeAmount() public {
        uint256 amount = type(uint256).max;
        deal(address(token), customer, amount);
        uint256 id = _createToken(amount);
        _dispute(id);
        // amount * 9999 / 10000, computed without the intermediate product.
        uint256 toContractor = amount / 10_000 * 9_999 + (amount % 10_000) * 9_999 / 10_000;

        _resolve(id, 9_999);

        assertEq(escrow.withdrawable(contractor, address(token)), toContractor);
        assertEq(escrow.withdrawable(customer, address(token)), amount - toContractor);
    }

    function test_Resolve_RevertsAboveFullBps() public {
        uint256 id = _escrowIn(JobEscrow.State.Disputed);

        vm.expectRevert(abi.encodeWithSelector(JobEscrow.InvalidBps.selector, 10_001));
        vm.prank(arbiter);
        escrow.resolve(id, 10_001);

        _assertState(id, JobEscrow.State.Disputed);
    }

    function test_Resolve_RevertsForNonArbiters() public {
        uint256 id = _escrowIn(JobEscrow.State.Disputed);
        bytes32 role = escrow.ARBITER_ROLE();
        address[4] memory callers = [customer, contractor, admin, stranger];

        for (uint256 i = 0; i < callers.length; ++i) {
            vm.expectRevert(
                abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, callers[i], role)
            );
            vm.prank(callers[i]);
            escrow.resolve(id, 5_000);
        }

        _assertState(id, JobEscrow.State.Disputed);
    }

    function test_Resolve_AdminCanReplaceTheArbiter() public {
        uint256 id = _escrowIn(JobEscrow.State.Disputed);
        bytes32 role = escrow.ARBITER_ROLE();
        address newArbiter = makeAddr("newArbiter");

        vm.startPrank(admin);
        escrow.revokeRole(role, arbiter);
        escrow.grantRole(role, newArbiter);
        vm.stopPrank();

        vm.expectRevert(abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, arbiter, role));
        vm.prank(arbiter);
        escrow.resolve(id, 5_000);

        vm.prank(newArbiter);
        escrow.resolve(id, 5_000);
        _assertState(id, JobEscrow.State.Resolved);
    }

    function test_Resolve_RevertsFromEveryStateButDisputed() public {
        JobEscrow.State[5] memory states = [
            JobEscrow.State.Funded,
            JobEscrow.State.Confirmed,
            JobEscrow.State.Released,
            JobEscrow.State.Refunded,
            JobEscrow.State.Resolved
        ];
        for (uint256 i = 0; i < states.length; ++i) {
            uint256 id = _escrowIn(states[i]);

            vm.expectRevert(_invalidState(id, states[i]));
            vm.prank(arbiter);
            escrow.resolve(id, 5_000);
        }
    }

    // ------------------------------------------------------------------- withdraw

    function test_Withdraw_PaysEthAndZeroesTheLedger() public {
        _confirmAndRelease(_createEth(ETH_AMOUNT));

        vm.expectEmit(address(escrow));
        emit JobEscrow.Withdrawn(contractor, ETH, ETH_AMOUNT);
        vm.prank(contractor);
        escrow.withdraw(ETH);

        assertEq(contractor.balance, ETH_AMOUNT);
        assertEq(address(escrow).balance, 0);
        assertEq(escrow.withdrawable(contractor, ETH), 0);
    }

    function test_Withdraw_PaysTokensAndZeroesTheLedger() public {
        _confirmAndRelease(_createToken(TOKEN_AMOUNT));

        vm.expectEmit(address(escrow));
        emit JobEscrow.Withdrawn(contractor, address(token), TOKEN_AMOUNT);
        vm.prank(contractor);
        escrow.withdraw(address(token));

        assertEq(token.balanceOf(contractor), TOKEN_AMOUNT);
        assertEq(token.balanceOf(address(escrow)), 0);
        assertEq(escrow.withdrawable(contractor, address(token)), 0);
    }

    function test_Withdraw_PaysARefundBackToTheCustomer() public {
        uint256 customerBefore = customer.balance;
        _refundAtDeadline(_createEth(ETH_AMOUNT));
        assertEq(customer.balance, customerBefore - ETH_AMOUNT);

        vm.prank(customer);
        escrow.withdraw(ETH);

        assertEq(customer.balance, customerBefore);
        assertEq(address(escrow).balance, 0);
        assertEq(escrow.withdrawable(customer, ETH), 0);
    }

    function test_Withdraw_PaysBothSidesOfAResolvedDispute() public {
        uint256 customerBefore = token.balanceOf(customer);
        uint256 id = _createToken(TOKEN_AMOUNT);
        _dispute(id);
        _resolve(id, 7_000);

        vm.prank(contractor);
        escrow.withdraw(address(token));
        vm.prank(customer);
        escrow.withdraw(address(token));

        assertEq(token.balanceOf(contractor), 175e6);
        assertEq(token.balanceOf(customer), customerBefore - 175e6);
        assertEq(token.balanceOf(address(escrow)), 0);
    }

    function test_Withdraw_RevertsOnASecondWithdraw() public {
        _confirmAndRelease(_createEth(ETH_AMOUNT));
        // A second, still open escrow keeps ETH in the contract that is not the contractor's.
        _createEth(2 ether);
        vm.prank(contractor);
        escrow.withdraw(ETH);

        vm.expectRevert(JobEscrow.NothingToWithdraw.selector);
        vm.prank(contractor);
        escrow.withdraw(ETH);

        assertEq(contractor.balance, ETH_AMOUNT);
        assertEq(address(escrow).balance, 2 ether);
    }

    function test_Withdraw_RevertsWithNothingToWithdraw() public {
        _createEth(ETH_AMOUNT);
        _createToken(TOKEN_AMOUNT);

        vm.expectRevert(JobEscrow.NothingToWithdraw.selector);
        vm.prank(stranger);
        escrow.withdraw(ETH);

        vm.expectRevert(JobEscrow.NothingToWithdraw.selector);
        vm.prank(stranger);
        escrow.withdraw(address(token));

        // An open escrow is not withdrawable by either party.
        vm.expectRevert(JobEscrow.NothingToWithdraw.selector);
        vm.prank(contractor);
        escrow.withdraw(ETH);

        vm.expectRevert(JobEscrow.NothingToWithdraw.selector);
        vm.prank(customer);
        escrow.withdraw(ETH);
    }

    function test_Withdraw_RevertsForAnUnsupportedAsset() public {
        _confirmAndRelease(_createEth(ETH_AMOUNT));

        vm.expectRevert(JobEscrow.NothingToWithdraw.selector);
        vm.prank(contractor);
        escrow.withdraw(makeAddr("someOtherToken"));

        assertEq(escrow.withdrawable(contractor, ETH), ETH_AMOUNT);
    }

    function test_Withdraw_OnlyPaysTheCreditedAccount() public {
        _confirmAndRelease(_createEth(ETH_AMOUNT));

        vm.expectRevert(JobEscrow.NothingToWithdraw.selector);
        vm.prank(customer);
        escrow.withdraw(ETH);

        vm.expectRevert(JobEscrow.NothingToWithdraw.selector);
        vm.prank(stranger);
        escrow.withdraw(ETH);

        assertEq(escrow.withdrawable(contractor, ETH), ETH_AMOUNT);
        assertEq(address(escrow).balance, ETH_AMOUNT);
    }

    function test_Withdraw_AccumulatesCreditsFromSeveralEscrows() public {
        _confirmAndRelease(_createEth(1 ether));
        _confirmAndRelease(_createEth(2 ether));
        uint256 disputed = _createEth(4 ether);
        _dispute(disputed);
        _resolve(disputed, 2_500);
        // Still open: must stay in the contract.
        _createEth(8 ether);

        assertEq(escrow.withdrawable(contractor, ETH), 4 ether);

        vm.expectEmit(address(escrow));
        emit JobEscrow.Withdrawn(contractor, ETH, 4 ether);
        vm.prank(contractor);
        escrow.withdraw(ETH);

        assertEq(contractor.balance, 4 ether);
        assertEq(escrow.withdrawable(contractor, ETH), 0);
        // 3 ether owed to the customer from the dispute, 8 ether still in escrow.
        assertEq(escrow.withdrawable(customer, ETH), 3 ether);
        assertEq(address(escrow).balance, 11 ether);
    }

    function test_Withdraw_KeepsTheEthAndTokenLedgersApart() public {
        _confirmAndRelease(_createEth(ETH_AMOUNT));
        _confirmAndRelease(_createToken(TOKEN_AMOUNT));

        vm.prank(contractor);
        escrow.withdraw(address(token));

        assertEq(token.balanceOf(contractor), TOKEN_AMOUNT);
        assertEq(contractor.balance, 0);
        assertEq(escrow.withdrawable(contractor, ETH), ETH_AMOUNT);
        assertEq(address(escrow).balance, ETH_AMOUNT);

        vm.prank(contractor);
        escrow.withdraw(ETH);

        assertEq(contractor.balance, ETH_AMOUNT);
        assertEq(address(escrow).balance, 0);
    }

    // ------------------------------------------------------------- stray payments

    function test_PlainEthTransfer_Reverts() public {
        vm.prank(customer);
        (bool ok,) = address(escrow).call{value: 1 ether}("");

        assertFalse(ok);
        assertEq(address(escrow).balance, 0);
    }

    function test_UnknownSelectorWithEth_Reverts() public {
        vm.prank(customer);
        (bool ok,) = address(escrow).call{value: 1 ether}(abi.encodeWithSignature("deposit()"));

        assertFalse(ok);
        assertEq(address(escrow).balance, 0);
    }

    function test_ForceSentEth_ChangesNoLedgerAndNoPayout() public {
        uint256 released = _createEth(1 ether);
        _confirmAndRelease(released);
        uint256 open = _createEth(2 ether);

        // ETH can be forced in without calling the contract (for example by a self-destruct).
        vm.deal(address(escrow), address(escrow).balance + 5 ether);
        assertEq(address(escrow).balance, 8 ether);

        assertEq(escrow.getEscrow(released).amount, 1 ether);
        assertEq(escrow.getEscrow(open).amount, 2 ether);
        assertEq(escrow.withdrawable(contractor, ETH), 1 ether);
        assertEq(escrow.withdrawable(customer, ETH), 0);
        assertEq(escrow.withdrawable(admin, ETH), 0);
        assertEq(escrow.withdrawable(arbiter, ETH), 0);

        vm.prank(contractor);
        escrow.withdraw(ETH);
        assertEq(contractor.balance, 1 ether);

        _refundAtDeadline(open);
        uint256 customerBefore = customer.balance;
        vm.prank(customer);
        escrow.withdraw(ETH);
        assertEq(customer.balance, customerBefore + 2 ether);

        // The surplus belongs to nobody and nobody can take it.
        assertEq(address(escrow).balance, 5 ether);
        vm.expectRevert(JobEscrow.NothingToWithdraw.selector);
        vm.prank(admin);
        escrow.withdraw(ETH);
    }

    // ----------------------------------------------------------------- whole flows

    function test_SameWalletAsCustomerAndContractor_WalksTheWholeFlow() public {
        address solo = makeAddr("solo");
        vm.deal(solo, ETH_AMOUNT);

        vm.startPrank(solo);
        uint256 id = escrow.create{value: ETH_AMOUNT}(solo, ETH, ETH_AMOUNT, _deadline(), JOB_ID);
        assertEq(solo.balance, 0);
        escrow.confirm(id);
        escrow.release(id);
        assertEq(escrow.withdrawable(solo, ETH), ETH_AMOUNT);
        escrow.withdraw(ETH);
        vm.stopPrank();

        _assertState(id, JobEscrow.State.Released);
        assertEq(solo.balance, ETH_AMOUNT);
        assertEq(address(escrow).balance, 0);
        assertEq(escrow.withdrawable(solo, ETH), 0);
    }

    function test_SameWalletAsCustomerAndContractor_ResolvedSplitSumsToTheAmount() public {
        address solo = makeAddr("solo");
        vm.deal(solo, ETH_AMOUNT);
        uint256 id = _createEth(solo, solo, ETH_AMOUNT);

        vm.prank(solo);
        escrow.dispute(id);
        _resolve(id, 3_333);

        assertEq(escrow.withdrawable(solo, ETH), ETH_AMOUNT);
    }

    function test_Released_IsTerminal() public {
        _assertTerminal(JobEscrow.State.Released);
    }

    function test_Refunded_IsTerminal() public {
        _assertTerminal(JobEscrow.State.Refunded);
    }

    function test_Resolved_IsTerminal() public {
        _assertTerminal(JobEscrow.State.Resolved);
    }

    /// @dev From `state`, every transition reverts for the caller who could otherwise make it,
    /// and neither the state nor any ledger moves.
    function _assertTerminal(JobEscrow.State state) internal {
        uint256 id = _escrowIn(state);
        vm.warp(escrow.getEscrow(id).deadline + 1);
        uint256 customerCredit = escrow.withdrawable(customer, ETH);
        uint256 contractorCredit = escrow.withdrawable(contractor, ETH);

        vm.expectRevert(_invalidState(id, state));
        vm.prank(customer);
        escrow.confirm(id);

        vm.expectRevert(_invalidState(id, state));
        vm.prank(contractor);
        escrow.release(id);

        vm.expectRevert(_invalidState(id, state));
        vm.prank(customer);
        escrow.refund(id);

        vm.expectRevert(_invalidState(id, state));
        vm.prank(customer);
        escrow.dispute(id);

        vm.expectRevert(_invalidState(id, state));
        vm.prank(contractor);
        escrow.dispute(id);

        vm.expectRevert(_invalidState(id, state));
        vm.prank(arbiter);
        escrow.resolve(id, 5_000);

        _assertState(id, state);
        assertEq(escrow.withdrawable(customer, ETH), customerCredit);
        assertEq(escrow.withdrawable(contractor, ETH), contractorCredit);
        assertEq(customerCredit + contractorCredit, ETH_AMOUNT);
        assertEq(address(escrow).balance, ETH_AMOUNT);
    }
}
