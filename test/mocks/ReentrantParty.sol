// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {JobEscrow} from "../../src/JobEscrow.sol";

/// @dev Test double: an escrow party whose `receive()` calls back into the escrow
/// while the escrow is paying it. Tests act as this contract with `vm.prank`.
contract ReentrantParty {
    enum Mode {
        None,
        // Re-enter `withdraw(ETH)` and let the inner revert bubble out of `receive()`.
        WithdrawBubble,
        // Re-enter `withdraw(ETH)` and swallow the inner revert.
        WithdrawSwallow,
        // Re-enter with the armed calldata and value, swallowing any revert.
        Call,
        // Refuse the payment.
        Reject
    }

    JobEscrow public immutable escrow;

    Mode public mode;
    bytes public armedCall;
    uint256 public armedValue;

    uint256 public reentryCount;
    bool public reentrySucceeded;
    bytes public reentryRevertData;

    error PaymentRejected();

    constructor(JobEscrow escrow_) {
        escrow = escrow_;
    }

    function arm(Mode mode_) external {
        mode = mode_;
    }

    function armCall(bytes calldata callData, uint256 value) external {
        mode = Mode.Call;
        armedCall = callData;
        armedValue = value;
    }

    receive() external payable {
        Mode current = mode;
        if (current == Mode.None) return;
        if (current == Mode.Reject) revert PaymentRejected();

        // One attempt per arming, so a successful re-entry cannot loop.
        mode = Mode.None;
        ++reentryCount;

        if (current == Mode.WithdrawBubble) {
            escrow.withdraw(address(0));
            reentrySucceeded = true;
        } else if (current == Mode.WithdrawSwallow) {
            try escrow.withdraw(address(0)) {
                reentrySucceeded = true;
            } catch (bytes memory reason) {
                reentryRevertData = reason;
            }
        } else {
            (bool ok, bytes memory returned) = address(escrow).call{value: armedValue}(armedCall);
            reentrySucceeded = ok;
            if (!ok) reentryRevertData = returned;
        }
    }
}
