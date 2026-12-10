// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {DeployUniversalRouter} from '../DeployUniversalRouter.s.sol';

contract DeployCitrea is DeployUniversalRouter {
    function setUp() public override {
        // Citrea mainnet WcBTC predeploy and verified Permit2.
        params.weth9 = 0x3100000000000000000000000000000000000006;
        permit2 = 0x08208a5f56696E7AA3eAF7a307fa63B37bd8e8A5;
        // poolDeployer() and POOL_INIT_CODE_HASH() on the Satsuma Algebra factory:
        // https://explorer.mainnet.citrea.xyz/address/0x10253594A832f967994b44f33411940533302ACb
        params.v3Factory = 0xd7cB0E0692f2D55A17bA81c1fE5501D66774fC4A;
        params.poolInitCodeHash = 0x62441ebe4e4315cf3d49d5957f94d66b253dbabe7006f34ad7f70947e60bf15c;
        outputFilename = 'citrea.json';
    }
}
