// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.24;

import {ERC20} from 'solmate/src/tokens/ERC20.sol';
import {SafeTransferLib} from 'solmate/src/utils/SafeTransferLib.sol';
import {IAggregatorPolicy, ExactInputOrder} from '../interfaces/IAggregatorPolicy.sol';

/// @notice Synchronous destination settlement for standard ERC-20 pairs. No persistent custody.
abstract contract AggregatorSwap {
    using SafeTransferLib for ERC20;

    IAggregatorPolicy public immutable aggregatorPolicy;

    error InvalidOrder();
    error InvalidFunding();
    error InsufficientGas();
    error TradeFailed();
    error OnlySelf();

    event Filled(
        bytes32 indexed profile, address indexed payer, address indexed recipient, uint256 amount, uint256 output
    );
    event Refunded(bytes32 indexed profile, address indexed payer, address indexed recipient, uint256 amount);

    constructor(address policy) {
        aggregatorPolicy = IAggregatorPolicy(policy);
    }

    function swapOrRefund(address payer, bytes calldata command) internal {
        (ExactInputOrder memory o, bytes memory data) = abi.decode(command, (ExactInputOrder, bytes));
        if (
            o.amount == 0 || o.minimum == 0 || o.recipient == address(0) || o.recipient == address(this)
                || o.recipient == address(aggregatorPolicy) || data.length > 48000
                || keccak256(command) != keccak256(abi.encode(o, data))
        ) revert InvalidOrder();
        (address tokenIn, address tokenOut, address target, uint32 budget) = aggregatorPolicy.terms(o.profile);
        ERC20 input = ERC20(tokenIn);
        uint256 initial = input.balanceOf(address(this));
        // A reveal without funding must revert, even if someone donated tokens to the router.
        input.safeTransferFrom(payer, address(this), o.amount);
        if (input.balanceOf(address(this)) != initial + o.amount) revert InvalidFunding();
        bytes memory payload = abi.encodeCall(this.attemptAggregator, (o, data, input, ERC20(tokenOut), target));
        // Reserve gas for EIP-150, refund and balance checks even when the provider uses its full budget.
        if (gasleft() < uint256(budget) + 180_000) revert InsufficientGas();
        bool ok;
        uint256 net;
        assembly ("memory-safe") {
            ok := call(budget, address(), 0, add(payload, 32), mload(payload), 0, 32)
            net := mload(0)
        }
        if (ok) {
            emit Filled(o.profile, payer, o.recipient, o.amount, net);
        } else {
            uint256 prev = input.balanceOf(o.recipient);
            input.safeTransfer(o.recipient, o.amount);
            if (input.balanceOf(o.recipient) != prev + o.amount) revert InvalidFunding();
            emit Refunded(o.profile, payer, o.recipient, o.amount);
        }
        if (input.balanceOf(address(this)) != initial) revert InvalidFunding();
    }

    /// @dev Only entered from swapOrRefund. All venue side effects roll back on any failure, including payout.
    function attemptAggregator(
        ExactInputOrder calldata o,
        bytes calldata data,
        ERC20 input,
        ERC20 output,
        address target
    ) external returns (uint256 net) {
        if (msg.sender != address(this)) revert OnlySelf();
        uint256 minimum = aggregatorPolicy.preview(o, data);
        uint256 beforeInput = input.balanceOf(address(this));
        uint256 beforeOutput = output.balanceOf(address(this));
        uint256 recipientBefore = output.balanceOf(o.recipient);
        input.safeApprove(target, o.amount);
        bool ok;
        assembly ("memory-safe") {
            let ptr := mload(0x40)
            calldatacopy(ptr, data.offset, data.length)
            ok := call(gas(), target, 0, ptr, data.length, 0, 0)
        }
        if (!ok) revert TradeFailed();
        input.safeApprove(target, 0);
        if (input.balanceOf(address(this)) + o.amount != beforeInput) revert TradeFailed();
        uint256 received = output.balanceOf(address(this)) - beforeOutput;
        if (received < minimum) revert TradeFailed();
        output.safeTransfer(o.recipient, received);
        net = output.balanceOf(o.recipient) - recipientBefore;
        if (net < minimum || net < o.minimum || output.balanceOf(address(this)) != beforeOutput) revert TradeFailed();
    }
}
