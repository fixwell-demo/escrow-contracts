// SPDX-License-Identifier: MIT
pragma solidity 0.8.39;

import {Test} from "forge-std/Test.sol";
import {FixwellTestToken} from "../src/FixwellTestToken.sol";

contract FixwellTestTokenTest is Test {
    FixwellTestToken internal token;
    address internal customer = makeAddr("customer");

    function setUp() public {
        token = new FixwellTestToken();
    }

    function test_Metadata() public view {
        assertEq(token.name(), "Fixwell Test Dollar");
        assertEq(token.symbol(), "fUSD");
        assertEq(token.decimals(), 6);
        assertEq(token.totalSupply(), 0);
    }

    function test_Mint_AnyCallerCanMintToAnyAddress() public {
        vm.prank(makeAddr("stranger"));
        token.mint(customer, 250e6);

        assertEq(token.balanceOf(customer), 250e6);
        assertEq(token.totalSupply(), 250e6);
    }

    function test_Mint_AllowsExactlyTheFaucetMax() public {
        token.mint(customer, token.FAUCET_MAX());

        assertEq(token.balanceOf(customer), 10_000e6);
    }

    function test_Mint_RevertsAboveTheFaucetMax() public {
        uint256 tooMuch = token.FAUCET_MAX() + 1;

        vm.expectRevert(
            abi.encodeWithSelector(FixwellTestToken.FaucetLimitExceeded.selector, tooMuch, token.FAUCET_MAX())
        );
        token.mint(customer, tooMuch);
    }

    function testFuzz_Mint_CreditsRecipientAndSupply(address to, uint256 amount) public {
        vm.assume(to != address(0));
        amount = bound(amount, 0, token.FAUCET_MAX());

        token.mint(to, amount);

        assertEq(token.balanceOf(to), amount);
        assertEq(token.totalSupply(), amount);
    }

    function testFuzz_Mint_RevertsAboveTheFaucetMax(uint256 amount) public {
        amount = bound(amount, token.FAUCET_MAX() + 1, type(uint256).max);

        vm.expectRevert(
            abi.encodeWithSelector(FixwellTestToken.FaucetLimitExceeded.selector, amount, token.FAUCET_MAX())
        );
        token.mint(customer, amount);
    }
}
