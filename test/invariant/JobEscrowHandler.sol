// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";
import {console} from "forge-std/console.sol";
import {FixwellTestToken} from "../../src/FixwellTestToken.sol";
import {JobEscrow} from "../../src/JobEscrow.sol";

/// @dev Drives JobEscrow from a small fixed set of actors and keeps the ghost state the
/// invariants are checked against. That state is built only from what the handler itself did,
/// never read back from the escrow.
///
/// The ordinary actions make valid calls only; one with nothing to act on returns early and
/// counts a skip. The probes attempt any move, legal or not, and note every outcome that
/// differs from what the ghost state says it must be.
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
        Warp,
        Probe,
        ProbeParty,
        ProbeWithdraw
    }

    /// @dev What a probe attempts.
    enum Move {
        Confirm,
        Release,
        Refund,
        Dispute,
        Resolve,
        Withdraw
    }

    /// @dev A probe whose outcome differed from the prediction. `id` is 0 for a withdrawal.
    struct Mismatch {
        uint256 id;
        Move move;
        address caller;
        bool succeeded;
    }

    /// @dev What was fixed at creation, and the state the handler's own moves have led to.
    struct Record {
        address customer;
        address contractor;
        address asset;
        uint256 amount;
        uint64 deadline;
        bytes32 jobId;
        JobEscrow.State state;
    }

    address internal constant ETH = address(0);
    uint256 internal constant ACTORS = 5;
    uint256 internal constant MAX_ETH_AMOUNT = 100 ether;
    uint256 internal constant MAX_WARP = 30 days;
    uint256 internal constant FULL_BPS = 10_000;
    /// @dev The first five of `Move`: everything but `Withdraw` acts on an escrow.
    uint256 internal constant ESCROW_MOVES = 5;

    FixwellTestToken internal immutable token;
    JobEscrow internal immutable escrow;
    address internal immutable arbiter;

    /// @dev Never a party to any escrow. Only the probes call as it.
    address public immutable stranger;

    address[] internal _actors;
    Record[] internal _records;

    /// @dev The handler's own clock: a `vm.warp` is not relied on to outlive its call.
    uint256 internal currentTime;

    mapping(address asset => uint256) public deposited;
    mapping(address asset => uint256) public withdrawn;
    mapping(Action => uint256) public calls;
    mapping(Action => uint256) public skips;
    /// @dev What the ledger must owe each account.
    mapping(address account => mapping(address asset => uint256)) public credit;

    /// @dev Probes of escrow moves and of withdrawals, keyed by whether success was expected.
    mapping(bool expected => uint256) public moveProbes;
    mapping(bool expected => uint256) public withdrawProbes;
    uint256 public mismatchCount;
    Mismatch internal _firstMismatch;

    constructor(JobEscrow escrow_, FixwellTestToken token_, address arbiter_) {
        escrow = escrow_;
        token = token_;
        arbiter = arbiter_;
        currentTime = vm.getBlockTimestamp();
        stranger = makeAddr("prober");
        for (uint256 i = 0; i < ACTORS; i++) {
            _actors.push(makeAddr(string.concat("actor", vm.toString(i))));
        }
    }

    modifier action(Action a) {
        vm.warp(currentTime);
        calls[a]++;
        _;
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
        _apply(id, Move.Confirm, 0);
    }

    function release(uint256 seed) external action(Action.Release) {
        uint256 id = _pick(JobEscrow.State.Confirmed, seed);
        if (id == 0) return _skip(Action.Release);

        vm.prank(_records[id - 1].contractor);
        escrow.release(id);
        _apply(id, Move.Release, 0);
    }

    function refund(uint256 seed, uint256 late) external action(Action.Refund) {
        uint256 id = _pick(JobEscrow.State.Funded, seed);
        if (id == 0) return _skip(Action.Refund);

        uint256 deadline = _records[id - 1].deadline;
        if (currentTime < deadline) _warpTo(deadline + bound(late, 0, MAX_WARP));

        vm.prank(_records[id - 1].customer);
        escrow.refund(id);
        _apply(id, Move.Refund, 0);
    }

    function dispute(uint256 seed, bool byContractor) external action(Action.Dispute) {
        uint256 id = _pick(JobEscrow.State.Funded, seed);
        if (id == 0) return _skip(Action.Dispute);

        Record storage r = _records[id - 1];
        vm.prank(byContractor ? r.contractor : r.customer);
        escrow.dispute(id);
        _apply(id, Move.Dispute, 0);
    }

    function resolve(uint256 seed, uint256 contractorBps) external action(Action.Resolve) {
        uint256 id = _pick(JobEscrow.State.Disputed, seed);
        if (id == 0) return _skip(Action.Resolve);

        contractorBps = bound(contractorBps, 0, FULL_BPS);
        vm.prank(arbiter);
        escrow.resolve(id, contractorBps);
        _apply(id, Move.Resolve, contractorBps);
    }

    function withdrawEth(uint256 seed) external action(Action.WithdrawEth) {
        address account = _pickCreditor(ETH, seed);
        if (account == address(0)) return _skip(Action.WithdrawEth);

        uint256 before = _balance(account, ETH);
        vm.prank(account);
        escrow.withdraw(ETH);
        _applyWithdraw(account, ETH, before);
    }

    function withdrawToken(uint256 seed) external action(Action.WithdrawToken) {
        address account = _pickCreditor(address(token), seed);
        if (account == address(0)) return _skip(Action.WithdrawToken);

        uint256 before = _balance(account, address(token));
        vm.prank(account);
        escrow.withdraw(address(token));
        _applyWithdraw(account, address(token), before);
    }

    function warp(uint256 jump) external action(Action.Warp) {
        _warpTo(currentTime + bound(jump, 1, MAX_WARP));
    }

    // ----------------------------------------------------------------------- probes

    /// @dev Any move on any id, including the two that do not exist, by anyone. No warp.
    function probe(uint256 idSeed, uint256 moveSeed, uint256 callerSeed, uint256 contractorBps)
        external
        action(Action.Probe)
    {
        uint256 id = bound(idSeed, 0, _records.length + 1);
        _probe(id, Move(moveSeed % ESCROW_MOVES), _anyCaller(callerSeed), contractorBps);
    }

    /// @dev The near misses a uniform probe rarely reaches, and enough allowed moves to show
    /// they still work: an existing escrow (half the time an unsettled one), half the time with
    /// a move that suits its state, called by whoever may make that move or by a party or the
    /// arbiter at random. No warp.
    function probeParty(uint256 idSeed, uint256 moveSeed, uint256 callerSeed, uint256 contractorBps)
        external
        action(Action.ProbeParty)
    {
        if (_records.length == 0) return _skip(Action.ProbeParty);
        uint256 id = bound(idSeed, 1, _records.length);
        if (idSeed % 2 == 0) id = _pickUnsettled(idSeed >> 1, id);
        Record storage r = _records[id - 1];

        Move move = Move(moveSeed % ESCROW_MOVES);
        if ((moveSeed >> 8) % 2 == 0) move = _suitedMove(r.state, moveSeed >> 16, move);

        address[3] memory callers = [r.customer, r.contractor, arbiter];
        address caller = callers[callerSeed % 3];
        if ((callerSeed >> 8) % 2 == 0) {
            if (move == Move.Release) caller = r.contractor;
            else if (move == Move.Resolve) caller = arbiter;
            else if (move != Move.Dispute) caller = r.customer;
        }
        _probe(id, move, caller, contractorBps);
    }

    /// @dev Anyone withdrawing either asset, half the time someone who is owed it if there is
    /// one: it must work exactly when something is owed.
    function probeWithdraw(uint256 callerSeed, bool isEth) external action(Action.ProbeWithdraw) {
        address caller = _anyCaller(callerSeed);
        address asset = isEth ? ETH : address(token);
        if ((callerSeed >> 8) % 2 == 0) {
            address creditor = _pickCreditor(asset, callerSeed >> 16);
            if (creditor != address(0)) caller = creditor;
        }
        bool expected = credit[caller][asset] != 0;
        withdrawProbes[expected]++;

        uint256 before = _balance(caller, asset);
        vm.prank(caller);
        (bool succeeded,) = address(escrow).call(abi.encodeCall(JobEscrow.withdraw, (asset)));

        if (succeeded != expected) _noteMismatch(0, Move.Withdraw, caller, succeeded);
        else if (succeeded) _applyWithdraw(caller, asset, before);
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

    function firstMismatch() external view returns (Mismatch memory) {
        return _firstMismatch;
    }

    function logSummary() external view {
        string[13] memory names = [
            "createEth",
            "createToken",
            "confirm",
            "release",
            "refund",
            "dispute",
            "resolve",
            "withdrawEth",
            "withdrawToken",
            "warp",
            "probe",
            "probeParty",
            "probeWithdraw"
        ];
        console.log("action: calls / skips (last run)");
        for (uint256 i = 0; i < names.length; i++) {
            Action a = Action(i);
            console.log("  %s: %d / %d", names[i], calls[a], skips[a]);
        }
        _logProbes("move probes", moveProbes[true], moveProbes[false]);
        _logProbes("withdraw probes", withdrawProbes[true], withdrawProbes[false]);
        console.log("probe mismatches: %d", mismatchCount);
    }

    // ---------------------------------------------------------------------- helpers

    function _logProbes(string memory label, uint256 successes, uint256 reverts) internal pure {
        console.log("%s: %d attempts", label, successes + reverts);
        console.log("  expected success / expected revert: %d / %d", successes, reverts);
    }

    function _actor(uint256 seed) internal view returns (address) {
        return _actors[seed % ACTORS];
    }

    function _boundDeadline(uint256 duration) internal view returns (uint64) {
        // forge-lint: disable-next-line(unsafe-typecast)
        // Half the deadlines are near, so runs also reach refunds that are already open.
        uint256 longest = duration % 2 == 0 ? MAX_WARP : escrow.MAX_DURATION();
        return uint64(currentTime + bound(duration, 1, longest));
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
        _records.push(Record(customer, contractor, asset, amount, deadline, jobId, JobEscrow.State.Funded));
    }

    /// @dev One of the actors, the arbiter or the stranger.
    function _anyCaller(uint256 seed) internal view returns (address) {
        uint256 i = seed % (ACTORS + 2);
        if (i < ACTORS) return _actors[i];
        return i == ACTORS ? arbiter : stranger;
    }

    /// @dev A move that is made from `state`, or `fallback_` when the state is final.
    function _suitedMove(JobEscrow.State state, uint256 seed, Move fallback_) internal pure returns (Move) {
        if (state == JobEscrow.State.Confirmed) return Move.Release;
        if (state == JobEscrow.State.Disputed) return Move.Resolve;
        if (state != JobEscrow.State.Funded) return fallback_;
        Move[3] memory fromFunded = [Move.Confirm, Move.Refund, Move.Dispute];
        return fromFunded[seed % 3];
    }

    /// @dev The id of one escrow not yet settled, or `fallback_` when all are.
    function _pickUnsettled(uint256 seed, uint256 fallback_) internal view returns (uint256) {
        uint256[] memory ids = new uint256[](_records.length);
        uint256 found;
        for (uint256 id = 1; id <= _records.length; id++) {
            JobEscrow.State state = _records[id - 1].state;
            if (
                state == JobEscrow.State.Funded || state == JobEscrow.State.Confirmed
                    || state == JobEscrow.State.Disputed
            ) ids[found++] = id;
        }
        return found == 0 ? fallback_ : ids[seed % found];
    }

    /// @dev Whether the rules of the state machine let `caller` make `move` on `id` now.
    function _allowed(uint256 id, Move move, address caller, uint256 contractorBps) internal view returns (bool) {
        if (id == 0 || id > _records.length) return false;
        Record storage r = _records[id - 1];

        if (move == Move.Confirm) return caller == r.customer && r.state == JobEscrow.State.Funded;
        if (move == Move.Release) return caller == r.contractor && r.state == JobEscrow.State.Confirmed;
        if (move == Move.Refund) {
            // forge-lint: disable-next-line(block-timestamp)
            return caller == r.customer && r.state == JobEscrow.State.Funded && vm.getBlockTimestamp() >= r.deadline;
        }
        if (move == Move.Dispute) {
            return (caller == r.customer || caller == r.contractor) && r.state == JobEscrow.State.Funded;
        }
        return caller == arbiter && r.state == JobEscrow.State.Disputed && contractorBps <= FULL_BPS;
    }

    function _probe(uint256 id, Move move, address caller, uint256 bpsSeed) internal {
        // One split in eight is above 100%, which `resolve` must refuse.
        uint256 contractorBps =
            bpsSeed % 8 == 7 ? bound(bpsSeed, FULL_BPS + 1, type(uint256).max) : bound(bpsSeed, 0, FULL_BPS);

        bytes memory data;
        if (move == Move.Confirm) data = abi.encodeCall(JobEscrow.confirm, (id));
        else if (move == Move.Release) data = abi.encodeCall(JobEscrow.release, (id));
        else if (move == Move.Refund) data = abi.encodeCall(JobEscrow.refund, (id));
        else if (move == Move.Dispute) data = abi.encodeCall(JobEscrow.dispute, (id));
        else data = abi.encodeCall(JobEscrow.resolve, (id, contractorBps));

        bool expected = _allowed(id, move, caller, contractorBps);
        moveProbes[expected]++;

        vm.prank(caller);
        (bool succeeded,) = address(escrow).call(data);

        if (succeeded != expected) _noteMismatch(id, move, caller, succeeded);
        else if (succeeded) _apply(id, move, contractorBps);
    }

    function _noteMismatch(uint256 id, Move move, address caller, bool succeeded) internal {
        if (mismatchCount++ == 0) _firstMismatch = Mismatch(id, move, caller, succeeded);
    }

    /// @dev Records a move that went through: the new state and whom the ledger now owes.
    function _apply(uint256 id, Move move, uint256 contractorBps) internal {
        Record storage r = _records[id - 1];
        if (move == Move.Confirm) {
            r.state = JobEscrow.State.Confirmed;
        } else if (move == Move.Release) {
            r.state = JobEscrow.State.Released;
            credit[r.contractor][r.asset] += r.amount;
        } else if (move == Move.Refund) {
            r.state = JobEscrow.State.Refunded;
            credit[r.customer][r.asset] += r.amount;
        } else if (move == Move.Dispute) {
            r.state = JobEscrow.State.Disputed;
        } else {
            r.state = JobEscrow.State.Resolved;
            // Cannot overflow at the amounts the handler deposits.
            uint256 toContractor = r.amount * contractorBps / FULL_BPS;
            credit[r.contractor][r.asset] += toContractor;
            credit[r.customer][r.asset] += r.amount - toContractor;
        }
    }

    function _applyWithdraw(address account, address asset, uint256 balanceBefore) internal {
        withdrawn[asset] += _balance(account, asset) - balanceBefore;
        credit[account][asset] = 0;
    }

    function _balance(address account, address asset) internal view returns (uint256) {
        return asset == ETH ? account.balance : token.balanceOf(account);
    }

    /// @dev The id of one escrow currently in `state`, or 0 when there is none.
    function _pick(JobEscrow.State state, uint256 seed) internal view returns (uint256) {
        uint256[] memory ids = new uint256[](_records.length);
        uint256 found;
        for (uint256 id = 1; id <= _records.length; id++) {
            if (_records[id - 1].state == state) ids[found++] = id;
        }
        return found == 0 ? 0 : ids[seed % found];
    }

    /// @dev One actor the ledger owes `asset` to, or `address(0)` when there is none.
    function _pickCreditor(address asset, uint256 seed) internal view returns (address) {
        for (uint256 i = 0; i < ACTORS; i++) {
            address account = _actor(seed % ACTORS + i);
            if (credit[account][asset] != 0) return account;
        }
        return address(0);
    }
}
