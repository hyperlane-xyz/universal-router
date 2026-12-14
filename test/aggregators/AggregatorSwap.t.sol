// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.24;

import {ERC20 as ERC20Solmate} from 'solmate/src/tokens/ERC20.sol';
import {Test} from 'forge-std/Test.sol';
import {ERC20} from '@openzeppelin/contracts/token/ERC20/ERC20.sol';
import {UniversalRouter} from '../../contracts/UniversalRouter.sol';
import {RouterDeployParameters} from '../../contracts/types/RouterDeployParameters.sol';
import {
    ExecutionProfile, ExactInputOrder, IAggregatorValidator
} from '../../contracts/interfaces/IAggregatorPolicy.sol';
import {AggregatorSwap} from '../../contracts/aggregators/AggregatorSwap.sol';
import {AggregatorPolicy} from '../../contracts/aggregators/AggregatorPolicy.sol';
import {SwapsXyzValidator, UtbConfig, ISettlerRegistry} from '../../contracts/aggregators/SwapsXyzValidator.sol';
import {
    IUTB,
    SwapParams,
    SwapInstructions,
    SwapAndExecuteInstructions,
    FeeData,
    Fee
} from '../../contracts/aggregators/IUTB.sol';

contract Token is ERC20 {
    address public blocked;

    constructor() ERC20('Token', 'T') {}

    function mint(address who, uint256 amount) external {
        _mint(who, amount);
    }

    function blockReceiver(address who) external {
        blocked = who;
    }

    function transfer(address to, uint256 amount) public override returns (bool) {
        require(to != blocked);
        return super.transfer(to, amount);
    }
}

contract TestSwapper {
    address public utb;
    address public uniswap_router = address(0x51);

    constructor(address bridge) {
        utb = bridge;
    }

    function changeRouter() external {
        uniswap_router = address(1);
    }
}

contract TestUTB is IUTB {
    address public executor = address(0x77);
    address public feeManager = address(0x88);
    bool public isActive = true;
    mapping(uint8 => address) public swappers;
    uint256 public spend = 100;
    uint256 public output = 120;
    bool public exhaust;
    bool public reenter;

    function tryReentry() external {
        reenter = true;
    }

    constructor() {
        swappers[0] = address(new TestSwapper(address(this)));
        swappers[1] = address(new TestSwapper(address(this)));
    }

    function configure(uint256 spend_, uint256 output_, bool exhaust_) external {
        spend = spend_;
        output = output_;
        exhaust = exhaust_;
    }

    function rotate() external {
        executor = address(1);
    }

    function swapAndExecute(SwapAndExecuteInstructions calldata i, FeeData calldata, bytes calldata signature)
        external
        payable
    {
        require(signature[0] == 0x01);
        if (reenter) {
            bytes[] memory empty = new bytes[](0);
            UniversalRouter(payable(msg.sender)).execute('', empty);
        }
        if (exhaust) {
            assembly {
                invalid()
            }
        }
        SwapParams calldata s = i.swapInstructions.swapParams;
        Token(s.tokenIn).transferFrom(msg.sender, address(this), spend);
        Token(s.tokenOut).mint(i.refund, output);
    }
}

// Deliberately different ABI. Demonstrates that the router and policy need no UTB-specific branches.
contract SecondVenue is IAggregatorValidator {
    function convert(address input, address output, uint256 amount) external {
        Token(input).transferFrom(msg.sender, address(this), amount);
        Token(output).mint(msg.sender, 120);
    }

    function validate(ExecutionProfile calldata p, ExactInputOrder calldata o, bytes calldata data, address)
        external
        view
        returns (uint256)
    {
        require(
            p.target == address(this)
                && keccak256(data) == keccak256(abi.encodeCall(this.convert, (p.input, p.output, o.amount)))
        );
        return 110;
    }
}

contract TestRegistry {
    address public current;
    address public previous;

    function set(address a, address b) external {
        current = a;
        previous = b;
    }

    function ownerOf(uint256 id) external view returns (address) {
        require(id == 2 && current != address(0));
        return current;
    }

    function prev(uint128 id) external view returns (address) {
        require(id == 2);
        return previous;
    }
}

