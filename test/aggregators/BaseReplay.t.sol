// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.24;

import {Test} from 'forge-std/Test.sol';
import {OwnableMulticall} from '@hyperlane/core/contracts/middleware/libs/OwnableMulticall.sol';
import {CallLib} from '@hyperlane/core/contracts/middleware/libs/Call.sol';
import {IERC20} from '@openzeppelin/contracts/token/ERC20/IERC20.sol';
import {UniversalRouter} from '../../contracts/UniversalRouter.sol';
import {RouterDeployParameters} from '../../contracts/types/RouterDeployParameters.sol';
import {ExecutionProfile, ExactInputOrder} from '../../contracts/interfaces/IAggregatorPolicy.sol';
import {AggregatorPolicy} from '../../contracts/aggregators/AggregatorPolicy.sol';
import {SwapsXyzValidator, UtbConfig, ISettlerRegistry} from '../../contracts/aggregators/SwapsXyzValidator.sol';
import {IUTB, SwapParams, SwapAndExecuteInstructions, FeeData} from '../../contracts/aggregators/IUTB.sol';

/// @dev Optional archive replay. Only run on isolated Base forks. The signatures bind both
/// refund fields and the payout to the original wallet, so place the router runtime
/// at that address on the fork. Never alter UTB, its swappers, or the signed calldata.
contract BaseReplayTest is Test {
    address constant UNI = 0xCDe782eb755b8de8E6691c23ACc4a7b8B29F14DB;
    address constant ANY = 0x35C7A1c90840BAAA3D46759D1161Be7Ec744994B;
    address constant UNI_ROUTER = 0x2626664c2603336E57B271c5C0b26F421741e481;
    address constant BITGET = 0xBc1D9760bd6ca468CA9fB5Ff2CFbEAC35d86c973;
    address constant HOLDER = 0x0000000000001fF3684f28c67538d4D072C22734;
    IUTB constant UTB = IUTB(0x0929222bC7Cc533aecC1ccFe9d9Bd6ecbB0CBF43);
    // Deterministic fork-only deployment order shared with the engine's replay script.
    address constant TEST_DEPLOYER = address(0xF0111);
    address constant USER = address(0x2020);

    function testReplayUni() external {
        replay('UTB_UNI', false, UNI, UNI_ROUTER, 0);
    }

    function testReplayBitget() external {
        replay('UTB_BITGET', false, ANY, BITGET, 0xd984396a);
    }

    function testReplayZeroEx() external {
        replay('UTB_ZEROEX', false, ANY, HOLDER, 0x2213bc0b);
    }

    // The larger route touches an address with 0xef bytecode on this fork. A local EVM may fail
    // the provider call. Record which outcome happened and require complete recovery in that case.
    function testLargeZeroExSettlesOrRefunds() external {
        replay('UTB_ZEROEX_LARGE', true, ANY, HOLDER, 0x2213bc0b);
    }

    function replay(string memory key, bool allowRefund, address swapper, address target, bytes4 selector) private {
        string memory url = vm.envOr('HYPERSWAP_BASE_ARCHIVE', string(''));
        if (bytes(url).length == 0 || !vm.envExists(key)) vm.skip(true);
        string memory txJson = vm.envString(key);
        vm.createSelectFork(url, vm.parseJsonUint(txJson, '.blockNumber') - 1);
        require(block.chainid == 8453);
        bytes memory data = vm.parseJsonBytes(txJson, '.input');
        address payee = vm.parseJsonAddress(txJson, '.from');
        require(vm.parseJsonAddress(txJson, '.to') == address(UTB) && payee.code.length == 0);
        (SwapAndExecuteInstructions memory i,,) = this.decode(data);
        SwapParams memory s = i.swapInstructions.swapParams;
        IERC20 input = IERC20(s.tokenIn);
        IERC20 output = IERC20(s.tokenOut);
        RouterDeployParameters memory params;
        assertEq(vm.getNonce(TEST_DEPLOYER), 0);
        vm.startPrank(TEST_DEPLOYER);
        OwnableMulticall ica = new OwnableMulticall(address(this));
        SwapsXyzValidator validator = new SwapsXyzValidator(
            UtbConfig(
                UTB,
                0x564c0f2500DdC04f7B7b7eE9A1fC5e7f8AC48164,
                0xb04992D9B4d835aFfaFfF4E5F8c79B7615b2E285,
                UNI,
                ANY,
                UNI_ROUTER,
                HOLDER,
                ISettlerRegistry(0x00000000000004533Fe15556B1E086BB1A72cEae)
            )
        );
        uint256 originalTime = vm.getBlockTimestamp();
        ExecutionProfile[] memory entries = new ExecutionProfile[](1);
        entries[0] = ExecutionProfile(
            address(validator),
            address(UTB),
            IUTB.swapAndExecute.selector,
            s.tokenIn,
            s.tokenOut,
            keccak256(abi.encode(swapper, target, selector)),
            target == HOLDER ? 5_000_000 : target == BITGET ? 3_000_000 : 1_500_000
        );
        AggregatorPolicy policy = new AggregatorPolicy(payee, entries);
        vm.stopPrank();
        params.aggregatorPolicy = address(policy);
        vm.prank(payee);
        input.approve(address(UTB), 0);
        vm.etch(payee, deployCode('UniversalRouter.sol:UniversalRouter', abi.encode(params)).code);
        UniversalRouter router = UniversalRouter(payable(payee));
        bytes32 id = keccak256(abi.encode(block.chainid, address(policy), entries[0]));
        bool fromEngine = vm.keyExistsJson(txJson, '.engineCalls');
        uint256 deadline = fromEngine ? vm.parseJsonUint(txJson, '.deadline') : originalTime + 1;
        ExactInputOrder memory order = ExactInputOrder(id, s.amountIn, s.amountOut, USER, deadline);
        assertEq(policy.preview(order, data), s.amountOut);
        uint256 initialIn = input.balanceOf(payee);
        uint256 initialOut = output.balanceOf(payee);
        uint256 userBefore = output.balanceOf(USER);
        uint256 principal = input.balanceOf(USER);
        bytes[] memory args = new bytes[](1);
        args[0] = abi.encode(order, data);
        CallLib.Call[] memory calls = new CallLib.Call[](2);
        calls[0] =
            CallLib.Call(bytes32(uint256(uint160(s.tokenIn))), 0, abi.encodeCall(input.approve, (payee, s.amountIn)));
        calls[1] = CallLib.Call(
            bytes32(uint256(uint160(address(router)))),
            0,
            abi.encodeWithSignature('execute(bytes,bytes[])', hex'14', args)
        );
        bytes32 salt = keccak256(data); // Reproducible fixture only. Live quotes use fresh salts.
        bytes32 commitment = keccak256(abi.encodePacked(salt, abi.encode(calls)));
        if (fromEngine) {
            bytes memory encoded = vm.parseJsonBytes(txJson, '.engineCalls');
            assertEq(keccak256(encoded), keccak256(abi.encode(calls)), 'engine calls');
            assertEq(vm.parseJsonBytes32(txJson, '.commitment'), commitment, 'engine commitment');
            calls = abi.decode(encoded, (CallLib.Call[]));
        }
        ica.setCommitment(commitment);
        // Reveal before credit must preserve the commitment and roll back approval.
        vm.expectRevert();
        ica.revealAndExecute(calls, salt);
        assertTrue(ica.commitments(commitment));
        assertEq(input.allowance(address(ica), payee), 0);
        deal(s.tokenIn, address(ica), s.amountIn);
        assertEq(ica.revealAndExecute(calls, salt), commitment);
        assertFalse(ica.commitments(commitment));
        vm.expectRevert('ICA: Invalid Reveal');
        ica.revealAndExecute(calls, salt);
        uint256 delta = output.balanceOf(USER) - userBefore;
        emit log_named_uint('USDT in', s.amountIn);
        emit log_named_uint('USDC delivered', delta);
        if (allowRefund && delta == 0) {
            emit log_named_uint('USDT refunded', input.balanceOf(USER) - principal);
            assertEq(input.balanceOf(USER) - principal, s.amountIn);
        } else {
            assertGe(delta, s.amountOut);
            assertEq(input.balanceOf(USER), principal);
        }
        assertEq(input.balanceOf(address(ica)), 0);
        assertEq(input.balanceOf(payee), initialIn);
        assertEq(output.balanceOf(payee), initialOut);
        assertEq(input.allowance(address(ica), payee), 0);
        assertEq(input.allowance(payee, address(UTB)), 0);
    }

    function decode(bytes calldata data)
        external
        pure
        returns (SwapAndExecuteInstructions memory, FeeData memory, bytes memory)
    {
        return abi.decode(data[4:], (SwapAndExecuteInstructions, FeeData, bytes));
    }
}
