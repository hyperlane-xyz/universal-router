// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.24;

interface IAggregatorPolicy {
    function terms(bytes32 profile)
        external
        view
        returns (address input, address output, address target, uint32 attemptGas);
    function preview(ExactInputOrder calldata order, bytes calldata data) external view returns (uint256 minimum);
}

/// @dev All fields are part of the commitment, including the profile (a hash of the registered policy).
struct ExactInputOrder {
    bytes32 profile;
    uint256 amount;
    uint256 minimum;
    address recipient;
    uint256 deadline;
}

struct ExecutionProfile {
    address validator;
    address target; // Also the sole spender. No separate arbitrary allowance target.
    bytes4 selector;
    address input;
    address output;
    bytes32 routeKey;
    uint32 attemptGas;
}

interface IAggregatorValidator {
    /// @return providerMinimum Additional lower bound imposed by the provider.
    function validate(
        ExecutionProfile calldata profile,
        ExactInputOrder calldata order,
        bytes calldata data,
        address payout
    ) external view returns (uint256 providerMinimum);
}