contract AggregatorSwapTest is Test {
    TestRegistry registry;

    address constant ICA = address(0x1234);
    address constant USER = address(0x2345);
    Token input;
    Token output;
    UniversalRouter router;
    AggregatorPolicy policy;
    SecondVenue other;
    TestUTB utb;
    SwapsXyzValidator validator;
    ExecutionProfile profile;
    ExactInputOrder order;

    function setUp() public {
        input = new Token();
        output = new Token();
        utb = new TestUTB();
        registry = new TestRegistry();
        validator = new SwapsXyzValidator(
            UtbConfig(
                utb,
                utb.feeManager(),
                utb.executor(),
                utb.swappers(0),
                utb.swappers(1),
                address(0x51),
                address(input),
                ISettlerRegistry(address(registry))
            )
        );
        profile = ExecutionProfile(
            address(validator),
            address(utb),
            IUTB.swapAndExecute.selector,
            address(input),
            address(output),
            keccak256(abi.encode(utb.swappers(0), address(0x51), bytes4(0))),
            1500000
        );
        other = new SecondVenue();
        ExecutionProfile[] memory entries = new ExecutionProfile[](4);
        entries[0] = profile;
        entries[1] = ExecutionProfile(
            address(validator),
            address(utb),
            profile.selector,
            address(input),
            address(output),
            keccak256(abi.encode(utb.swappers(1), address(input), bytes4(0x2213bc0b))),
            1500000
        );
        entries[2] = ExecutionProfile(
            address(validator),
            address(utb),
            profile.selector,
            address(input),
            address(output),
            keccak256(abi.encode(utb.swappers(1), address(output), bytes4(0xd984396a))),
            1500000
        );
        entries[3] = ExecutionProfile(
            address(other),
            address(other),
            SecondVenue.convert.selector,
            address(input),
            address(output),
            bytes32(0),
            1500000
        );
        address predicted = vm.computeCreateAddress(address(this), vm.getNonce(address(this)) + 1);
        policy = new AggregatorPolicy(predicted, entries);
        RouterDeployParameters memory params;
        params.aggregatorPolicy = address(policy);
        router = UniversalRouter(payable(deployCode('UniversalRouter.sol:UniversalRouter', abi.encode(params))));
        assertEq(address(router), predicted);
        assertLe(address(router).code.length, 24576);
        bytes32 id = keccak256(abi.encode(block.chainid, address(policy), profile));
        order = ExactInputOrder(id, 100, 105, USER, block.timestamp + 120);
        input.mint(ICA, 107);
        input.mint(address(router), 500);
        output.mint(address(router), 400);
        output.mint(USER, 300);
        vm.prank(ICA);
        input.approve(address(router), 100);
    }

    function terms() private view returns (SwapAndExecuteInstructions memory i, FeeData memory f, bytes memory sig) {
        address receiver = address(router);
        SwapParams memory s = SwapParams(
            100,
            110,
            0,
            address(input),
            address(output),
            0,
            receiver,
            abi.encodePacked(address(input), uint24(500), address(output))
        );
        i = SwapAndExecuteInstructions(
            SwapInstructions(0, s),
            address(output),
            address(output),
            receiver,
            0,
            abi.encodeWithSelector(ERC20.transfer.selector, receiver, 110),
            bytes32(uint256(11))
        );
        f = FeeData(0, 0, 0, block.timestamp + 1000, block.chainid, new Fee[](0));
        sig = new bytes(65);
        sig[0] = 0x01;
    }

    function signed() private view returns (bytes memory) {
        (SwapAndExecuteInstructions memory i, FeeData memory f, bytes memory sig) = terms();
        return abi.encodeCall(IUTB.swapAndExecute, (i, f, sig));
    }

    function inputs(bytes memory data) private view returns (bytes[] memory args) {
        args = new bytes[](1);
        args[0] = abi.encode(order, data);
    }

    function run(bytes memory data, bool fill) private {
        bytes[] memory args = inputs(data);
        vm.prank(ICA);
        router.execute(hex'14', args);
        assertEq(input.balanceOf(ICA), 7);
        assertEq(input.balanceOf(address(router)), 500);
        assertEq(output.balanceOf(address(router)), 400);
        assertEq(input.balanceOf(USER), fill ? 0 : 100);
        assertEq(output.balanceOf(USER), fill ? 420 : 300);
        assertEq(input.allowance(ICA, address(router)), 0);
        assertEq(input.allowance(address(router), profile.target), 0);
        assertEq(input.balanceOf(profile.target), fill ? 100 : 0);
    }

    function testUniSurplus() public {
        run(signed(), true);
    }

    function testUniMultihop() public {
        (SwapAndExecuteInstructions memory i, FeeData memory f, bytes memory sig) = terms();
        i.swapInstructions.swapParams.additionalArgs =
            abi.encodePacked(address(input), uint24(500), address(0x22), uint24(100), address(output));
        run(abi.encodeCall(IUTB.swapAndExecute, (i, f, sig)), true);
    }

    function testRejectsInvalidPaths() public {
        (SwapAndExecuteInstructions memory i, FeeData memory f, bytes memory sig) = terms();
        bytes[5] memory bad = [
            bytes(''),
            abi.encodePacked(address(output), uint24(100), address(input)),
            abi.encodePacked(address(input), uint24(1234), address(output)),
            abi.encodePacked(address(input), uint24(100), address(input), uint24(500), address(output)),
            abi.encodePacked(address(input), uint24(100), address(output), bytes1(0))
        ];
        for (uint256 index; index < bad.length; index++) {
            i.swapInstructions.swapParams.additionalArgs = bad[index];
            vm.expectRevert();
            policy.preview(order, abi.encodeCall(IUTB.swapAndExecute, (i, f, sig)));
        }
    }

    function testRejectsUnknownSwapperAndUntrustedForwarder() public {
        (SwapAndExecuteInstructions memory i, FeeData memory f, bytes memory sig) = terms();
        i.swapInstructions.swapperId = 2;
        vm.expectRevert();
        policy.preview(order, abi.encodeCall(IUTB.swapAndExecute, (i, f, sig)));
        i.swapInstructions.swapperId = 1;
        i.swapInstructions.swapParams.additionalArgs = abi.encode(address(output), hex'2213bc0b');
        run(abi.encodeCall(IUTB.swapAndExecute, (i, f, sig)), false);
    }

    function testPayoutBindingAndFees() public {
        (SwapAndExecuteInstructions memory i, FeeData memory f, bytes memory sig) = terms();
        f.bridgeFee = 1;
        vm.expectRevert();
        policy.preview(order, abi.encodeCall(IUTB.swapAndExecute, (i, f, sig)));
        f.bridgeFee = 0;
        i.refund = USER;
        vm.expectRevert();
        policy.preview(order, abi.encodeCall(IUTB.swapAndExecute, (i, f, sig)));
        i.refund = address(router);
        i.payload = abi.encodeWithSelector(ERC20.transfer.selector, USER, 110);
        run(abi.encodeCall(IUTB.swapAndExecute, (i, f, sig)), false);
    }

    function testNoDepositOrNoncanonicalData() public {
        vm.expectRevert();
        policy.preview(order, abi.encodeWithSelector(ERC20.transfer.selector, USER, 100));
        run(bytes.concat(signed(), hex'00'), false);
    }

    function testProviderSignatureRevertRefunds() public {
        (SwapAndExecuteInstructions memory i, FeeData memory f, bytes memory sig) = terms();
        sig[0] = 0;
        run(abi.encodeCall(IUTB.swapAndExecute, (i, f, sig)), false);
    }

    function testProviderReentryRollsBackAndRefunds() public {
        utb.tryReentry();
        run(signed(), false);
    }

    function testBlockedOutputRollsBackAndRefunds() public {
        output.blockReceiver(USER);
        run(signed(), false);
    }

    function testNoReceiverAndNoValue() public {
        order.recipient = address(router);
        bytes[] memory args = inputs(signed());
        vm.expectRevert(AggregatorSwap.InvalidOrder.selector);
        vm.prank(ICA);
        router.execute(hex'14', args);
        vm.deal(ICA, 1);
        vm.expectRevert();
        vm.prank(ICA);
        router.execute{value: 1}(hex'14', args);
        assertEq(input.balanceOf(ICA), 107);
    }

    function testFuzzInputAndOutputDeltas(uint96 paid, uint96 received) public {
        uint256 spent = bound(paid, 90, 101);
        uint256 out = bound(received, 95, 500);
        utb.configure(spent, out, false);
        if (spent != 100 || out < 110) {
            run(signed(), false);
        } else {
            bytes[] memory args = inputs(signed());
            vm.prank(ICA);
            router.execute(hex'14', args);
            assertEq(output.balanceOf(USER), 300 + out);
            assertEq(output.balanceOf(address(router)), 400);
            assertEq(input.balanceOf(address(router)), 500);
            assertEq(input.allowance(address(router), address(utb)), 0);
        }
    }

    function testExpiredOrderRefunds() public {
        bytes memory data = signed();
        vm.warp(order.deadline);
        run(data, false);
    }

    function testChangedExecutorRefunds() public {
        utb.rotate();
        run(signed(), false);
    }

    function testChangedUniRouterRefunds() public {
        TestSwapper(utb.swappers(0)).changeRouter();
        run(signed(), false);
    }

    function testHigherUserFloorRefunds() public {
        order.minimum = 121;
        run(signed(), false);
    }

    function testHigherProviderFloorRefunds() public {
        utb.configure(100, 109, false);
        run(signed(), false);
    }

    function testPartialSpendRefunds() public {
        utb.configure(99, 120, false);
        run(signed(), false);
    }

    function testOutOfGasInProviderRefunds() public {
        utb.configure(100, 120, true);
        run(signed(), false);
    }

    function testRefundFailureRevertsReveal() public {
        input.blockReceiver(USER);
        utb.rotate();
        bytes[] memory args = inputs(signed());
        vm.expectRevert();
        vm.prank(ICA);
        router.execute(hex'14', args);
        assertEq(input.balanceOf(ICA), 107);
        input.blockReceiver(address(0));
        run(signed(), false);
    }

    function testShortFundingRetry() public {
        vm.prank(ICA);
        input.transfer(address(1), 8);
        bytes[] memory args = inputs(signed());
        vm.expectRevert();
        vm.prank(ICA);
        router.execute(hex'14', args);
        assertEq(input.balanceOf(ICA), 99);
        input.mint(ICA, 8);
        run(signed(), true);
    }

    function testInsufficientRevealGasIsRetryable() public {
        bytes[] memory args = inputs(signed());
        vm.expectRevert(AggregatorSwap.InsufficientGas.selector);
        vm.prank(ICA);
        router.execute{gas: 1000000}(hex'14', args);
        run(signed(), true);
    }

    function testUnknownProfileCannotPull() public {
        order.profile = bytes32(0);
        bytes[] memory args = inputs(signed());
        vm.expectRevert(AggregatorPolicy.InvalidProfile.selector);
        vm.prank(ICA);
        router.execute(hex'14', args);
        assertEq(input.balanceOf(ICA), 107);
    }

    function testNoCallerChosenPayerOrExternalAttempt() public {
        bytes memory data = signed();
        vm.expectRevert(AggregatorSwap.OnlySelf.selector);
        router.attemptAggregator(order, data, ERC20Solmate(address(input)), ERC20Solmate(address(output)), address(utb));
        bytes[] memory args = inputs(data);
        vm.expectRevert();
        vm.prank(USER);
        router.execute(hex'14', args);
        vm.expectRevert();
        vm.prank(ICA);
        router.execute(hex'94', args);
        run(data, true);
    }

    function testSecondAggregatorSameCommand() public {
        profile.target = address(other);
        profile.validator = address(other);
        profile.routeKey = bytes32(0);
        profile.selector = SecondVenue.convert.selector;
        bytes32 id = keccak256(abi.encode(block.chainid, address(policy), profile));
        assertNotEq(order.profile, id);
        order.profile = id;
        order.deadline = block.timestamp + 120;
        run(abi.encodeCall(SecondVenue.convert, (address(input), address(output), 100)), true);
    }

    // Shared with the engine fixture. This catches changes in field order, address packing or widths.
    function testEngineEncodingVector() public pure {
        bytes32 routeKey = keccak256(
            abi.encode(
                0xCDe782eb755b8de8E6691c23ACc4a7b8B29F14DB, 0x2626664c2603336E57B271c5C0b26F421741e481, bytes4(0)
            )
        );
        ExecutionProfile memory p = ExecutionProfile(
            0x3333333333333333333333333333333333333333,
            0x0929222bC7Cc533aecC1ccFe9d9Bd6ecbB0CBF43,
            IUTB.swapAndExecute.selector,
            0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913,
            0x4200000000000000000000000000000000000006,
            routeKey,
            1500000
        );
        bytes32 id = keccak256(abi.encode(uint256(8453), 0x2222222222222222222222222222222222222222, p));
        assertEq(id, 0xa3c565378101f2c7c4d1648599a8b7c1793e2a6029cab154ae4500519d978b0a);
        ExactInputOrder memory o =
            ExactInputOrder(id, 9998999, 995, 0x4444444444444444444444444444444444444444, 1797001980);
        assertEq(
            keccak256(abi.encode(o, bytes(hex'9be111d1'))),
            0x86bc0c00ea6d50a29b3a7b0b7d6c7421d19a44ba10148b46cc4790388b7908b8
        );
    }

    function enableAny(address target, bytes4 selector) internal {
        profile.routeKey = keccak256(abi.encode(utb.swappers(1), target, selector));
        order.profile = keccak256(abi.encode(block.chainid, address(policy), profile));
        order.deadline = block.timestamp + 120;
    }

    function forwarded(address operator, address target, address recipient) internal view returns (bytes memory) {
        (SwapAndExecuteInstructions memory i, FeeData memory f, bytes memory sig) = terms();
        i.swapInstructions.swapperId = 1;
        bytes memory swap =
            abi.encodeWithSelector(bytes4(0x1fff991f), recipient, address(output), 110, new bytes[](0), bytes32(0));
        bytes memory data = abi.encodeWithSelector(bytes4(0x2213bc0b), operator, address(input), 100, target, swap);
        i.swapInstructions.swapParams.additionalArgs = abi.encode(address(input), data);
        return abi.encodeCall(IUTB.swapAndExecute, (i, f, sig));
    }

    function testZeroExRegistryRotationPauseAndPayout() public {
        enableAny(address(input), 0x2213bc0b);
        address settler = address(output);
        address any = utb.swappers(1);
        bytes memory good = forwarded(settler, settler, any);
        registry.set(settler, address(0));
        assertEq(policy.preview(order, good), 110);
        bytes memory wrongOperator = forwarded(USER, settler, any);
        vm.expectRevert();
        policy.preview(order, wrongOperator);
        bytes memory wrongPayee = forwarded(settler, settler, USER);
        vm.expectRevert();
        policy.preview(order, wrongPayee);
        registry.set(address(input), settler);
        assertEq(policy.preview(order, good), 110);
        registry.set(address(input), address(0));
        vm.expectRevert();
        policy.preview(order, good);
        registry.set(address(0), settler);
        run(good, false);
    }

    function testBitgetBindsTargetReceiverAndDeadline() public {
        enableAny(address(output), 0xd984396a);
        (SwapAndExecuteInstructions memory i, FeeData memory f, bytes memory sig) = terms();
        i.swapInstructions.swapperId = 1;
        for (uint256 k; k < 4; k++) {
            bytes memory inner = abi.encodeWithSelector(
                bytes4(0xd984396a),
                64,
                320,
                4,
                address(input),
                address(output),
                k == 1 ? USER : utb.swappers(1),
                100,
                107,
                120,
                k == 2 ? order.deadline - 1 : order.deadline
            );
            i.swapInstructions.swapParams.additionalArgs = abi.encode(k == 0 ? address(input) : address(output), inner);
            bytes memory data = abi.encodeCall(IUTB.swapAndExecute, (i, f, sig));
            if (k == 3) {
                run(data, true);
            } else {
                vm.expectRevert();
                policy.preview(order, data);
            }
        }
    }
}
