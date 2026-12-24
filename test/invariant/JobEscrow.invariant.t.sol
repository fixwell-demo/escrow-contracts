// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {JobEscrow} from "../../src/JobEscrow.sol";
import {JobEscrowBase} from "../utils/JobEscrowBase.sol";
import {JobEscrowHandler} from "./JobEscrowHandler.sol";

/// @dev Stateful fuzzing. The handler's ordinary actions only make valid calls and its probes
/// catch the reverts they provoke, so any handler call that reverts is a failure.
/// forge-config: default.invariant.fail-on-revert = true
/// forge-config: ci.invariant.fail-on-revert = true
contract JobEscrowInvariantTest is JobEscrowBase {
    JobEscrowHandler internal handler;

    function setUp() public override {
        super.setUp();
        handler = new JobEscrowHandler(escrow, token, arbiter);

        bytes4[] memory selectors = new bytes4[](17);
        selectors[0] = JobEscrowHandler.createEth.selector;
        selectors[1] = JobEscrowHandler.createToken.selector;
        selectors[2] = JobEscrowHandler.confirm.selector;
        selectors[3] = JobEscrowHandler.release.selector;
        selectors[4] = JobEscrowHandler.refund.selector;
        selectors[5] = JobEscrowHandler.dispute.selector;
        selectors[6] = JobEscrowHandler.resolve.selector;
        selectors[7] = JobEscrowHandler.withdrawEth.selector;
        selectors[8] = JobEscrowHandler.withdrawToken.selector;
        selectors[9] = JobEscrowHandler.warp.selector;
        selectors[10] = JobEscrowHandler.probe.selector;
        selectors[11] = JobEscrowHandler.probeParty.selector;
        selectors[12] = JobEscrowHandler.probeWithdraw.selector;
        // A selector listed again is drawn more often: a run needs more probes than one in
        // thirteen calls to reach illegal moves from every state.
        selectors[13] = JobEscrowHandler.probe.selector;
        selectors[14] = JobEscrowHandler.probe.selector;
        selectors[15] = JobEscrowHandler.probeParty.selector;
        selectors[16] = JobEscrowHandler.probeParty.selector;

        targetContract(address(handler));
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
    }

    function afterInvariant() public view {
        handler.logSummary();
    }

    /// @dev What the contract still owes in `asset`: open escrows plus unpaid credits.
    function _owed(address asset) internal view returns (uint256 total) {
        uint256 count = handler.createdCount();
        for (uint256 id = 1; id <= count; id++) {
            JobEscrow.Escrow memory e = escrow.getEscrow(id);
            bool open = e.state == JobEscrow.State.Funded || e.state == JobEscrow.State.Confirmed
                || e.state == JobEscrow.State.Disputed;
            if (open && e.asset == asset) total += e.amount;
        }
        address[] memory actors = handler.actors();
        for (uint256 i = 0; i < actors.length; i++) {
            total += escrow.withdrawable(actors[i], asset);
        }
    }

    /// @notice Every wei held is owed to an open escrow or an actor's credit, and vice versa.
    function invariant_EthBalanceEqualsOpenEscrowsPlusCredits() public view {
        assertEq(address(escrow).balance, _owed(ETH));
    }

    /// @notice Every token unit held is owed to an open escrow or an actor's credit, and vice versa.
    function invariant_TokenBalanceEqualsOpenEscrowsPlusCredits() public view {
        assertEq(token.balanceOf(address(escrow)), _owed(address(token)));
    }

    /// @notice Nothing enters except through `create` and nothing leaves except through `withdraw`.
    function invariant_BalancesEqualDepositsMinusWithdrawals() public view {
        assertEq(address(escrow).balance, handler.deposited(ETH) - handler.withdrawn(ETH), "ETH");
        assertEq(
            token.balanceOf(address(escrow)),
            handler.deposited(address(token)) - handler.withdrawn(address(token)),
            "token"
        );
    }

    /// @notice Ids are dense from 1 to `escrowCount`, and nothing exists outside that range.
    function invariant_EscrowIdsAreDense() public {
        uint256 count = escrow.escrowCount();
        assertEq(count, handler.createdCount());
        for (uint256 id = 1; id <= count; id++) {
            assertNotEq(uint256(escrow.getEscrow(id).state), uint256(JobEscrow.State.None));
        }

        vm.expectRevert(_notFound(0));
        escrow.getEscrow(0);
        vm.expectRevert(_notFound(count + 1));
        escrow.getEscrow(count + 1);
    }

    /// @notice Nobody can rewrite who is paid, how much, in what, by when or for which job.
    function invariant_CreationFieldsNeverChange() public view {
        uint256 count = handler.createdCount();
        for (uint256 id = 1; id <= count; id++) {
            JobEscrow.Escrow memory e = escrow.getEscrow(id);
            JobEscrowHandler.Record memory r = handler.record(id);
            assertEq(e.customer, r.customer, "customer");
            assertEq(e.contractor, r.contractor, "contractor");
            assertEq(e.asset, r.asset, "asset");
            assertEq(e.amount, r.amount, "amount");
            assertEq(e.deadline, r.deadline, "deadline");
            assertEq(e.jobId, r.jobId, "jobId");
        }
    }

    /// @notice An escrow the handler has settled still reads as that same final state.
    function invariant_FinalStatesAreFinal() public view {
        uint256 count = handler.createdCount();
        for (uint256 id = 1; id <= count; id++) {
            JobEscrow.State settled = handler.record(id).state;
            bool isFinal = settled == JobEscrow.State.Released || settled == JobEscrow.State.Refunded
                || settled == JobEscrow.State.Resolved;
            if (isFinal) _assertState(id, settled);
        }
    }

    /// @notice The arbiter, the probing stranger, the handler, the escrow and the token have no
    /// credit in either asset.
    function invariant_NoCreditOutsideTheActors() public view {
        address[5] memory outsiders = [arbiter, handler.stranger(), address(handler), address(escrow), address(token)];
        for (uint256 i = 0; i < outsiders.length; i++) {
            assertEq(escrow.withdrawable(outsiders[i], ETH), 0, "ETH credit");
            assertEq(escrow.withdrawable(outsiders[i], address(token)), 0, "token credit");
        }
    }

    /// @notice Each actor's credit in each asset is what its releases, refunds and resolved
    /// shares add up to since its last withdrawal.
    function invariant_CreditsMatchTheRecord() public view {
        address[] memory actors = handler.actors();
        for (uint256 i = 0; i < actors.length; i++) {
            address a = actors[i];
            assertEq(escrow.withdrawable(a, ETH), handler.credit(a, ETH), "ETH credit");
            assertEq(escrow.withdrawable(a, address(token)), handler.credit(a, address(token)), "token credit");
        }
    }

    /// @notice Every probed move or withdrawal succeeded if the rules allow it and reverted if
    /// they do not.
    function invariant_ProbesMatchTheRecord() public {
        if (handler.mismatchCount() == 0) return;
        JobEscrowHandler.Mismatch memory m = handler.firstMismatch();
        fail(
            string.concat(
                m.succeeded ? "illegal move succeeded: " : "legal move reverted: ",
                "id ",
                vm.toString(m.id),
                ", move ",
                vm.toString(uint256(m.move)),
                ", caller ",
                vm.toString(m.caller)
            )
        );
    }
}
