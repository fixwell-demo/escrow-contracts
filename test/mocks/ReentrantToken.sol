// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @dev Test double: a hostile ERC-20 that calls back into a target (the escrow)
/// from inside `transferFrom` or `transfer`, after it has moved the balances.
contract ReentrantToken is ERC20 {
    enum Hook {
        None,
        TransferFrom,
        Transfer
    }

    Hook public hook;
    address public target;
    bytes public armedCall;
    uint256 public armedValue;
    bool public bubble;

    uint256 public reentryCount;
    bool public reentrySucceeded;
    bytes public reentryRevertData;

    constructor() ERC20("Reentrant Token", "EVIL") {}

    /// @dev Accepts ETH so that a re-entrant `withdraw(ETH)` would pay out if it were not blocked.
    receive() external payable {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    /// @param bubble_ Whether a failed re-entrant call reverts the token transfer too.
    function arm(Hook hook_, address target_, bytes calldata callData, uint256 value, bool bubble_) external {
        hook = hook_;
        target = target_;
        armedCall = callData;
        armedValue = value;
        bubble = bubble_;
    }

    function transfer(address to, uint256 value) public override returns (bool) {
        super.transfer(to, value);
        _reenter(Hook.Transfer);
        return true;
    }

    function transferFrom(address from, address to, uint256 value) public override returns (bool) {
        super.transferFrom(from, to, value);
        _reenter(Hook.TransferFrom);
        return true;
    }

    function _reenter(Hook current) private {
        if (hook != current) return;

        // One attempt per arming, so a successful re-entry cannot loop.
        hook = Hook.None;
        ++reentryCount;

        (bool ok, bytes memory returned) = target.call{value: armedValue}(armedCall);
        reentrySucceeded = ok;
        if (ok) return;
        if (bubble) {
            assembly ("memory-safe") {
                revert(add(returned, 0x20), mload(returned))
            }
        }
        reentryRevertData = returned;
    }
}
