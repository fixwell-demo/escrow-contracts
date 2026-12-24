// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";
import {console} from "forge-std/console.sol";
import {FixwellTestToken} from "../../src/FixwellTestToken.sol";
import {JobEscrow} from "../../src/JobEscrow.sol";

/// @dev Drives JobEscrow with valid calls only, from a small fixed set of actors, and keeps
/// the ghost state the invariants are checked against. An action with nothing to act on
/// returns early and counts a skip.
contract JobEscrowHandler is Test {
    enum Action {
        CreateEth,
        CreateToken,
        Confirm,
        Release,
        Refund,
        Dispute,
        Resolve,
        WithdrawEth,
        WithdrawToken,
        Warp
    }

    /// @dev What was fixed at creation, and the final state once one has been seen.
    struct Record {
        address customer;
        address contractor;
        address asset;
        uint256 amount;
        uint64 deadline;
        bytes32 jobId;
        JobEscrow.State finalState;
    }

    address internal constant ETH = address(0);
    uint256 internal constant ACTORS = 5;
    uint256 internal constant MAX_ETH_AMOUNT = 100 ether;
    uint256 internal constant MAX_WARP = 30 days;

    FixwellTestToken internal immutable token;
    JobEscrow internal immutable escrow;
    address internal immutable arbiter;

    address[] internal _actors;
    Record[] internal _records;

    /// @dev The handler's own clock: a `vm.warp` is not relied on to outlive its call.
    uint256 internal currentTime;

    mapping(address asset => uint256) public deposited;
    mapping(address asset => uint256) public withdrawn;
    mapping(Action => uint256) public calls;
    mapping(Action => uint256) public skips;

    constructor(JobEscrow escrow_, FixwellTestToken token_, address arbiter_) {
        escrow = escrow_;
        token = token_;
        arbiter = arbiter_;
        currentTime = vm.getBlockTimestamp();
        for (uint256 i = 0; i < ACTORS; i++) {
            _actors.push(makeAddr(string.concat("actor", vm.toString(i))));
        }
    }

    modifier action(Action a) {
        vm.warp(currentTime);
        calls[a]++;
        _;
        _noteFinalStates();
    }

    // ---------------------------------------------------------------------- actions

    function createEth(uint256 customerSeed, uint256 contractorSeed, uint256 amount, uint256 duration, bytes32 jobId)
        external
        action(Action.CreateEth)
    {
        address customer = _actor(customerSeed);
        address contractor = _actor(contractorSeed);
        amount = bound(amount, 1, MAX_ETH_AMOUNT);
        uint64 deadline = _boundDeadline(duration);

        vm.deal(customer, customer.balance + amount);
        vm.prank(customer);
        escrow.create{value: amount}(contractor, ETH, amount, deadline, jobId);

        _record(customer, contractor, ETH, amount, deadline, jobId);
    }

    function createToken(uint256 customerSeed, uint256 contractorSeed, uint256 amount, uint256 duration, bytes32 jobId)
        external
        action(Action.CreateToken)
    {
        address customer = _actor(customerSeed);
        address contractor = _actor(contractorSeed);
        amount = bound(amount, 1, token.FAUCET_MAX());
        uint64 deadline = _boundDeadline(duration);

        token.mint(customer, amount);
        vm.startPrank(customer);
        token.approve(address(escrow), amount);
        escrow.create(contractor, address(token), amount, deadline, jobId);
        vm.stopPrank();

        _record(customer, contractor, address(token), amount, deadline, jobId);
    }

    function confirm(uint256 seed) external action(Action.Confirm) {
        uint256 id = _pick(JobEscrow.State.Funded, seed);
        if (id == 0) return _skip(Action.Confirm);

        vm.prank(_records[id - 1].customer);
        escrow.confirm(id);
    }

    function release(uint256 seed) external action(Action.Release) {
        uint256 id = _pick(JobEscrow.State.Confirmed, seed);
        if (id == 0) return _skip(Action.Release);

        vm.prank(_records[id - 1].contractor);
        escrow.release(id);
    }

    function refund(uint256 seed, uint256 late) external action(Action.Refund) {
        uint256 id = _pick(JobEscrow.State.Funded, seed);
        if (id == 0) return _skip(Action.Refund);

        uint256 deadline = _records[id - 1].deadline;
        if (currentTime < deadline) _warpTo(deadline + bound(late, 0, MAX_WARP));

        vm.prank(_records[id - 1].customer);
        escrow.refund(id);
    }

    function dispute(uint256 seed, bool byContractor) external action(Action.Dispute) {
        uint256 id = _pick(JobEscrow.State.Funded, seed);
        if (id == 0) return _skip(Action.Dispute);

        Record storage r = _records[id - 1];
        vm.prank(byContractor ? r.contractor : r.customer);
        escrow.dispute(id);
    }

    function resolve(uint256 seed, uint256 contractorBps) external action(Action.Resolve) {
        uint256 id = _pick(JobEscrow.State.Disputed, seed);
        if (id == 0) return _skip(Action.Resolve);

        contractorBps = bound(contractorBps, 0, escrow.BPS());
        vm.prank(arbiter);
        escrow.resolve(id, contractorBps);
    }

    function withdrawEth(uint256 seed) external action(Action.WithdrawEth) {
        address account = _pickCreditor(ETH, seed);
        if (account == address(0)) return _skip(Action.WithdrawEth);

        uint256 before = account.balance;
        vm.prank(account);
        escrow.withdraw(ETH);
        withdrawn[ETH] += account.balance - before;
    }

    function withdrawToken(uint256 seed) external action(Action.WithdrawToken) {
        address account = _pickCreditor(address(token), seed);
        if (account == address(0)) return _skip(Action.WithdrawToken);

        uint256 before = token.balanceOf(account);
        vm.prank(account);
        escrow.withdraw(address(token));
        withdrawn[address(token)] += token.balanceOf(account) - before;
    }

    function warp(uint256 jump) external action(Action.Warp) {
        _warpTo(currentTime + bound(jump, 1, MAX_WARP));
    }

    // ------------------------------------------------------------------------ views

    function actors() external view returns (address[] memory) {
        return _actors;
    }

    function createdCount() external view returns (uint256) {
        return _records.length;
    }

    function record(uint256 id) external view returns (Record memory) {
        return _records[id - 1];
    }

    function logSummary() external view {
        string[10] memory names = [
            "createEth",
            "createToken",
            "confirm",
            "release",
            "refund",
            "dispute",
            "resolve",
            "withdrawEth",
            "withdrawToken",
            "warp"
        ];
        console.log("action: calls / skips (last run)");
        for (uint256 i = 0; i < names.length; i++) {
            Action a = Action(i);
            console.log("  %s: %d / %d", names[i], calls[a], skips[a]);
        }
    }

    // ---------------------------------------------------------------------- helpers

    function _actor(uint256 seed) internal view returns (address) {
        return _actors[seed % ACTORS];
    }

    function _boundDeadline(uint256 duration) internal view returns (uint64) {
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint64(currentTime + bound(duration, 1, escrow.MAX_DURATION()));
    }

    function _warpTo(uint256 time) internal {
        currentTime = time;
        vm.warp(time);
    }

    function _skip(Action a) internal {
        skips[a]++;
    }

    function _record(
        address customer,
        address contractor,
        address asset,
        uint256 amount,
        uint64 deadline,
        bytes32 jobId
    ) internal {
        deposited[asset] += amount;
        _records.push(Record(customer, contractor, asset, amount, deadline, jobId, JobEscrow.State.None));
    }

    /// @dev The id of one escrow currently in `state`, or 0 when there is none.
    function _pick(JobEscrow.State state, uint256 seed) internal view returns (uint256) {
        uint256[] memory ids = new uint256[](_records.length);
        uint256 found;
        for (uint256 id = 1; id <= _records.length; id++) {
            if (escrow.getEscrow(id).state == state) ids[found++] = id;
        }
        return found == 0 ? 0 : ids[seed % found];
    }

    /// @dev One actor the ledger owes `asset` to, or `address(0)` when there is none.
    function _pickCreditor(address asset, uint256 seed) internal view returns (address) {
        for (uint256 i = 0; i < ACTORS; i++) {
            address account = _actor(seed % ACTORS + i);
            if (escrow.withdrawable(account, asset) != 0) return account;
        }
        return address(0);
    }

    /// @dev Remembers the first final state each escrow is seen in.
    function _noteFinalStates() internal {
        for (uint256 id = 1; id <= _records.length; id++) {
            if (_records[id - 1].finalState != JobEscrow.State.None) continue;
            JobEscrow.State state = escrow.getEscrow(id).state;
            if (
                state == JobEscrow.State.Released || state == JobEscrow.State.Refunded
                    || state == JobEscrow.State.Resolved
            ) {
                _records[id - 1].finalState = state;
            }
        }
    }
}
