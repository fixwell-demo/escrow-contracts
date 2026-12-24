// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Address} from "@openzeppelin/contracts/utils/Address.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

/// @title Fixwell job escrow
/// @notice Holds a customer's payment for a home-repair job until the customer confirms the
/// work, the deadline passes, or an arbiter settles a dispute. Works with ETH and with one
/// ERC-20 token chosen at deployment.
///
/// TESTNET DEMO. This contract is unaudited. Never use it with real funds.
///
/// @dev State machine of one escrow (the caller allowed to make each move is in brackets):
///
/// ```
///   create       confirm                    release
///  [customer]   [customer]                [contractor]
///  ---------> Funded ---------> Confirmed -------------> Released
///               |
///               |  refund [customer, from the deadline on]
///               +--------------------------------------> Refunded
///               |
///               |  dispute [customer or contractor]        resolve [arbiter]
///               +------------------------------> Disputed ----------------> Resolved
/// ```
///
/// Released, Refunded and Resolved are final. No transition sends value: each one credits
/// the `withdrawable` ledger, and `withdraw` is the only function that pays out (pull
/// payments), so a recipient that cannot or will not receive blocks nobody but itself.
///
/// The contract is not upgradeable and has no pause, no fee and no way for any role to move
/// funds other than an arbiter splitting a disputed escrow between its two parties.
///
/// Known limitations:
/// - A disputed escrow stays locked until an account with `ARBITER_ROLE` resolves it. There
///   is no timeout on a dispute. The holder of `DEFAULT_ADMIN_ROLE` appoints the arbiters.
/// - A customer who never confirms can refund from the deadline on, so a contractor who has
///   done the work and is not confirmed must open a dispute before the deadline.
/// - A Confirmed escrow can only leave that state through `release`, called by the
///   contractor. If the contractor address cannot make that call (a mistyped address, or a
///   contract without that ability), the deposit stays locked: there is no dispute, timeout
///   or arbiter path out of Confirmed.
/// - ETH forced into the contract (it has no `receive`, but a self-destruct or a block
///   reward can still credit it) and tokens transferred to it directly belong to no ledger
///   and cannot be taken out.
contract JobEscrow is AccessControl, ReentrancyGuardTransient {
    using SafeERC20 for IERC20;

    /// @notice The stage an escrow is in. `None` means the id was never created.
    enum State {
        None,
        Funded,
        Confirmed,
        Disputed,
        Released,
        Refunded,
        Resolved
    }

    /// @notice One job's deposit.
    /// @param customer The account that paid in and may confirm, refund or dispute.
    /// @param deadline Unix time from which the customer may refund an unconfirmed job.
    /// @param state The escrow's current stage.
    /// @param contractor The account that is paid when the job is confirmed.
    /// @param asset `address(0)` for ETH, otherwise the supported token.
    /// @param amount The amount held, in wei or in the token's smallest unit.
    /// @param jobId Opaque reference to the off-chain job. Not interpreted and not unique.
    struct Escrow {
        address customer;
        uint64 deadline;
        State state;
        address contractor;
        address asset;
        uint256 amount;
        bytes32 jobId;
    }

    /// @notice Role that may resolve disputed escrows.
    bytes32 public constant ARBITER_ROLE = keccak256("ARBITER_ROLE");

    /// @notice The furthest in the future a deadline may be set at creation.
    uint256 public constant MAX_DURATION = 365 days;

    /// @notice Denominator of the arbiter's split: 10 000 basis points are the whole amount.
    uint256 public constant BPS = 10_000;

    /// @notice The one ERC-20 token this contract accepts besides ETH.
    IERC20 public immutable token;

    /// @notice The number of escrows created so far. Ids run from 1 to this value.
    uint256 public escrowCount;

    mapping(uint256 id => Escrow) private _escrows;

    /// @notice What `account` can take out with `withdraw(asset)`. `address(0)` is ETH.
    mapping(address account => mapping(address asset => uint256)) public withdrawable;

    /// @notice A customer created and funded an escrow.
    /// @param id The new escrow's id.
    /// @param customer The account that paid in.
    /// @param contractor The account that is paid when the job is confirmed.
    /// @param asset `address(0)` for ETH, otherwise the supported token.
    /// @param amount The amount now held.
    /// @param deadline Unix time from which the customer may refund.
    /// @param jobId Opaque reference to the off-chain job.
    event EscrowFunded(
        uint256 indexed id,
        address indexed customer,
        address indexed contractor,
        address asset,
        uint256 amount,
        uint64 deadline,
        bytes32 jobId
    );

    /// @notice The customer confirmed the work; the contractor may now release the payment.
    /// @param id The escrow's id.
    event EscrowConfirmed(uint256 indexed id);

    /// @notice The contractor released a confirmed escrow to its own withdrawable balance.
    /// @param id The escrow's id.
    /// @param contractor The account credited.
    /// @param amount The amount credited.
    event EscrowReleased(uint256 indexed id, address indexed contractor, uint256 amount);

    /// @notice The customer took back an unconfirmed escrow, from its deadline on.
    /// @param id The escrow's id.
    /// @param customer The account credited.
    /// @param amount The amount credited.
    event EscrowRefunded(uint256 indexed id, address indexed customer, uint256 amount);

    /// @notice A party opened a dispute; the escrow is locked until an arbiter resolves it.
    /// @param id The escrow's id.
    /// @param by The party that opened the dispute.
    event EscrowDisputed(uint256 indexed id, address indexed by);

    /// @notice An arbiter split a disputed escrow between the two parties.
    /// @param id The escrow's id.
    /// @param toContractor The amount credited to the contractor.
    /// @param toCustomer The amount credited to the customer.
    event EscrowResolved(uint256 indexed id, uint256 toContractor, uint256 toCustomer);

    /// @notice An account took out its withdrawable balance of one asset.
    /// @param account The account paid.
    /// @param asset `address(0)` for ETH, otherwise the token.
    /// @param amount The amount paid.
    event Withdrawn(address indexed account, address indexed asset, uint256 amount);

    /// @notice An address that must be set was the zero address.
    error ZeroAddress();

    /// @notice An escrow cannot be created for an amount of zero.
    error ZeroAmount();

    /// @notice `asset` is neither ETH (`address(0)`) nor the supported token.
    error UnsupportedAsset(address asset);

    /// @notice `deadline` is not in the future, or is more than `MAX_DURATION` away.
    error InvalidDeadline(uint64 deadline);

    /// @notice The value that arrived differs from the value the escrow needs: the ETH sent
    /// with the call, or the tokens the contract actually received.
    error ValueMismatch(uint256 actual, uint256 expected);

    /// @notice No escrow has this id.
    error EscrowNotFound(uint256 id);

    /// @notice The caller is not the escrow's customer.
    error NotCustomer();

    /// @notice The caller is not the escrow's contractor.
    error NotContractor();

    /// @notice The caller is neither the escrow's customer nor its contractor.
    error NotParty();

    /// @notice The escrow is in state `current`, from which this move is not allowed.
    error InvalidState(uint256 id, State current);

    /// @notice The escrow cannot be refunded before `deadline`.
    error DeadlineNotReached(uint256 id, uint64 deadline);

    /// @notice The contractor's share is above `BPS` (100%).
    error InvalidBps(uint256 contractorBps);

    /// @notice The caller has no withdrawable balance of this asset.
    error NothingToWithdraw();

    /// @param token_ The ERC-20 token accepted besides ETH. It must move exactly the amount
    /// it is asked to move; `create` rejects a transfer that delivers anything else.
    /// @param admin Receives `DEFAULT_ADMIN_ROLE`: may grant and revoke `ARBITER_ROLE`.
    /// @param arbiter Receives `ARBITER_ROLE`: may resolve disputes.
    constructor(IERC20 token_, address admin, address arbiter) {
        if (address(token_) == address(0) || admin == address(0) || arbiter == address(0)) revert ZeroAddress();
        token = token_;
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _grantRole(ARBITER_ROLE, arbiter);
    }

    /// @notice Returns an escrow by id.
    /// @param id The escrow's id.
    function getEscrow(uint256 id) external view returns (Escrow memory) {
        return _existing(id);
    }

    /// @notice Create an escrow and pay into it. The caller becomes the customer.
    /// @dev For ETH, send exactly `amount` with the call. For the token, send no ETH and
    /// approve this contract for `amount` first. The customer and the contractor may be the
    /// same address, which lets a single demo wallet walk through the whole flow.
    /// @param contractor The account that is paid when the job is confirmed.
    /// @param asset `address(0)` for ETH, otherwise the supported token.
    /// @param amount The amount to hold. Must not be zero.
    /// @param deadline Unix time from which the customer may refund while the job is
    /// unconfirmed. Must be in the future and at most `MAX_DURATION` away.
    /// @param jobId Opaque reference to the off-chain job.
    /// @return id The new escrow's id.
    function create(address contractor, address asset, uint256 amount, uint64 deadline, bytes32 jobId)
        external
        payable
        nonReentrant
        returns (uint256 id)
    {
        if (contractor == address(0)) revert ZeroAddress();
        bool isEth = asset == address(0);
        if (!isEth && asset != address(token)) revert UnsupportedAsset(asset);
        if (amount == 0) revert ZeroAmount();
        // A validator can shift the block time by a few seconds at most, which does not
        // matter for a job deadline, here or in `refund`.
        // forge-lint: disable-next-line(block-timestamp)
        if (deadline <= block.timestamp || deadline > block.timestamp + MAX_DURATION) {
            revert InvalidDeadline(deadline);
        }
        uint256 expectedValue = isEth ? amount : 0;
        if (msg.value != expectedValue) revert ValueMismatch(msg.value, expectedValue);

        id = ++escrowCount;
        _escrows[id] = Escrow({
            customer: msg.sender,
            deadline: deadline,
            state: State.Funded,
            contractor: contractor,
            asset: asset,
            amount: amount,
            jobId: jobId
        });
        emit EscrowFunded(id, msg.sender, contractor, asset, amount, deadline, jobId);

        if (!isEth) {
            // Measured, not assumed: a token that takes a fee on transfer would otherwise
            // leave this escrow backed by less than the amount recorded for it.
            uint256 balanceBefore = token.balanceOf(address(this));
            token.safeTransferFrom(msg.sender, address(this), amount);
            uint256 received = token.balanceOf(address(this)) - balanceBefore;
            if (received != amount) revert ValueMismatch(received, amount);
        }
    }

    /// @notice The customer confirms that the work is done. The contractor can then release.
    /// @dev Allowed at any time while the escrow is Funded, also after the deadline.
    /// @param id The escrow's id.
    function confirm(uint256 id) external {
        Escrow storage escrow = _existing(id);
        if (msg.sender != escrow.customer) revert NotCustomer();
        _requireState(id, escrow, State.Funded);

        escrow.state = State.Confirmed;
        emit EscrowConfirmed(id);
    }

    /// @notice The contractor moves a confirmed escrow to its own withdrawable balance.
    /// @param id The escrow's id.
    function release(uint256 id) external {
        Escrow storage escrow = _existing(id);
        if (msg.sender != escrow.contractor) revert NotContractor();
        _requireState(id, escrow, State.Confirmed);

        uint256 amount = escrow.amount;
        escrow.state = State.Released;
        withdrawable[msg.sender][escrow.asset] += amount;
        emit EscrowReleased(id, msg.sender, amount);
    }

    /// @notice The customer takes back an escrow that was not confirmed by its deadline.
    /// @param id The escrow's id.
    function refund(uint256 id) external {
        Escrow storage escrow = _existing(id);
        if (msg.sender != escrow.customer) revert NotCustomer();
        _requireState(id, escrow, State.Funded);
        uint64 deadline = escrow.deadline;
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp < deadline) revert DeadlineNotReached(id, deadline);

        uint256 amount = escrow.amount;
        escrow.state = State.Refunded;
        withdrawable[msg.sender][escrow.asset] += amount;
        emit EscrowRefunded(id, msg.sender, amount);
    }

    /// @notice The customer or the contractor disputes a Funded escrow, before or after its
    /// deadline. The escrow is then locked until an arbiter resolves it.
    /// @param id The escrow's id.
    function dispute(uint256 id) external {
        Escrow storage escrow = _existing(id);
        if (msg.sender != escrow.customer && msg.sender != escrow.contractor) revert NotParty();
        _requireState(id, escrow, State.Funded);

        escrow.state = State.Disputed;
        emit EscrowDisputed(id, msg.sender);
    }

    /// @notice An arbiter splits a disputed escrow between the contractor and the customer.
    /// @dev The contractor's share is rounded down and the customer gets the rest, so the two
    /// shares always add up to the escrow's amount.
    /// @param id The escrow's id.
    /// @param contractorBps The contractor's share in basis points, from 0 to `BPS`.
    function resolve(uint256 id, uint256 contractorBps) external onlyRole(ARBITER_ROLE) {
        Escrow storage escrow = _existing(id);
        _requireState(id, escrow, State.Disputed);
        if (contractorBps > BPS) revert InvalidBps(contractorBps);

        uint256 amount = escrow.amount;
        // Same result as `amount * contractorBps / BPS`, without overflowing on a huge amount
        // (which would leave the dispute impossible to resolve in the contractor's favour).
        uint256 toContractor = Math.mulDiv(amount, contractorBps, BPS);
        uint256 toCustomer = amount - toContractor;
        address asset = escrow.asset;

        escrow.state = State.Resolved;
        withdrawable[escrow.contractor][asset] += toContractor;
        withdrawable[escrow.customer][asset] += toCustomer;
        emit EscrowResolved(id, toContractor, toCustomer);
    }

    /// @notice Pay the caller everything it is owed in one asset.
    /// @dev The only function that sends value out. The ledger is zeroed before the transfer.
    /// @param asset `address(0)` for ETH, otherwise the token.
    function withdraw(address asset) external nonReentrant {
        uint256 amount = withdrawable[msg.sender][asset];
        if (amount == 0) revert NothingToWithdraw();

        withdrawable[msg.sender][asset] = 0;
        emit Withdrawn(msg.sender, asset, amount);

        if (asset == address(0)) {
            Address.sendValue(payable(msg.sender), amount);
        } else {
            // Only the supported token can ever have a non-zero ledger entry.
            IERC20(asset).safeTransfer(msg.sender, amount);
        }
    }

    function _existing(uint256 id) private view returns (Escrow storage escrow) {
        escrow = _escrows[id];
        if (escrow.state == State.None) revert EscrowNotFound(id);
    }

    function _requireState(uint256 id, Escrow storage escrow, State expected) private view {
        State current = escrow.state;
        if (current != expected) revert InvalidState(id, current);
    }
}
