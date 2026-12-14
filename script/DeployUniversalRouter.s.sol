// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import 'forge-std/console.sol';
import 'forge-std/Script.sol';
import {RouterDeployParameters} from 'contracts/types/RouterDeployParameters.sol';
import {UnsupportedProtocol} from 'contracts/deploy/UnsupportedProtocol.sol';
import {UniversalRouter} from 'contracts/UniversalRouter.sol';
import {ICreateX} from 'contracts/interfaces/external/ICreateX.sol';
import {CreateXLibrary} from 'contracts/libraries/CreateXLibrary.sol';
import {Constants} from 'script/Constants.sol';

abstract contract DeployUniversalRouter is Script, Constants {
    using CreateXLibrary for bytes11;

    error InvalidAddress(address expected, address output);
    error InvalidOutputFilename();

    struct DeploymentParameters {
        address weth9;
        address v2Factory;
        address v3Factory;
        bytes32 pairInitCodeHash;
        bytes32 poolInitCodeHash;
        address v4PoolManager;
        address veloV2Factory;
        address veloCLFactory;
        bytes32 veloV2InitCodeHash;
        bytes32 veloCLInitCodeHash;
        address veloCLFactory2;
        bytes32 veloCLInitCodeHash2;
        address veloCLFactory3;
        bytes32 veloCLInitCodeHash3;
    }

    DeploymentParameters internal params;
    RouterDeployParameters internal routerParams;
    UniversalRouter public router;

    // Canonical Uniswap Permit2 — deployed on all target chains, no custom deploy needed.
    address public permit2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;
    // Computed from deployer + UNSUPPORTED_PROTOCOL_ENTROPY at run time — do not hardcode.
    address public unsupported;

    // TODO: replace with Hyperlane deployer once available
    address public deployer = 0x1cFd6A81e98de59e3eeB3AE35c3cb13FCb586E1E;

    address constant UNSUPPORTED_PROTOCOL = address(0);
    bytes32 constant BYTES32_ZERO = bytes32(0);

    ICreateX public cx = ICreateX(0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed);

    bool public isTest = false;
    string public outputFilename = '';
    bytes11 public routerEntropy = UNIVERSAL_ROUTER_ENTROPY_AGGREGATOR_SPIKE;

    // set values for params and unsupported
    function setUp() public virtual;

    function run() external virtual {
        unsupported = UNSUPPORTED_PROTOCOL_ENTROPY.computeCreate3Address({_deployer: deployer});
        vm.startBroadcast(deployer);

        if (unsupported.code.length == 0) {
            unsupported = cx.deployCreate3({
                salt: UNSUPPORTED_PROTOCOL_ENTROPY.calculateSalt({_deployer: deployer}),
                initCode: abi.encodePacked(type(UnsupportedProtocol).creationCode)
            });
            console.log('UnsupportedProtocol deployed:', unsupported);
        } else {
            console.log('UnsupportedProtocol already deployed:', unsupported);
        }

        routerParams = RouterDeployParameters({
            aggregatorPolicy: address(0),
            permit2: permit2,
            weth9: mapUnsupported(params.weth9),
            v2Factory: mapUnsupported(params.v2Factory),
            v3Factory: mapUnsupported(params.v3Factory),
            pairInitCodeHash: params.pairInitCodeHash,
            poolInitCodeHash: params.poolInitCodeHash,
            v4PoolManager: mapUnsupported(params.v4PoolManager),
            veloV2Factory: mapUnsupported(params.veloV2Factory),
            veloCLFactory: mapUnsupported(params.veloCLFactory),
            veloV2InitCodeHash: params.veloV2InitCodeHash,
            veloCLInitCodeHash: params.veloCLInitCodeHash,
            veloCLFactory2: mapUnsupported(params.veloCLFactory2),
            veloCLInitCodeHash2: params.veloCLInitCodeHash2,
            veloCLFactory3: mapUnsupported(params.veloCLFactory3),
            veloCLInitCodeHash3: params.veloCLInitCodeHash3
        });

        deploy();

        logParams();
        logOutput();

        console.log('Universal Router Deployed:', address(router));
        vm.stopBroadcast();
    }

    function deploy() internal virtual {
        address computedRouter = routerEntropy.computeCreate3Address({_deployer: deployer});

        if (computedRouter.code.length == 0) {
            router = UniversalRouter(
                payable(cx.deployCreate3({
                        salt: routerEntropy.calculateSalt({_deployer: deployer}),
                        initCode: abi.encodePacked(type(UniversalRouter).creationCode, abi.encode(routerParams))
                    }))
            );
        } else {
            router = UniversalRouter(payable(computedRouter));
            console.log('Universal Router already deployed:', address(router));
        }

        checkAddress({_entropy: routerEntropy, _output: address(router)});
    }

    function logParams() internal view {
        if (isTest) return;
        console.log('permit2:', permit2);
        console.log('weth9:', params.weth9);
        console.log('v2Factory:', params.v2Factory);
        console.log('v3Factory:', params.v3Factory);
        console.log('v4PoolManager:', params.v4PoolManager);
        console.log('veloV2Factory:', params.veloV2Factory);
    }

    function mapUnsupported(address protocol) internal view returns (address) {
        return protocol == address(0) ? unsupported : protocol;
    }

    /// @dev Check if the computed address matches the address produced by the deployment
    function checkAddress(bytes11 _entropy, address _output) internal view {
        address computedAddress = _entropy.computeCreate3Address({_deployer: deployer});
        if (computedAddress != _output) {
            revert InvalidAddress(computedAddress, _output);
        }
    }

    function verifyCreate3() internal view {
        /// if not run locally
        if (block.chainid != 31337) {
            uint256 size;
            address contractAddress = address(cx);
            assembly {
                size := extcodesize(contractAddress)
            }

            bytes memory bytecode = new bytes(size);
            assembly {
                extcodecopy(contractAddress, add(bytecode, 32), 0, size)
            }

            assert(keccak256(bytecode) == bytes32(0xbd8a7ea8cfca7b4e5f5041d7d4b17bc317c5ce42cfbc42066a00cf26b43eb53f));
        }
    }

    function logOutput() internal {
        if (isTest) return;
        string memory root = vm.projectRoot();
        string memory path = string(abi.encodePacked(root, '/deployment-addresses/', outputFilename));
        if (keccak256(bytes(outputFilename)) == keccak256(bytes(''))) revert InvalidOutputFilename();
        /// @dev This might overwrite an existing output file
        vm.writeJson(vm.serializeAddress('', 'Permit2', permit2), path);
        vm.writeJson(vm.serializeAddress('', 'UniversalRouter', address(router)), path);
        vm.writeJson(vm.serializeAddress('', 'UnsupportedProtocol', unsupported), path);
    }
}
