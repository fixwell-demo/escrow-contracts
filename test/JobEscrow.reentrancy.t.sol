// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {JobEscrow} from "../src/JobEscrow.sol";
import {ReentrantParty} from "./mocks/ReentrantParty.sol";
import {ReentrantToken} from "./mocks/ReentrantToken.sol";
import {JobEscrowBase} from "./utils/JobEscrowBase.sol";

contract JobEscrowReentrancyTest is JobEscrowBase {
    bytes4 internal constant REENTRANT_CALL = ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector;

    // ETH in the main escrow before every test: 6 ether, of which 3 belong to the attacker.
    uint256 internal constant ATTACKER_DUE = 3 ether;
    uint256 internal constant HONEST_DUE = 2 ether;
    uint256 internal constant OPEN_AMOUNT = 1 ether;
    uint256 internal constant OTHERS_TOTAL = HONEST_DUE + OPEN_AMOUNT;
    // The second escrow the attacker is party to.
    uint256 internal constant SECOND_AMOUNT = 0.5 ether;

    // The hostile-token deployment.
    uint256 internal constant EVIL_ETH_DUE = 1 ether;
    uint256 internal constant EVIL_TOKEN_AMOUNT = 100e18;
    uint256 internal constant EVIL_TOKEN_SUPPLY = 1_000e18;

    ReentrantParty internal attacker;
    uint256 internal openId;

    ReentrantToken internal evilToken;
    JobEscrow internal evilEscrow;

    function setUp() public override {
        super.setUp();

        // The attacker is owed 3 ether for a released job.
        attacker = new ReentrantParty(escrow);
        _confirmAndRelease(_createEth(customer, address(attacker), ATTACKER_DUE));
        // Other people's ETH in the same contract: 2 ether owed to an honest contractor
        // and 1 ether in an escrow that is still open.
        _confirmAndRelease(_createEth(HONEST_DUE));
        openId = _createEth(OPEN_AMOUNT);

        // A second escrow contract built on a hostile token. The token contract itself is
        // owed 1 ether there, so a re-entrant `withdraw` would pay out if it were let through.
        evilToken = new ReentrantToken();
        evilEscrow = new JobEscrow(evilToken, admin, arbiter);
        evilToken.mint(customer, EVIL_TOKEN_SUPPLY);
        uint64 deadline = _deadline();
        vm.startPrank(customer);
        evilToken.approve(address(evilEscrow), type(uint256).max);
        uint256 id = evilEscrow.create{value: EVIL_ETH_DUE}(address(evilToken), ETH, EVIL_ETH_DUE, deadline, JOB_ID);
        evilEscrow.confirm(id);
        vm.stopPrank();
        vm.prank(address(evilToken));
        evilEscrow.release(id);
    }

    function test_SetUp_StartingBalances() public view {
        assertEq(address(escrow).balance, ATTACKER_DUE + OTHERS_TOTAL);
        assertEq(escrow.withdrawable(address(attacker), ETH), ATTACKER_DUE);
        assertEq(escrow.withdrawable(contractor, ETH), HONEST_DUE);
        assertEq(address(attacker).balance, 0);

        assertEq(address(evilEscrow).balance, EVIL_ETH_DUE);
        assertEq(evilEscrow.withdrawable(address(evilToken), ETH), EVIL_ETH_DUE);
        assertEq(address(evilToken).balance, 0);
    }

    // ------------------------------------------- an ETH recipient re-enters withdraw

    function test_Withdraw_ReentrantWithdrawThatBubblesRevertsTheWholeWithdraw() public {
        attacker.arm(ReentrantParty.Mode.WithdrawBubble);

        vm.expectRevert(REENTRANT_CALL);
        vm.prank(address(attacker));
        escrow.withdraw(ETH);

        // Nothing moved, and the attacker's money is still there for an honest withdraw.
        assertEq(address(attacker).balance, 0);
        assertEq(escrow.withdrawable(address(attacker), ETH), ATTACKER_DUE);
        assertEq(address(escrow).balance, ATTACKER_DUE + OTHERS_TOTAL);

        attacker.arm(ReentrantParty.Mode.None);
        vm.prank(address(attacker));
        escrow.withdraw(ETH);

        assertEq(address(attacker).balance, ATTACKER_DUE);
        assertEq(escrow.withdrawable(address(attacker), ETH), 0);
        assertEq(address(escrow).balance, OTHERS_TOTAL);
        _assertOthersArePaidInFull(0);
    }

    function test_Withdraw_ReentrantWithdrawThatIsSwallowedPaysExactlyOnce() public {
        attacker.arm(ReentrantParty.Mode.WithdrawSwallow);

        vm.prank(address(attacker));
        escrow.withdraw(ETH);

        assertEq(attacker.reentryCount(), 1);
        assertFalse(attacker.reentrySucceeded());
        assertEq(attacker.reentryRevertData(), abi.encodeWithSelector(REENTRANT_CALL));

        assertEq(address(attacker).balance, ATTACKER_DUE);
        assertEq(escrow.withdrawable(address(attacker), ETH), 0);
        assertEq(address(escrow).balance, OTHERS_TOTAL);

        vm.expectRevert(JobEscrow.NothingToWithdraw.selector);
        vm.prank(address(attacker));
        escrow.withdraw(ETH);

        _assertOthersArePaidInFull(0);
    }

    function test_Withdraw_RecipientThatRejectsEthOnlyBlocksItself() public {
        attacker.arm(ReentrantParty.Mode.Reject);

        vm.expectRevert(ReentrantParty.PaymentRejected.selector);
        vm.prank(address(attacker));
        escrow.withdraw(ETH);

        assertEq(address(attacker).balance, 0);
        assertEq(escrow.withdrawable(address(attacker), ETH), ATTACKER_DUE);
        assertEq(address(escrow).balance, ATTACKER_DUE + OTHERS_TOTAL);
        _assertOthersArePaidInFull(ATTACKER_DUE);
    }

    // ------------------------------- an ETH recipient re-enters the other functions

    function test_Withdraw_ReentrantCreateIsBlocked() public {
        // The attacker holds enough ETH for the re-entrant `create` to succeed if it were let through.
        vm.deal(address(attacker), SECOND_AMOUNT);
        uint256 countBefore = escrow.escrowCount();
        attacker.armCall(
            abi.encodeCall(JobEscrow.create, (address(attacker), ETH, SECOND_AMOUNT, _deadline(), JOB_ID)),
            SECOND_AMOUNT
        );

        vm.prank(address(attacker));
        escrow.withdraw(ETH);

        assertEq(attacker.reentryCount(), 1);
        assertFalse(attacker.reentrySucceeded());
        assertEq(attacker.reentryRevertData(), abi.encodeWithSelector(REENTRANT_CALL));

        assertEq(escrow.escrowCount(), countBefore);
        assertEq(address(attacker).balance, SECOND_AMOUNT + ATTACKER_DUE);
        assertEq(escrow.withdrawable(address(attacker), ETH), 0);
        assertEq(address(escrow).balance, OTHERS_TOTAL);
        _assertOthersArePaidInFull(0);
    }

    function test_Withdraw_ReentrantConfirmMovesNoMoney() public {
        vm.deal(address(attacker), SECOND_AMOUNT);
        uint256 second = _createEth(address(attacker), address(attacker), SECOND_AMOUNT);
        attacker.armCall(abi.encodeCall(JobEscrow.confirm, (second)), 0);

        vm.prank(address(attacker));
        escrow.withdraw(ETH);

        // `confirm` is not guarded: it makes no external call and pays nobody.
        assertEq(attacker.reentryCount(), 1);
        assertTrue(attacker.reentrySucceeded());
        _assertState(second, JobEscrow.State.Confirmed);

        assertEq(address(attacker).balance, ATTACKER_DUE);
        assertEq(escrow.withdrawable(address(attacker), ETH), 0);
        // What is left: the others' ETH and the attacker's own second escrow, still locked.
        assertEq(address(escrow).balance, OTHERS_TOTAL + SECOND_AMOUNT);
        _assertOthersArePaidInFull(SECOND_AMOUNT);
    }

    function test_Withdraw_ReentrantDisputeMovesNoMoney() public {
        uint256 second = _createEth(customer, address(attacker), SECOND_AMOUNT);
        attacker.armCall(abi.encodeCall(JobEscrow.dispute, (second)), 0);

        vm.prank(address(attacker));
        escrow.withdraw(ETH);

        assertEq(attacker.reentryCount(), 1);
        assertTrue(attacker.reentrySucceeded());
        _assertState(second, JobEscrow.State.Disputed);

        assertEq(address(attacker).balance, ATTACKER_DUE);
        assertEq(escrow.withdrawable(address(attacker), ETH), 0);
        // What is left: the others' ETH and the disputed escrow, locked until the arbiter rules.
        assertEq(address(escrow).balance, OTHERS_TOTAL + SECOND_AMOUNT);
        _assertOthersArePaidInFull(SECOND_AMOUNT);
    }

    function test_Withdraw_ReentrantReleaseCreditsOnlyWhatIsOwed() public {
        uint256 second = _createEth(customer, address(attacker), SECOND_AMOUNT);
        _confirm(second);
        attacker.armCall(abi.encodeCall(JobEscrow.release, (second)), 0);

        _assertCreditingReentryPaysOnlyWhatIsOwed(second, JobEscrow.State.Released);

        assertEq(address(attacker).balance, ATTACKER_DUE + SECOND_AMOUNT);
    }

    function test_Withdraw_ReentrantRefundCreditsOnlyWhatIsOwed() public {
        vm.deal(address(attacker), SECOND_AMOUNT);
        uint256 second = _createEth(address(attacker), contractor, SECOND_AMOUNT);
        vm.warp(escrow.getEscrow(second).deadline);
        attacker.armCall(abi.encodeCall(JobEscrow.refund, (second)), 0);

        _assertCreditingReentryPaysOnlyWhatIsOwed(second, JobEscrow.State.Refunded);

        // Its own deposit back, plus the 3 ether it was owed.
        assertEq(address(attacker).balance, ATTACKER_DUE + SECOND_AMOUNT);
    }

    function test_Withdraw_ReentrantResolveCreditsOnlyWhatIsOwed() public {
        // Worst case: the attacker is also an arbiter and rules a dispute in its own favour.
        bytes32 role = escrow.ARBITER_ROLE();
        vm.prank(admin);
        escrow.grantRole(role, address(attacker));
        uint256 second = _createEth(customer, address(attacker), SECOND_AMOUNT);
        _dispute(second);
        attacker.armCall(abi.encodeCall(JobEscrow.resolve, (second, 10_000)), 0);

        _assertCreditingReentryPaysOnlyWhatIsOwed(second, JobEscrow.State.Resolved);

        assertEq(address(attacker).balance, ATTACKER_DUE + SECOND_AMOUNT);
    }

    /// @dev The armed re-entrant call credits the attacker with `SECOND_AMOUNT` in the middle of
    /// its withdrawal of `ATTACKER_DUE`. The first withdraw must pay exactly the first amount,
    /// a second one exactly the second amount, and a third one nothing.
    function _assertCreditingReentryPaysOnlyWhatIsOwed(uint256 second, JobEscrow.State expected) internal {
        uint256 attackerBefore = address(attacker).balance;

        vm.prank(address(attacker));
        escrow.withdraw(ETH);

        // The transition is not guarded: it only moves the ledger, which `withdraw` had already zeroed.
        assertEq(attacker.reentryCount(), 1);
        assertTrue(attacker.reentrySucceeded());
        _assertState(second, expected);

        assertEq(address(attacker).balance, attackerBefore + ATTACKER_DUE);
        assertEq(escrow.withdrawable(address(attacker), ETH), SECOND_AMOUNT);
        assertEq(address(escrow).balance, OTHERS_TOTAL + SECOND_AMOUNT);

        vm.prank(address(attacker));
        escrow.withdraw(ETH);

        assertEq(attacker.reentryCount(), 1);
        assertEq(address(attacker).balance, attackerBefore + ATTACKER_DUE + SECOND_AMOUNT);
        assertEq(escrow.withdrawable(address(attacker), ETH), 0);
        assertEq(address(escrow).balance, OTHERS_TOTAL);

        vm.expectRevert(JobEscrow.NothingToWithdraw.selector);
        vm.prank(address(attacker));
        escrow.withdraw(ETH);

        _assertOthersArePaidInFull(0);
    }

    /// @dev The honest contractor and the customer of the open escrow take out exactly what is
    /// theirs, leaving `expectedLeft` wei in the contract.
    function _assertOthersArePaidInFull(uint256 expectedLeft) internal {
        assertEq(address(escrow).balance, OTHERS_TOTAL + expectedLeft);
        assertEq(escrow.withdrawable(contractor, ETH), HONEST_DUE);
        _assertState(openId, JobEscrow.State.Funded);
        assertEq(escrow.getEscrow(openId).amount, OPEN_AMOUNT);

        uint256 contractorBefore = contractor.balance;
        vm.prank(contractor);
        escrow.withdraw(ETH);
        assertEq(contractor.balance, contractorBefore + HONEST_DUE);

        _refundAtDeadline(openId);
        assertEq(escrow.withdrawable(customer, ETH), OPEN_AMOUNT);
        uint256 customerBefore = customer.balance;
        vm.prank(customer);
        escrow.withdraw(ETH);
        assertEq(customer.balance, customerBefore + OPEN_AMOUNT);

        assertEq(address(escrow).balance, expectedLeft);
    }

    // ------------------------------------------- a hostile token re-enters on create

    function test_Create_TokenReenteringWithdrawIsBlocked() public {
        evilToken.arm(
            ReentrantToken.Hook.TransferFrom, address(evilEscrow), abi.encodeCall(JobEscrow.withdraw, (ETH)), 0, false
        );

        uint256 id = _createEvilTokenEscrow();

        _assertTokenReentryWasBlocked();
        // The outer `create` went through, and the token's 1 ether credit was not paid out.
        _assertEvilTokenEscrowFunded(id);
        assertEq(evilEscrow.withdrawable(address(evilToken), ETH), EVIL_ETH_DUE);
        assertEq(address(evilToken).balance, 0);
        assertEq(address(evilEscrow).balance, EVIL_ETH_DUE);
    }

    function test_Create_TokenReenteringCreateIsBlocked() public {
        // The token holds enough ETH for the nested `create` to succeed if it were let through.
        vm.deal(address(evilToken), 1 ether);
        uint256 countBefore = evilEscrow.escrowCount();
        evilToken.arm(
            ReentrantToken.Hook.TransferFrom,
            address(evilEscrow),
            abi.encodeCall(JobEscrow.create, (address(evilToken), ETH, 1 ether, _deadline(), JOB_ID)),
            1 ether,
            false
        );

        uint256 id = _createEvilTokenEscrow();

        _assertTokenReentryWasBlocked();
        _assertEvilTokenEscrowFunded(id);
        assertEq(id, countBefore + 1);
        assertEq(evilEscrow.escrowCount(), countBefore + 1);
        assertEq(address(evilToken).balance, 1 ether);
        assertEq(address(evilEscrow).balance, EVIL_ETH_DUE);
    }

    function test_Create_TokenReenteringWithdrawThatBubblesRevertsTheCreate() public {
        uint256 countBefore = evilEscrow.escrowCount();
        uint64 deadline = _deadline();
        evilToken.arm(
            ReentrantToken.Hook.TransferFrom, address(evilEscrow), abi.encodeCall(JobEscrow.withdraw, (ETH)), 0, true
        );

        vm.expectRevert(REENTRANT_CALL);
        vm.prank(customer);
        evilEscrow.create(contractor, address(evilToken), EVIL_TOKEN_AMOUNT, deadline, JOB_ID);

        assertEq(evilEscrow.escrowCount(), countBefore);
        assertEq(evilToken.balanceOf(customer), EVIL_TOKEN_SUPPLY);
        assertEq(evilToken.balanceOf(address(evilEscrow)), 0);
        assertEq(evilEscrow.withdrawable(address(evilToken), ETH), EVIL_ETH_DUE);
        assertEq(address(evilToken).balance, 0);
        assertEq(address(evilEscrow).balance, EVIL_ETH_DUE);
    }

    // ----------------------------------------- a hostile token re-enters on withdraw

    function test_Withdraw_TokenReenteringWithdrawIsBlocked() public {
        _creditContractorWithEvilTokens();
        evilToken.arm(
            ReentrantToken.Hook.Transfer, address(evilEscrow), abi.encodeCall(JobEscrow.withdraw, (ETH)), 0, false
        );

        vm.prank(contractor);
        evilEscrow.withdraw(address(evilToken));

        _assertTokenReentryWasBlocked();
        // The contractor was paid once, and the token's 1 ether credit was not paid out.
        assertEq(evilToken.balanceOf(contractor), EVIL_TOKEN_AMOUNT);
        assertEq(evilToken.balanceOf(address(evilEscrow)), 0);
        assertEq(evilEscrow.withdrawable(contractor, address(evilToken)), 0);
        assertEq(evilEscrow.withdrawable(address(evilToken), ETH), EVIL_ETH_DUE);
        assertEq(address(evilToken).balance, 0);
        assertEq(address(evilEscrow).balance, EVIL_ETH_DUE);
    }

    function test_Withdraw_TokenReenteringCreateIsBlocked() public {
        _creditContractorWithEvilTokens();
        vm.deal(address(evilToken), 1 ether);
        uint256 countBefore = evilEscrow.escrowCount();
        evilToken.arm(
            ReentrantToken.Hook.Transfer,
            address(evilEscrow),
            abi.encodeCall(JobEscrow.create, (address(evilToken), ETH, 1 ether, _deadline(), JOB_ID)),
            1 ether,
            false
        );

        vm.prank(contractor);
        evilEscrow.withdraw(address(evilToken));

        _assertTokenReentryWasBlocked();
        assertEq(evilEscrow.escrowCount(), countBefore);
        assertEq(evilToken.balanceOf(contractor), EVIL_TOKEN_AMOUNT);
        assertEq(evilToken.balanceOf(address(evilEscrow)), 0);
        assertEq(address(evilToken).balance, 1 ether);
        assertEq(address(evilEscrow).balance, EVIL_ETH_DUE);
    }

    function test_Withdraw_TokenReenteringWithdrawThatBubblesRevertsTheWithdraw() public {
        _creditContractorWithEvilTokens();
        evilToken.arm(
            ReentrantToken.Hook.Transfer, address(evilEscrow), abi.encodeCall(JobEscrow.withdraw, (ETH)), 0, true
        );

        vm.expectRevert(REENTRANT_CALL);
        vm.prank(contractor);
        evilEscrow.withdraw(address(evilToken));

        // Nothing moved: both credits are intact.
        assertEq(evilToken.balanceOf(contractor), 0);
        assertEq(evilToken.balanceOf(address(evilEscrow)), EVIL_TOKEN_AMOUNT);
        assertEq(evilEscrow.withdrawable(contractor, address(evilToken)), EVIL_TOKEN_AMOUNT);
        assertEq(evilEscrow.withdrawable(address(evilToken), ETH), EVIL_ETH_DUE);
        assertEq(address(evilToken).balance, 0);
        assertEq(address(evilEscrow).balance, EVIL_ETH_DUE);
    }

    function _createEvilTokenEscrow() internal returns (uint256 id) {
        uint64 deadline = _deadline();
        vm.prank(customer);
        id = evilEscrow.create(contractor, address(evilToken), EVIL_TOKEN_AMOUNT, deadline, JOB_ID);
    }

    /// @dev Runs a token escrow to Released while the token is not armed.
    function _creditContractorWithEvilTokens() internal {
        uint256 id = _createEvilTokenEscrow();
        vm.prank(customer);
        evilEscrow.confirm(id);
        vm.prank(contractor);
        evilEscrow.release(id);
        assertEq(evilToken.reentryCount(), 0);
        assertEq(evilEscrow.withdrawable(contractor, address(evilToken)), EVIL_TOKEN_AMOUNT);
    }

    function _assertEvilTokenEscrowFunded(uint256 id) internal view {
        JobEscrow.Escrow memory e = evilEscrow.getEscrow(id);
        assertEq(uint256(e.state), uint256(JobEscrow.State.Funded));
        assertEq(e.amount, EVIL_TOKEN_AMOUNT);
        assertEq(evilToken.balanceOf(address(evilEscrow)), EVIL_TOKEN_AMOUNT);
        assertEq(evilToken.balanceOf(customer), EVIL_TOKEN_SUPPLY - EVIL_TOKEN_AMOUNT);
    }

    function _assertTokenReentryWasBlocked() internal view {
        assertEq(evilToken.reentryCount(), 1);
        assertFalse(evilToken.reentrySucceeded());
        assertEq(evilToken.reentryRevertData(), abi.encodeWithSelector(REENTRANT_CALL));
    }
}
