// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.24;

import {IERC20} from '@openzeppelin/contracts/token/ERC20/IERC20.sol';
import {IAggregatorValidator, ExecutionProfile, ExactInputOrder} from '../interfaces/IAggregatorPolicy.sol';
import {IUTB, SwapParams, SwapAndExecuteInstructions, FeeData} from './IUTB.sol';

interface ISwapper {
    function utb() external view returns (address);
    function uniswap_router() external view returns (address);
}

interface ISettlerRegistry {
    function ownerOf(uint256 id) external view returns (address);
    function prev(uint128 id) external view returns (address);
}

struct UtbConfig {
    IUTB utb;
    address feeManager;
    address executor;
    address uni;
    address anySwapper;
    address uniRouter;
    address allowanceHolder;
    ISettlerRegistry registry;
}

/// @dev A route key binds the registered swapper, downstream contract and method.
/// No general-purpose UTB execution payloads or deposits. UTB verifies the signature at execution.
contract SwapsXyzValidator is IAggregatorValidator {
    UtbConfig private config; // Constructor-only. A different configuration requires a different validator.
    bytes4 internal constant BITGET = 0xd984396a;
    bytes4 internal constant ALLOWANCE_HOLDER = 0x2213bc0b;
    bytes4 internal constant SETTLER = 0x1fff991f;

    error InvalidRoute();

    constructor(UtbConfig memory c) {
        if (
            address(c.utb) == address(0) || c.feeManager == address(0) || c.executor == address(0)
                || c.uni == address(0) || c.anySwapper == address(0) || c.uniRouter == address(0)
        ) revert InvalidRoute();
        config = c;
    }

    function validate(ExecutionProfile calldata p, ExactInputOrder calldata o, bytes calldata data, address payout)
        external
        view
        returns (uint256)
    {
        UtbConfig memory c = config;
        if (
            p.target != address(c.utb) || bytes4(data[:4]) != IUTB.swapAndExecute.selector || !c.utb.isActive()
                || c.utb.feeManager() != c.feeManager || c.utb.executor() != c.executor
        ) revert InvalidRoute();

        (SwapAndExecuteInstructions memory i, FeeData memory fees, bytes memory signature) =
            abi.decode(data[4:], (SwapAndExecuteInstructions, FeeData, bytes));
        SwapParams memory s = i.swapInstructions.swapParams;
        if (
            keccak256(data[4:]) != keccak256(abi.encode(i, fees, signature)) || signature.length != 65
                || s.direction != 0 || s.tokenIn != p.input || s.tokenOut != p.output || s.amountIn != o.amount
                || s.amountOut == 0 || s.dustOut != 0 || s.refund != payout || s.additionalArgs.length == 0
                || i.target != p.output || i.paymentOperator != p.output || i.refund != payout || i.executionFee != 0
                || keccak256(i.payload) != keccak256(abi.encodeCall(IERC20.transfer, (payout, s.amountOut)))
                || fees.chainId != block.chainid || fees.deadline < o.deadline || fees.bridgeFee != 0
                || fees.appFees.length != 0
        ) {
            revert InvalidRoute();
        }

        uint8 id = i.swapInstructions.swapperId;
        address swapper = c.utb.swappers(id);
        if (id > 1 || swapper != (id == 0 ? c.uni : c.anySwapper) || ISwapper(swapper).utb() != p.target) {
            revert InvalidRoute();
        }
        bytes32 route;
        if (id == 0) {
            if (ISwapper(swapper).uniswap_router() != c.uniRouter) revert InvalidRoute();
            _path(s);
            route = keccak256(abi.encode(swapper, c.uniRouter, bytes4(0)));
        } else {
            (address target, bytes memory inner) = abi.decode(s.additionalArgs, (address, bytes));
            if (target.code.length == 0 || keccak256(s.additionalArgs) != keccak256(abi.encode(target, inner))) {
                revert InvalidRoute();
            }
            bytes4 selector = bytes4(inner);
            if (selector == BITGET) _bitget(c, s, inner, o.deadline);
            else if (target == c.allowanceHolder && selector == ALLOWANCE_HOLDER) _zeroEx(c, s, inner);
            else revert InvalidRoute();
            route = keccak256(abi.encode(swapper, target, selector));
        }
        if (route != p.routeKey) revert InvalidRoute();
        return s.amountOut;
    }

    // UniSwapper consumes a packed Uniswap V3 exact-input path. Only standard one-to-three hop paths.
    function _path(SwapParams memory s) private pure {
        bytes memory path = s.additionalArgs;
        if (path.length < 43 || path.length > 89 || (path.length - 20) % 23 != 0) revert InvalidRoute();
        address[4] memory seen;
        for (uint256 i; i < path.length / 23 + 1; ++i) {
            address token;
            uint24 fee;
            assembly ("memory-safe") {
                let ptr := add(add(path, 32), mul(i, 23))
                token := shr(96, mload(ptr))
                fee := shr(232, mload(sub(ptr, 3)))
            }
            if (
                token == address(0) || (i == 0 && token != s.tokenIn)
                    || (i != 0 && fee != 100 && fee != 500 && fee != 3000 && fee != 10000)
            ) revert InvalidRoute();
            for (uint256 j; j < i; ++j) {
                if (seen[j] == token) revert InvalidRoute();
            }
            seen[i] = token;
        }
        if (seen[path.length / 23] != s.tokenOut) revert InvalidRoute();
    }

    function _word(bytes memory data, uint256 i) private pure returns (uint256 value) {
        assembly ("memory-safe") {
            value := mload(add(add(data, 36), mul(i, 32)))
        }
    }

    // UTB authenticates the complete provider call. The opaque venue instructions are not decoded here.
    function _bitget(UtbConfig memory c, SwapParams memory s, bytes memory inner, uint256 deadline) private pure {
        if (
            inner.length < 324 || _word(inner, 0) != 64 || _word(inner, 3) != uint160(s.tokenIn)
                || _word(inner, 4) != uint160(s.tokenOut) || _word(inner, 5) != uint160(c.anySwapper)
                || _word(inner, 6) != s.amountIn || _word(inner, 7) == 0 || _word(inner, 8) < _word(inner, 7)
                || _word(inner, 9) < deadline
        ) revert InvalidRoute();
    }

    // AllowanceHolder.exec(operator, token, amount, target, data) -> Settler.execute(slippage, actions, id).
    // Validate the nested spender as well as the forwarding address, including registry rotation and pause.
    function _zeroEx(UtbConfig memory c, SwapParams memory s, bytes memory inner) private view {
        if (
            inner.length < 360 || _word(inner, 1) != uint160(s.tokenIn) || _word(inner, 2) != s.amountIn
                || _word(inner, 0) != _word(inner, 3) || _word(inner, 3) > type(uint160).max || _word(inner, 4) != 160
        ) revert InvalidRoute();
        address settler = address(uint160(_word(inner, 3)));
        address latest = c.registry.ownerOf(2);
        if (latest == address(0) || settler.code.length == 0 || (settler != latest && settler != c.registry.prev(2))) {
            revert InvalidRoute();
        }
        uint256 size = _word(inner, 5);
        if (size < 164 || inner.length != 196 + ((size + 31) / 32) * 32) revert InvalidRoute();
        bytes4 selector;
        uint256 receiver;
        uint256 output;
        uint256 floor;
        assembly ("memory-safe") {
            let ptr := add(inner, 228)
            selector := mload(ptr)
            receiver := mload(add(ptr, 4))
            output := mload(add(ptr, 36))
            floor := mload(add(ptr, 68))
        }
        if (
            selector != SETTLER || receiver != uint160(c.anySwapper) || output != uint160(s.tokenOut)
                || floor < s.amountOut
        ) revert InvalidRoute();
    }
}
