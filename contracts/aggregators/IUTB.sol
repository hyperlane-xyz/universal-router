// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.24;

struct SwapParams {
    uint256 amountIn;
    uint256 amountOut;
    uint256 dustOut;
    address tokenIn;
    address tokenOut;
    uint8 direction;
    address refund;
    bytes additionalArgs;
}

struct SwapInstructions {
    uint8 swapperId;
    SwapParams swapParams;
}

struct SwapAndExecuteInstructions {
    SwapInstructions swapInstructions;
    address target;
    address paymentOperator;
    address refund;
    uint256 executionFee;
    bytes payload;
    bytes32 txId;
}

struct Fee {
    address recipient;
    address token;
    uint256 amount;
}

struct FeeData {
    bytes4 appId;
    bytes4 affiliateId;
    uint256 bridgeFee;
    uint256 deadline;
    uint256 chainId;
    Fee[] appFees;
}

interface IUTB {
    function executor() external view returns (address);
    function isActive() external view returns (bool);
    function swappers(uint8 id) external view returns (address);
    function feeManager() external view returns (address);
    function swapAndExecute(SwapAndExecuteInstructions calldata, FeeData calldata, bytes calldata) external payable;
}
