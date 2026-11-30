// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.25;

import {SymTest} from "halmos-cheatcodes/SymTest.sol";
import {Test, Vm} from "forge-std/Test.sol";
import {compile} from "../Deploy.sol";
import {HuffSwapFactory} from "src/Factory.sol";

using {compile} for Vm;

interface IPairView {
    function token0() external view returns (address);
    function token1() external view returns (address);
    function factory() external view returns (address);
}

/// createPair from an empty factory, for any two token addresses
contract FactoryHalmosTest is Test, SymTest {
    HuffSwapFactory f;

    function setUp() public {
        // plain CREATE from the forge artifact: forge turns `new`/creationCode of a contract from
        // another compilation unit into cheatcodes halmos does not support
        string[] memory cmd = new string[](3);
        cmd[0] = "bash";
        cmd[1] = "-c";
        cmd[2] = "jq -r .bytecode.object out/Factory.sol/HuffSwapFactory.json";
        bytes memory c = abi.encodePacked(vm.ffi(cmd), abi.encode(address(this)));
        HuffSwapFactory _f;
        assembly {
            _f := create(0, add(c, 0x20), mload(c))
        }
        f = _f;
    }

    function check_createPair(address a, address b) public {
        (bool ok, bytes memory ret) = address(f).call(abi.encodeCall(f.createPair, (a, b)));
        if (a == b || a == address(0) || b == address(0)) {
            assert(!ok);
            return;
        }
        assert(ok);
        address p = abi.decode(ret, (address));
        (address t0, address t1) = a < b ? (a, b) : (b, a);
        // UniswapV2Library.pairFor
        assert(
            p
                == address(
                    uint160(
                        uint256(
                            keccak256(
                                abi.encodePacked(hex"ff", address(f), keccak256(abi.encodePacked(t0, t1)), f.pairCodeHash())
                            )
                        )
                    )
                )
        );
        assert(f.getPair(a, b) == p && f.getPair(b, a) == p);
        assert(f.allPairsLength() == 1);
        assert(IPairView(p).token0() == t0 && IPairView(p).token1() == t1 && IPairView(p).factory() == address(f));
        (address x, address y) = f.parameters();
        assert(x == address(0) && y == address(0));
        // a pair exists once, in either order
        (ok,) = address(f).call(abi.encodeCall(f.createPair, (b, a)));
        assert(!ok);
    }
}

interface IMath {
    function safeAdd(uint256, uint256) external view returns (uint256);
    function safeSub(uint256, uint256) external view returns (uint256);
    function safeMul(uint256, uint256) external view returns (uint256);
    function mulDiv(uint256, uint256, uint256) external view returns (uint256);
    function sqrt(uint256) external view returns (uint256);
}

/// SafeMath macros (src/libraries/SafeMath.balls) through src/mocks/MathMock.huff
contract MathHalmosTest is Test, SymTest {
    address m;

    function setUp() public {
        bytes memory code = vm.compile("src/mocks/MathMock.huff");
        address _m;
        assembly {
            _m := create(0, add(code, 0x20), mload(code))
        }
        m = _m;
    }

    function _call(bytes memory data) internal view returns (bool ok, uint256 r) {
        bytes memory ret;
        (ok, ret) = m.staticcall(data);
        if (ok) r = abi.decode(ret, (uint256));
    }

    function check_safeAdd(uint256 x, uint256 y) public view {
        (bool ok, uint256 r) = _call(abi.encodeCall(IMath.safeAdd, (x, y)));
        unchecked {
            assert(ok == (x + y >= x));
            if (ok) assert(r == x + y);
        }
    }

    function check_safeSub(uint256 x, uint256 y) public view {
        (bool ok, uint256 r) = _call(abi.encodeCall(IMath.safeSub, (x, y)));
        assert(ok == (y <= x));
        if (ok) assert(r == x - y);
    }

    // safeMul, mulDiv and SQRT time out in the solver at full width; they are fuzzed against solady
    // in test/Math.t.sol and test/invariant/MathEdges.t.sol
}
