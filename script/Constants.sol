// SPDX-License-Identifier: BUSL-1.1
pragma solidity >=0.8.19 <0.9.0;

/// @notice Constants used by Create3 deployment scripts
abstract contract Constants {
    // 01 - 39 is reserved for use by superchain contracts

    // 40 - 50 is reserved for use by slipstream contracts

    // 51 - 59 is reserved for use by superchain contracts

    // 60 - 70 is reserved for use by universal router contracts
    bytes11 public constant UNIVERSAL_ROUTER_ENTROPY = 0x0000000000000000000060;
    bytes11 public constant UNIVERSAL_ROUTER_ENTROPY_V2 = 0x0000000000000000000061;
    bytes11 public constant UNIVERSAL_ROUTER_ENTROPY_V3 = 0x0001000000000000000060;
    bytes11 public constant UNIVERSAL_ROUTER_ENTROPY_V4 = 0x0001000000000000000061;
    // V5 (0xcAF22ce31298CF2BF1D152862F80216478ad7c67) and V6 (0xFe26a73E9afD14373Af3d386f480286A5012a4AA) salts are occupied
    bytes11 public constant UNIVERSAL_ROUTER_ENTROPY_V5 = 0x0002000000000000000060;
    bytes11 public constant UNIVERSAL_ROUTER_ENTROPY_V6 = 0x0002000000000000000061;
    bytes11 public constant UNIVERSAL_ROUTER_ENTROPY_V7 = 0x0003000000000000000060;
    bytes11 public constant UNIVERSAL_ROUTER_ENTROPY_V8 = 0x0003000000000000000061;
    // 0xff version byte keeps test deployments out of the production sequence
    bytes11 public constant UNIVERSAL_ROUTER_ENTROPY_TEST_V1 = 0x00ff000000000000000060;

    bytes11 public constant UNIVERSAL_ROUTER_ENTROPY_AGGREGATOR_SPIKE = 0x00ff000000000000000061;

    bytes11 public constant PERMIT2_ENTROPY = 0x0000000000000000000069;
    bytes11 public constant UNSUPPORTED_PROTOCOL_ENTROPY = 0x0000000000000000000070;
}
