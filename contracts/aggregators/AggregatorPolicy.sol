// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.24;

import {
    IAggregatorPolicy,
    IAggregatorValidator,
    ExecutionProfile,
    ExactInputOrder
} from '../interfaces/IAggregatorPolicy.sol';

/// @notice Constructor-only staging policy. No administrator, upgrades or token permissions.
/// @dev The policy address and chain are part of every profile ID. The payout is the predicted router.
contract AggregatorPolicy is IAggregatorPolicy {
    address public immutable payout;
    mapping(bytes32 => ExecutionProfile) public profiles;

    error InvalidProfile();
    error InvalidOrder();

    constructor(address receiver, ExecutionProfile[] memory entries) {
        if (receiver == address(0) || entries.length == 0) revert InvalidProfile();
        payout = receiver;
        for (uint256 i; i < entries.length; i++) {
            ExecutionProfile memory p = entries[i];
            bytes32 id = keccak256(abi.encode(block.chainid, address(this), p));
            if (
                p.validator.code.length == 0 || p.target.code.length == 0 || p.input.code.length == 0
                    || p.output.code.length == 0 || p.input == p.output || p.target == receiver || p.target == address(this)
                    || p.selector == 0 || p.attemptGas < 500_000 || p.attemptGas > 5_000_000
                    || profiles[id].target != address(0)
            ) revert InvalidProfile();
            profiles[id] = p;
        }
    }

    function terms(bytes32 id) external view returns (address, address, address, uint32) {
        ExecutionProfile storage p = profiles[id];
        if (msg.sender != payout || p.target == address(0)) revert InvalidProfile();
        return (p.input, p.output, p.target, p.attemptGas);
    }

    /// @dev Shared by the quote engine and the isolated attempt. UTB checks the signature during execution.
    function preview(ExactInputOrder calldata o, bytes calldata data) external view returns (uint256 minimum) {
        ExecutionProfile memory p = profiles[o.profile];
        if (
            block.timestamp >= o.deadline || o.amount == 0 || o.minimum == 0 || o.recipient == address(0)
                || o.recipient == payout || o.recipient == address(this) || p.target == address(0) || data.length < 4
                || data.length > 48000 || bytes4(data[:4]) != p.selector
        ) {
            revert InvalidOrder();
        }
        minimum = IAggregatorValidator(p.validator).validate(p, o, data, payout);
        if (minimum < o.minimum) minimum = o.minimum;
    }
}
