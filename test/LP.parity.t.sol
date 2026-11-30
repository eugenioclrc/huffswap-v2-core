// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import {Test, Vm} from "forge-std/Test.sol";
import {compile, deployPair} from "./Deploy.sol";
import {MockERC20} from "forge-std/mocks/MockERC20.sol";
import {ILPToken} from "src/interfaces/ILPToken.sol";
import {IERC20} from "src/interfaces/IERC20.sol";

using {compile} for Vm;

/// Runs the same operation on UniswapV2Pair and HuffSwap and requires identical logs (in order) and return values.
contract ParityTest is Test {
    address constant FACTORY = 0xc00FFEC00ffEc00FfEC00fFeC00fFEc00ffeC00f;
    address constant TOKEN0 = 0xBEeFbeefbEefbeEFbeEfbEEfBEeFbeEfBeEfBeef;
    address constant TOKEN1 = 0xC0Dec0dec0DeC0Dec0dEc0DEC0DEC0DEC0DEC0dE;
    uint256 constant TOTAL_SUPPLY_SLOT = 0x010000000000000000000000000000000000000000;

    ILPToken lptoken;
    ILPToken uni;
    address factoryUni = makeAddr("FACTORY_UNI");
    address lp = makeAddr("LP");
    address alice = makeAddr("ALICE");

    function setUp() public {
        ILPToken _token = ILPToken(deployPair(vm, "src/LPToken.huff", FACTORY, TOKEN0, TOKEN1));
        lptoken = _token;

        vm.mockCall(factoryUni, abi.encodeWithSignature("feeTo()"), abi.encode(factoryUni));
        vm.startPrank(factoryUni);
        uni = ILPToken(deployCode("test/UniswapV2Pair.json"));
        (bool s,) = address(uni).call(abi.encodeWithSignature("initialize(address,address)", TOKEN0, TOKEN1));
        require(s, "UniswapV2Pair: failed to initialize");
        vm.stopPrank();

        address _mock = address(new MockERC20());
        vm.etch(TOKEN0, _mock.code);
        vm.etch(TOKEN1, _mock.code);
        MockERC20(TOKEN0).initialize("Token 0", "tkn0", 18);
        MockERC20(TOKEN1).initialize("Token 1", "tkn1", 18);
        deal(TOKEN0, address(this), type(uint128).max);
        deal(TOKEN1, address(this), type(uint128).max);
    }

    // ---------- helpers ----------

    function _fundBoth(uint256 amount0, uint256 amount1) internal {
        if (amount0 > 0) {
            IERC20(TOKEN0).transfer(address(uni), amount0);
            IERC20(TOKEN0).transfer(address(lptoken), amount0);
        }
        if (amount1 > 0) {
            IERC20(TOKEN1).transfer(address(uni), amount1);
            IERC20(TOKEN1).transfer(address(lptoken), amount1);
        }
    }

    function _map(bytes32 t) internal view returns (bytes32) {
        if (t == bytes32(uint256(uint160(address(uni))))) return bytes32(uint256(uint160(address(lptoken))));
        if (t == bytes32(uint256(uint160(factoryUni)))) return bytes32(uint256(uint160(FACTORY)));
        return t;
    }

    function _assertSameLogs(Vm.Log[] memory u, Vm.Log[] memory h) internal view {
        assertEq(h.length, u.length, "log count");
        for (uint256 i; i < u.length; i++) {
            string memory at = string.concat("log ", vm.toString(i));
            assertEq(h[i].emitter, address(uint160(uint256(_map(bytes32(uint256(uint160(u[i].emitter))))))), at);
            assertEq(h[i].topics.length, u[i].topics.length, at);
            for (uint256 j; j < u[i].topics.length; j++) {
                assertEq(h[i].topics[j], _map(u[i].topics[j]), at);
            }
            assertEq(h[i].data, u[i].data, at);
        }
    }

    function _mintBoth(address to) internal returns (uint256 liquidity) {
        vm.recordLogs();
        uint256 lu = uni.mint(to);
        Vm.Log[] memory logsU = vm.getRecordedLogs();
        uint256 lh = lptoken.mint(to);
        Vm.Log[] memory logsH = vm.getRecordedLogs();
        _assertSameLogs(logsU, logsH);
        assertEq(lh, lu, "mint return");
        liquidity = lh;
    }

    function _swapBoth(uint256 out0, uint256 out1, address to, bytes memory data) internal {
        vm.recordLogs();
        uni.swap(out0, out1, to, data);
        Vm.Log[] memory logsU = vm.getRecordedLogs();
        lptoken.swap(out0, out1, to, data);
        Vm.Log[] memory logsH = vm.getRecordedLogs();
        _assertSameLogs(logsU, logsH);
        _assertSameState();
    }

    function _burnBoth(address to) internal {
        vm.recordLogs();
        (uint256 u0, uint256 u1) = uni.burn(to);
        Vm.Log[] memory logsU = vm.getRecordedLogs();
        (uint256 h0, uint256 h1) = lptoken.burn(to);
        Vm.Log[] memory logsH = vm.getRecordedLogs();
        _assertSameLogs(logsU, logsH);
        assertEq(h0, u0, "burn amount0");
        assertEq(h1, u1, "burn amount1");
        _assertSameState();
    }

    function _assertSameState() internal view {
        (uint112 ur0, uint112 ur1, uint32 ut) = uni.getReserves();
        (uint112 hr0, uint112 hr1, uint32 ht) = lptoken.getReserves();
        assertEq(hr0, ur0, "reserve0");
        assertEq(hr1, ur1, "reserve1");
        assertEq(ht, ut, "blockTimestampLast");
        assertEq(lptoken.kLast(), uni.kLast(), "kLast");
        assertEq(lptoken.price0CumulativeLast(), uni.price0CumulativeLast(), "price0CumulativeLast");
        assertEq(lptoken.price1CumulativeLast(), uni.price1CumulativeLast(), "price1CumulativeLast");
        assertEq(lptoken.totalSupply(), uni.totalSupply(), "totalSupply");
    }

    function _seed() internal {
        _fundBoth(1000 ether, 1000 ether);
        _mintBoth(lp);
    }

    /// flash swap callback: repay the borrowed token0 plus the fee
    function uniswapV2Call(address, uint256 amount0Out, uint256 amount1Out, bytes calldata) external {
        if (amount0Out > 0) IERC20(TOKEN0).transfer(msg.sender, amount0Out * 1004 / 1000 + 1);
        if (amount1Out > 0) IERC20(TOKEN1).transfer(msg.sender, amount1Out * 1004 / 1000 + 1);
    }

    // ---------- parity ----------

    function test_parity_mint() public {
        _seed();
        _assertSameState();
        vm.warp(block.timestamp + 100);
        _fundBoth(10 ether, 20 ether);
        _mintBoth(alice);
        _assertSameState();
    }

    function test_parity_swaps() public {
        _seed();
        vm.warp(block.timestamp + 10);
        _fundBoth(1 ether, 0);
        _swapBoth(0, 0.9 ether, alice, "");
        _fundBoth(0, 1 ether);
        _swapBoth(0.9 ether, 0, alice, "");
        vm.warp(block.timestamp + 10);
        _swapBoth(0.1 ether, 0, address(this), "GM");
        _swapBoth(0, 0.1 ether, address(this), "GM");
    }

    function test_parity_burnWithFee() public {
        _seed();
        vm.warp(block.timestamp + 10);
        _fundBoth(10 ether, 0);
        _swapBoth(0, 9 ether, alice, "");
        vm.warp(block.timestamp + 10);
        vm.startPrank(lp);
        uni.transfer(address(uni), 1 ether);
        lptoken.transfer(address(lptoken), 1 ether);
        vm.stopPrank();
        _burnBoth(alice);
        assertEq(lptoken.balanceOf(FACTORY), uni.balanceOf(factoryUni), "fee");
        assertGt(lptoken.balanceOf(FACTORY), 0, "fee minted");
    }

    /// _mintFee must not mint (nor emit) when the fee rounds down to zero
    function test_parity_mintFeeRoundsToZero() public {
        _fundBoth(1e6, 1e6);
        _mintBoth(lp);
        _fundBoth(10, 0);
        uni.sync();
        lptoken.sync();
        _fundBoth(1000, 1000);
        _mintBoth(alice);
        assertEq(lptoken.balanceOf(FACTORY), 0);
    }

    /// K check is `>=` in UniswapV2: a swap that keeps K exactly equal succeeds
    function test_parity_swapExactK() public {
        _fundBoth(997e6, 1000001e6);
        _mintBoth(lp);
        _fundBoth(1000, 0);
        _swapBoth(0, 1e6, alice, "");
    }

    /// burn requires both amounts > 0
    function test_parity_burnOneSideZeroReverts() public {
        _fundBoth(1e18, 1e6);
        _mintBoth(lp);
        vm.startPrank(lp);
        uni.transfer(address(uni), 1e5);
        lptoken.transfer(address(lptoken), 1e5);
        vm.stopPrank();
        vm.expectRevert("UniswapV2: INSUFFICIENT_LIQUIDITY_BURNED");
        uni.burn(alice);
        vm.expectRevert(ILPToken.InsufficientLiquidityBurned.selector);
        lptoken.burn(alice);
    }

    // ---------- dirty calldata ----------

    function test_mintDirtyTo_totalSupplySlot() public {
        _fundBoth(1000 ether, 1000 ether);
        (bool ok, bytes memory ret) = address(lptoken).call(abi.encodeWithSelector(ILPToken.mint.selector, TOTAL_SUPPLY_SLOT));
        assertTrue(ok);
        uint256 liquidity = abi.decode(ret, (uint256));
        assertEq(lptoken.totalSupply(), 1000 + liquidity);
    }

    function test_mintDirtyTo_allowanceSlot() public {
        address victim = makeAddr("VICTIM");
        address attacker = makeAddr("ATTACKER");
        _fundBoth(1000 ether, 1000 ether);
        uint256 slot = uint256(keccak256(abi.encode(attacker, victim)));
        (bool ok,) = address(lptoken).call(abi.encodeWithSelector(ILPToken.mint.selector, slot));
        assertTrue(ok);
        assertEq(lptoken.allowance(victim, attacker), 0);
    }

    // ---------- dispatcher ----------

    function test_unknownSelectorReverts(bytes4 sig) public {
        bytes4[29] memory known = [
            bytes4(0x022c0d9f),
            bytes4(0x095ea7b3),
            bytes4(0x01ffc9a7),
            bytes4(0x06fdde03),
            bytes4(0x0902f1ac),
            bytes4(0x23b872dd),
            bytes4(0x1296ee62),
            bytes4(0x18160ddd),
            bytes4(0x0dfe1681),
            bytes4(0x313ce567),
            bytes4(0x3177029f),
            bytes4(0x4000aea0),
            bytes4(0x6a627842),
            bytes4(0x5909c0d5),
            bytes4(0x5a3d5493),
            bytes4(0x89afcb44),
            bytes4(0x70a08231),
            bytes4(0x7464fc3d),
            bytes4(0xbc25cf77),
            bytes4(0x95d89b41),
            bytes4(0xa9059cbb),
            bytes4(0xba9a7a56),
            bytes4(0xc1d34b89),
            bytes4(0xd21220a7),
            bytes4(0xcae9ca51),
            bytes4(0xd8fbe994),
            bytes4(0xc45a0155),
            bytes4(0xdd62ed3e),
            bytes4(0xfff6cae9)
        ];
        for (uint256 i; i < known.length; i++) {
            vm.assume(sig != known[i]);
        }
        (bool ok, bytes memory ret) = address(lptoken).call(abi.encodePacked(sig, new bytes(0x80)));
        assertFalse(ok);
        assertEq(ret, abi.encodeWithSignature("SelectorNotFound()"));
    }

    // ---------- gas (huff only, deterministic, read via forge snapshot) ----------

    function _seedHuff() internal {
        IERC20(TOKEN0).transfer(address(lptoken), 1000 ether);
        IERC20(TOKEN1).transfer(address(lptoken), 1000 ether);
        lptoken.mint(lp);
        IERC20(TOKEN0).transfer(address(lptoken), 1 ether);
    }

    function test_gas_swapSameBlock() public {
        _seedHuff();
        lptoken.swap(0, 0.9 ether, alice, "");
    }

    function test_gas_swapNextBlock() public {
        _seedHuff();
        vm.warp(block.timestamp + 12);
        lptoken.swap(0, 0.9 ether, alice, "");
    }

    function test_gas_burn() public {
        _seedHuff();
        vm.warp(block.timestamp + 12);
        vm.prank(lp);
        lptoken.transfer(address(lptoken), 1 ether);
        lptoken.burn(alice);
    }

    function test_gas_getReserves() public view {
        lptoken.getReserves();
    }

    function test_gas_transfer() public {
        _seedHuff();
        vm.prank(lp);
        lptoken.transfer(alice, 1 ether);
    }
}
