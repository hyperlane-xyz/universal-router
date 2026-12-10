// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.24;

import {Test} from 'forge-std/Test.sol';
import {ERC20} from 'solmate/src/tokens/ERC20.sol';

import {Constants} from 'contracts/libraries/Constants.sol';
import {Commands} from 'contracts/libraries/Commands.sol';
import {V3SwapRouter} from 'contracts/modules/uniswap/v3/V3SwapRouter.sol';
import {UniversalRouter} from 'contracts/UniversalRouter.sol';
import {DeployCitrea} from 'script/deployParameters/DeployCitrea.s.sol';

contract TestDeployCitrea is DeployCitrea {
    constructor() {
        isTest = true;
    }
}

contract CitreaSatsumaTest is Test {
    ERC20 constant CTUSD = ERC20(0x8D82c4E3c936C7B5724A382a9c5a4E6Eb7aB6d5D);
    address constant WCBTC = 0x3100000000000000000000000000000000000006;
    address recipient = makeAddr('recipient');
    UniversalRouter router;

    function setUp() public {
        vm.createSelectFork('citrea', 16_399_929);
        TestDeployCitrea deployment = new TestDeployCitrea();
        deployment.setUp();
        deployment.run();
        router = deployment.router();
    }

    function testAlgebraCallbackRejectsUnsolicitedCaller() public {
        bytes memory data = abi.encode(abi.encodePacked(CTUSD, Constants.ALGEBRA_POOL, WCBTC), address(this), true);
        vm.expectRevert(V3SwapRouter.V3InvalidCaller.selector);
        router.algebraSwapCallback(1, 0, data);
    }

    function testExactInputCtUsdToNative() public {
        uint256 amountIn = 1e6;
        deal(address(CTUSD), address(this), amountIn);
        CTUSD.approve(address(router.PERMIT2()), amountIn);
        router.PERMIT2().approve(address(CTUSD), address(router), uint160(amountIn), type(uint48).max);

        bytes[] memory inputs = new bytes[](2);
        inputs[0] = abi.encode(
            address(router), amountIn, 1, abi.encodePacked(CTUSD, Constants.ALGEBRA_POOL, WCBTC), true, true
        );
        inputs[1] = abi.encode(recipient, 1);
        router.execute(abi.encodePacked(uint8(Commands.V3_SWAP_EXACT_IN), uint8(Commands.UNWRAP_WETH)), inputs);

        assertEq(CTUSD.balanceOf(address(this)), 0);
        assertGt(recipient.balance, 0);
        assertEq(ERC20(WCBTC).balanceOf(address(router)), 0);
    }

    function testCtUsdTransferWithNativeGasTopUp() public {
        uint256 received = 100e6;
        uint256 topUp = 1e6;
        deal(address(CTUSD), address(this), received);
        CTUSD.approve(address(router), received);

        bytes[] memory inputs = new bytes[](4);
        inputs[0] = abi.encode(address(CTUSD), address(router), received);
        inputs[1] =
            abi.encode(address(router), topUp, 1, abi.encodePacked(CTUSD, Constants.ALGEBRA_POOL, WCBTC), false, true);
        inputs[2] = abi.encode(recipient, 1);
        inputs[3] = abi.encode(address(CTUSD), recipient, received - topUp);
        router.execute(
            abi.encodePacked(
                uint8(Commands.TRANSFER_FROM),
                uint8(Commands.V3_SWAP_EXACT_IN),
                uint8(Commands.UNWRAP_WETH),
                uint8(Commands.SWEEP)
            ),
            inputs
        );

        assertEq(CTUSD.balanceOf(recipient), received - topUp);
        assertGt(recipient.balance, 0);
        assertEq(CTUSD.balanceOf(address(router)), 0);
        assertEq(ERC20(WCBTC).balanceOf(address(router)), 0);
    }

    function testWrapNativeAndBuyExactCtUsd() public {
        uint256 budget = 1e14;
        vm.deal(address(this), budget);
        bytes[] memory inputs = new bytes[](3);
        inputs[0] = abi.encode(address(router), budget);
        // Exact-output paths start with the output token.
        inputs[1] =
            abi.encode(recipient, 1e6, budget, abi.encodePacked(CTUSD, Constants.ALGEBRA_POOL, WCBTC), false, true);
        inputs[2] = abi.encode(recipient, 1);
        router.execute{value: budget}(
            abi.encodePacked(uint8(Commands.WRAP_ETH), uint8(Commands.V3_SWAP_EXACT_OUT), uint8(Commands.UNWRAP_WETH)),
            inputs
        );

        assertEq(CTUSD.balanceOf(recipient), 1e6);
        assertGt(recipient.balance, 0);
        assertLt(recipient.balance, budget);
        assertEq(ERC20(WCBTC).balanceOf(address(router)), 0);
    }

    function testSlippageRevertsWrapAndSwap() public {
        uint256 amountIn = 1e13;
        vm.deal(address(this), amountIn);
        bytes[] memory inputs = new bytes[](2);
        inputs[0] = abi.encode(address(router), amountIn);
        inputs[1] = abi.encode(
            recipient, amountIn, type(uint256).max, abi.encodePacked(WCBTC, Constants.ALGEBRA_POOL, CTUSD), false, true
        );
        vm.expectRevert(V3SwapRouter.V3TooLittleReceived.selector);
        router.execute{value: amountIn}(
            abi.encodePacked(uint8(Commands.WRAP_ETH), uint8(Commands.V3_SWAP_EXACT_IN)), inputs
        );
        assertEq(address(this).balance, amountIn);
    }
}
