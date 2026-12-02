// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {ZedexTestToken} from "../src/test-tokens/ZedexTestToken.sol";

contract ZedexTestTokenTest is Test {
    ZedexTestToken token;
    address alice = address(0xA11CE);
    address bob = address(0xB0B);

    function setUp() public {
        token = new ZedexTestToken("Test USDT (Zedex)", "tUSDT");
    }

    function test_metadata() public view {
        assertEq(token.decimals(), 6);
        assertEq(token.symbol(), "tUSDT");
        assertEq(token.name(), "Test USDT (Zedex)");
    }

    function test_faucetMintsOncePerDayPerAddress() public {
        vm.warp(1_000_000);
        vm.prank(bob); // n'importe qui peut déclencher le robinet pour une autre adresse
        token.faucet(alice);
        assertEq(token.balanceOf(alice), token.FAUCET_AMOUNT());
        vm.expectRevert(abi.encodeWithSelector(ZedexTestToken.FaucetTooSoon.selector, uint256(1_000_000 + 1 days)));
        token.faucet(alice);
        token.faucet(bob); // une autre adresse n'est pas limitée par la première
        assertEq(token.balanceOf(bob), token.FAUCET_AMOUNT());
        vm.warp(1_000_000 + 1 days);
        token.faucet(alice);
        assertEq(token.balanceOf(alice), 2 * token.FAUCET_AMOUNT());
    }

    function test_transferWorks() public {
        token.faucet(alice);
        vm.prank(alice);
        token.transfer(bob, 5e6);
        assertEq(token.balanceOf(bob), 5e6);
    }
}
