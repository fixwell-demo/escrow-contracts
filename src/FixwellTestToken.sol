// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

/// @title Fixwell Test Dollar (fUSD)
/// @notice A valueless ERC-20 for the escrow demo on test networks. Anyone can mint.
/// @dev Six decimals, like the stablecoins an escrow would hold in practice, so the
/// escrow is exercised with a token that is not 18-decimal.
contract FixwellTestToken is ERC20 {
    /// @notice The most one `mint` call can create: 10,000 fUSD.
    uint256 public constant FAUCET_MAX = 10_000e6;

    error FaucetLimitExceeded(uint256 requested, uint256 max);

    constructor() ERC20("Fixwell Test Dollar", "fUSD") {}

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    /// @notice Mint test tokens to any address, up to `FAUCET_MAX` per call.
    function mint(address to, uint256 amount) external {
        if (amount > FAUCET_MAX) revert FaucetLimitExceeded(amount, FAUCET_MAX);
        _mint(to, amount);
    }
}
