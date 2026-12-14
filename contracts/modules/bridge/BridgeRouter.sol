// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.24;

import {ERC20} from 'solmate/src/tokens/ERC20.sol';
import {SafeTransferLib} from 'solmate/src/utils/SafeTransferLib.sol';
import {TypeCasts} from '@hyperlane/core/contracts/libs/TypeCasts.sol';
import {ITokenBridge, Quote, ITokenFee} from '@hyperlane/core/contracts/interfaces/ITokenBridge.sol';

import {ICrossCollateralRouter} from '../../interfaces/external/ICrossCollateralRouter.sol';
import {IXVeloTokenBridge} from '../../interfaces/external/IXVeloTokenBridge.sol';
import {BridgeTypes} from '../../libraries/BridgeTypes.sol';
import {Constants} from '../../libraries/Constants.sol';
import {Permit2Payments} from './../Permit2Payments.sol';

/// @title BridgeRouter
/// @notice Handles cross-chain bridging operations
abstract contract BridgeRouter is Permit2Payments {
    using SafeTransferLib for ERC20;

    error InvalidTokenAddress();
    error InvalidRecipient();
    error InvalidTargetRouter();
    error UnexpectedBridgeAmount();
    error InvalidBridgeType(uint8 bridgeType);
    error TokenFeeExceedsMax(uint256 tokenFee, uint256 maxTokenFee);

    uint256 public constant OPTIMISM_CHAIN_ID = 10;

    /// @notice Send tokens x-chain using the selected bridge
    /// @param bridgeType The type of bridge to use
    /// @param sender The address initiating the bridge
    /// @param recipient The recipient on the destination chain (bytes32 — EVM address left-padded or Solana pubkey)
    /// @param token The token to be bridged
    /// @param bridge The bridge used for the token
    /// @param amount The amount to bridge
    /// @param msgFee The fee to pay for message bridging
    /// @param maxTokenFee The maximum acceptable fee for token bridging
    /// @param domain The destination domain
    /// @param payer The address to pay for the transfer
    /// @param targetRouter The destination collateral router for cross-collateral transfers
    /// @param expectedBridgeAmount Optional exact source principal after fees for an equal-decimal CCR path.
    function bridgeToken(
        uint8 bridgeType,
        address sender,
        bytes32 recipient,
        address token,
        address bridge,
        uint256 amount,
        uint256 msgFee,
        uint256 maxTokenFee,
        uint32 domain,
        address payer,
        bytes32 targetRouter,
        uint256 expectedBridgeAmount
    ) internal {
        if (recipient == bytes32(0)) revert InvalidRecipient();
        if (bridgeType != BridgeTypes.HYP_CROSS_COLLATERAL && (targetRouter != bytes32(0) || expectedBridgeAmount != 0))
        {
            revert InvalidTargetRouter();
        }

        if (bridgeType == BridgeTypes.HYP_XERC20) {
            prepareTokensForBridge({_token: token, _bridge: bridge, _payer: payer, _amount: amount});

            executeHypBridge(bridge, recipient, amount, msgFee, domain, bytes32(0));
            ERC20(token).safeApprove({to: bridge, amount: 0});
        } else if (bridgeType == BridgeTypes.XVELO) {
            address _bridgeToken = block.chainid == OPTIMISM_CHAIN_ID
                ? IXVeloTokenBridge(bridge).erc20()
                : IXVeloTokenBridge(bridge).xerc20();
            if (_bridgeToken != token) revert InvalidTokenAddress();

            prepareTokensForBridge({_token: token, _bridge: bridge, _payer: payer, _amount: amount});

            executeXVELOBridge({
                bridge: bridge,
                sender: sender,
                recipient: recipient,
                amount: amount,
                msgFee: msgFee,
                domain: domain
            });
            ERC20(token).safeApprove({to: bridge, amount: 0});
        } else if (bridgeType == BridgeTypes.HYP_ERC20_COLLATERAL) {
            uint256 bridgeAmount = quoteExactInputBridgeAmount(bridge, token, recipient, amount, domain, bytes32(0));
            uint256 tokenFee = amount - bridgeAmount;
            if (tokenFee > maxTokenFee) revert TokenFeeExceedsMax(tokenFee, maxTokenFee);

            // Native (HypNative) path: token == Constants.ETH. Forward the full native `amount`
            // to transferRemote — it covers bridgeAmount + all fees. No ERC20 pull/approve.
            if (token == Constants.ETH) {
                executeHypBridge(bridge, recipient, bridgeAmount, amount, domain, bytes32(0));
            } else {
                prepareTokensForBridge({_token: token, _bridge: bridge, _payer: payer, _amount: amount});
                executeHypBridge(bridge, recipient, bridgeAmount, msgFee, domain, bytes32(0));
                ERC20(token).safeApprove({to: bridge, amount: 0});
            }
        } else if (bridgeType == BridgeTypes.HYP_CROSS_COLLATERAL) {
            if (targetRouter == bytes32(0)) revert InvalidTargetRouter();
            if (token == Constants.ETH) revert InvalidTokenAddress();

            uint256 bridgeAmount = quoteExactInputBridgeAmount(bridge, token, recipient, amount, domain, targetRouter);
            if (expectedBridgeAmount != 0 && bridgeAmount != expectedBridgeAmount) revert UnexpectedBridgeAmount();
            uint256 tokenFee = amount - bridgeAmount;
            if (tokenFee > maxTokenFee) revert TokenFeeExceedsMax(tokenFee, maxTokenFee);

            prepareTokensForBridge({_token: token, _bridge: bridge, _payer: payer, _amount: amount});
            executeHypBridge(bridge, recipient, bridgeAmount, msgFee, domain, targetRouter);
            ERC20(token).safeApprove({to: bridge, amount: 0});
        } else {
            revert InvalidBridgeType({bridgeType: bridgeType});
        }
    }

    /// @dev Executes a Hyperlane transfer to the default or explicitly selected destination router.
    /// @param bridge The Hyperlane token bridge on the source chain
    /// @param recipient The account receiving the tokens on the destination chain
    /// @param amount The amount to bridge in source token units, excluding fees
    /// @param msgFee The native value forwarded to the bridge, including the principal for HypNative
    /// @param domain The destination Hyperlane domain
    /// @param targetRouter The enrolled destination router, or zero to use the default for the domain
    function executeHypBridge(
        address bridge,
        bytes32 recipient,
        uint256 amount,
        uint256 msgFee,
        uint32 domain,
        bytes32 targetRouter
    ) private {
        if (targetRouter == bytes32(0)) {
            ITokenBridge(bridge).transferRemote{value: msgFee}({
                _destination: domain,
                _recipient: recipient,
                _amount: amount
            });
        } else {
            ICrossCollateralRouter(bridge).transferRemoteTo{value: msgFee}(domain, recipient, amount, targetRouter);
        }
    }

    /// @dev Executes bridge transfer via XVELO TokenBridge (EVM-only; Solana not supported)
    function executeXVELOBridge(
        address bridge,
        address sender,
        bytes32 recipient,
        uint256 amount,
        uint256 msgFee,
        uint32 domain
    ) private {
        IXVeloTokenBridge(bridge).sendToken{value: msgFee}({
            _recipient: TypeCasts.bytes32ToAddress(recipient),
            _amount: amount,
            _domain: domain,
            _refundAddress: sender
        });
    }

    /// @dev Estimates the principal from the total input; integer rounding can leave token dust.
    /// Requires internal (quotes[1]) and external (quotes[2]) fees to scale linearly over the input range.
    /// Reachable fee caps and nonlinear fees are unsupported and can cause the transfer to revert.
    /// The IGP fee (quotes[0]) is fixed and deducted from available amount if token-denominated.
    /// @param bridge The HypERC20Collateral bridge address
    /// @param token The collateral token address
    /// @param recipient The recipient on the destination chain (bytes32)
    /// @param amount The total token amount the user provides
    /// @param domain The destination domain
    /// @param targetRouter The explicit destination router, or zero for the default route
    /// @return bridgeAmount The amount to pass to transferRemote
    function quoteExactInputBridgeAmount(
        address bridge,
        address token,
        bytes32 recipient,
        uint256 amount,
        uint32 domain,
        bytes32 targetRouter
    ) internal view returns (uint256 bridgeAmount) {
        Quote[] memory quotes = targetRouter == bytes32(0)
            ? ITokenFee(bridge).quoteTransferRemote(domain, recipient, amount)
            : ICrossCollateralRouter(bridge).quoteTransferRemoteTo(domain, recipient, amount, targetRouter);
        uint256 igpTokenFee = (quotes[0].token == token) ? quotes[0].amount : 0;
        uint256 linearQuotedTokens = quotes[1].amount + quotes[2].amount;
        bridgeAmount = ((amount - igpTokenFee) * amount) / linearQuotedTokens;
    }

    /// @dev Moves the tokens from sender to this contract then approves the bridge
    function prepareTokensForBridge(address _token, address _bridge, address _payer, uint256 _amount) private {
        if (_payer != address(this)) {
            payOrPermit2Transfer({token: _token, payer: _payer, recipient: address(this), amount: _amount});
        }
        ERC20(_token).safeApprove({to: _bridge, amount: _amount});
    }
}
