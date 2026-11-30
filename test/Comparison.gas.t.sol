// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import {Test, Vm} from "forge-std/Test.sol";
import {compile, deployPair, PairDeployer} from "./Deploy.sol";
import {MockERC20} from "forge-std/mocks/MockERC20.sol";
import {ILPToken} from "src/interfaces/ILPToken.sol";
import {IERC20} from "src/interfaces/IERC20.sol";

using {compile} for Vm;

/// Minimal UniswapV2Factory stand-in: the pair reads feeTo() from storage, as with the real factory.
contract UniFactoryStub {
    address public feeTo;

    constructor(address _feeTo) {
        feeTo = _feeTo;
    }
}

/// Gas per call, HuffSwap vs UniswapV2Pair, from the same state. One test per (operation, pair)
/// so storage starts cold, as in a real transaction. Read with: forge test --mc ComparisonGasTest -vvvv
contract ComparisonGasTest is Test {
    address constant FACTORY = 0xc00FFEC00ffEc00FfEC00fFeC00fFEc00ffeC00f;
    address constant TOKEN0 = 0xBEeFbeefbEefbeEFbeEfbEEfBEeFbeEfBeEfBeef;
    address constant TOKEN1 = 0xC0Dec0dec0DeC0Dec0dEc0DEC0DEC0DEC0DEC0dE;

    ILPToken lptoken;
    ILPToken uni;
    address lp = makeAddr("LP");
    address alice = makeAddr("ALICE");

    function setUp() public {
        ILPToken _token = ILPToken(deployPair(vm, "src/LPToken.huff", FACTORY, TOKEN0, TOKEN1));
        lptoken = _token;

        UniFactoryStub factoryUni = new UniFactoryStub(makeAddr("FEE_TO"));
        vm.startPrank(address(factoryUni));
        uni = ILPToken(deployCode("test/UniswapV2Pair.json"));
        (bool s,) = address(uni).call(abi.encodeWithSignature("initialize(address,address)", TOKEN0, TOKEN1));
        require(s, "UniswapV2Pair: failed to initialize");
        vm.stopPrank();

        address _mock = address(new MockERC20());
        vm.etch(TOKEN0, _mock.code);
        vm.etch(TOKEN1, _mock.code);
        MockERC20(TOKEN0).initialize("Token 0", "tkn0", 18);
        MockERC20(TOKEN1).initialize("Token 1", "tkn1", 18);
        deal(TOKEN0, address(this), 1_000_000 ether);
        deal(TOKEN1, address(this), 1_000_000 ether);

        // same history on both pairs: initial liquidity, a swap (so the fee path is live), a second block
        ILPToken[2] memory pairs = [uni, lptoken];
        for (uint256 i; i < 2; i++) {
            ILPToken p = pairs[i];
            IERC20(TOKEN0).transfer(address(p), 1000 ether);
            IERC20(TOKEN1).transfer(address(p), 1000 ether);
            p.mint(lp);
        }
        vm.warp(block.timestamp + 12);
        for (uint256 i; i < 2; i++) {
            ILPToken p = pairs[i];
            IERC20(TOKEN0).transfer(address(p), 10 ether);
            p.swap(0, 9 ether, alice, "");
        }
        vm.warp(block.timestamp + 12);
    }

    function _record(string memory op, ILPToken p, uint256 gas) internal {
        emit log_named_uint(string.concat(p == uni ? "uni:" : "huff:", op), gas);
    }

    /// flash swap callback: repay token0 plus fee
    function uniswapV2Call(address, uint256 amount0Out, uint256, bytes calldata) external {
        IERC20(TOKEN0).transfer(msg.sender, amount0Out * 1004 / 1000 + 1);
    }

    function test_uni_deployPair() public {
        vm.startPrank(makeAddr("F"));
        uint256 g = gasleft();
        address pair = deployCode("test/UniswapV2Pair.json");
        (bool s,) = pair.call(abi.encodeWithSignature("initialize(address,address)", TOKEN0, TOKEN1));
        require(s);
        emit log_named_uint("uni:deployPair", g - gasleft());
        emit log_named_uint("uni:codesize", pair.code.length);
    }

    function test_huff_deployPair() public {
        // through a factory stand-in, so the measurement includes the parameters() callback
        bytes memory initcode = vm.compile("src/LPToken.huff");
        PairDeployer deployer = new PairDeployer();
        uint256 g = gasleft();
        address pair = deployer.deploy(initcode, TOKEN0, TOKEN1);
        emit log_named_uint("huff:deployPair", g - gasleft());
        emit log_named_uint("huff:codesize", pair.code.length);
    }

    function _swap_firstInBlock(ILPToken p) internal {
        vm.warp(block.timestamp + 12);
        IERC20(TOKEN0).transfer(address(p), 1 ether);
        uint256 g = gasleft();
        p.swap(0, 0.9 ether, alice, "");
        _record("swap_firstInBlock", p, g - gasleft());
    }

    function test_uni_swap_firstInBlock() public {
        _swap_firstInBlock(uni);
    }

    function test_huff_swap_firstInBlock() public {
        _swap_firstInBlock(lptoken);
    }

    function _swap_sameBlock(ILPToken p) internal {
        IERC20(TOKEN0).transfer(address(p), 1 ether);
        p.swap(0, 0.9 ether, alice, "");
        IERC20(TOKEN0).transfer(address(p), 1 ether);
        uint256 g = gasleft();
        p.swap(0, 0.9 ether, alice, "");
        _record("swap_sameBlock", p, g - gasleft());
    }

    function test_uni_swap_sameBlock() public {
        _swap_sameBlock(uni);
    }

    function test_huff_swap_sameBlock() public {
        _swap_sameBlock(lptoken);
    }

    function _swap_flash(ILPToken p) internal {
        vm.warp(block.timestamp + 12);
        uint256 g = gasleft();
        p.swap(1 ether, 0, address(this), "x");
        _record("swap_flash", p, g - gasleft());
    }

    function test_uni_swap_flash() public {
        _swap_flash(uni);
    }

    function test_huff_swap_flash() public {
        _swap_flash(lptoken);
    }

    function _mint(ILPToken p) internal {
        vm.warp(block.timestamp + 12);
        IERC20(TOKEN0).transfer(address(p), 10 ether);
        IERC20(TOKEN1).transfer(address(p), 10 ether);
        uint256 g = gasleft();
        p.mint(alice);
        _record("mint", p, g - gasleft());
    }

    function test_uni_mint() public {
        _mint(uni);
    }

    function test_huff_mint() public {
        _mint(lptoken);
    }

    function _burn(ILPToken p) internal {
        vm.warp(block.timestamp + 12);
        vm.prank(lp);
        p.transfer(address(p), 10 ether);
        uint256 g = gasleft();
        p.burn(alice);
        _record("burn", p, g - gasleft());
    }

    function test_uni_burn() public {
        _burn(uni);
    }

    function test_huff_burn() public {
        _burn(lptoken);
    }

    function _sync(ILPToken p) internal {
        vm.warp(block.timestamp + 12);
        IERC20(TOKEN0).transfer(address(p), 1 ether);
        uint256 g = gasleft();
        p.sync();
        _record("sync", p, g - gasleft());
    }

    function test_uni_sync() public {
        _sync(uni);
    }

    function test_huff_sync() public {
        _sync(lptoken);
    }

    function _skim(ILPToken p) internal {
        IERC20(TOKEN0).transfer(address(p), 1 ether);
        uint256 g = gasleft();
        p.skim(alice);
        _record("skim", p, g - gasleft());
    }

    function test_uni_skim() public {
        _skim(uni);
    }

    function test_huff_skim() public {
        _skim(lptoken);
    }

    function _transfer(ILPToken p) internal {
        vm.prank(lp);
        uint256 g = gasleft();
        p.transfer(alice, 1 ether);
        _record("transfer", p, g - gasleft());
    }

    function test_uni_transfer() public {
        _transfer(uni);
    }

    function test_huff_transfer() public {
        _transfer(lptoken);
    }

    function _approve(ILPToken p) internal {
        vm.prank(lp);
        uint256 g = gasleft();
        p.approve(alice, 1 ether);
        _record("approve", p, g - gasleft());
    }

    function test_uni_approve() public {
        _approve(uni);
    }

    function test_huff_approve() public {
        _approve(lptoken);
    }

    function _transferFrom(ILPToken p) internal {
        vm.prank(lp);
        p.approve(address(this), 10 ether);
        uint256 g = gasleft();
        p.transferFrom(lp, alice, 1 ether);
        _record("transferFrom", p, g - gasleft());
    }

    function test_uni_transferFrom() public {
        _transferFrom(uni);
    }

    function test_huff_transferFrom() public {
        _transferFrom(lptoken);
    }

    function _getReserves(ILPToken p) internal {
        uint256 g = gasleft();
        p.getReserves();
        _record("getReserves", p, g - gasleft());
    }

    function test_uni_getReserves() public {
        _getReserves(uni);
    }

    function test_huff_getReserves() public {
        _getReserves(lptoken);
    }

    function _balanceOf(ILPToken p) internal {
        uint256 g = gasleft();
        p.balanceOf(lp);
        _record("balanceOf", p, g - gasleft());
    }

    function test_uni_balanceOf() public {
        _balanceOf(uni);
    }

    function test_huff_balanceOf() public {
        _balanceOf(lptoken);
    }

    function _allowance(ILPToken p) internal {
        uint256 g = gasleft();
        p.allowance(lp, alice);
        _record("allowance", p, g - gasleft());
    }

    function test_uni_allowance() public {
        _allowance(uni);
    }

    function test_huff_allowance() public {
        _allowance(lptoken);
    }

    function _totalSupply(ILPToken p) internal {
        uint256 g = gasleft();
        p.totalSupply();
        _record("totalSupply", p, g - gasleft());
    }

    function test_uni_totalSupply() public {
        _totalSupply(uni);
    }

    function test_huff_totalSupply() public {
        _totalSupply(lptoken);
    }

    function _token0(ILPToken p) internal {
        uint256 g = gasleft();
        p.token0();
        _record("token0", p, g - gasleft());
    }

    function test_uni_token0() public {
        _token0(uni);
    }

    function test_huff_token0() public {
        _token0(lptoken);
    }

    function _factory(ILPToken p) internal {
        uint256 g = gasleft();
        p.factory();
        _record("factory", p, g - gasleft());
    }

    function test_uni_factory() public {
        _factory(uni);
    }

    function test_huff_factory() public {
        _factory(lptoken);
    }

    function _kLast(ILPToken p) internal {
        uint256 g = gasleft();
        p.kLast();
        _record("kLast", p, g - gasleft());
    }

    function test_uni_kLast() public {
        _kLast(uni);
    }

    function test_huff_kLast() public {
        _kLast(lptoken);
    }

    function _price0CumulativeLast(ILPToken p) internal {
        uint256 g = gasleft();
        p.price0CumulativeLast();
        _record("price0CumulativeLast", p, g - gasleft());
    }

    function test_uni_price0CumulativeLast() public {
        _price0CumulativeLast(uni);
    }

    function test_huff_price0CumulativeLast() public {
        _price0CumulativeLast(lptoken);
    }

    function _name(ILPToken p) internal {
        uint256 g = gasleft();
        p.name();
        _record("name", p, g - gasleft());
    }

    function test_uni_name() public {
        _name(uni);
    }

    function test_huff_name() public {
        _name(lptoken);
    }

    function _decimals(ILPToken p) internal {
        uint256 g = gasleft();
        p.decimals();
        _record("decimals", p, g - gasleft());
    }

    function test_uni_decimals() public {
        _decimals(uni);
    }

    function test_huff_decimals() public {
        _decimals(lptoken);
    }

    function _MINIMUM_LIQUIDITY(ILPToken p) internal {
        uint256 g = gasleft();
        p.MINIMUM_LIQUIDITY();
        _record("MINIMUM_LIQUIDITY", p, g - gasleft());
    }

    function test_uni_MINIMUM_LIQUIDITY() public {
        _MINIMUM_LIQUIDITY(uni);
    }

    function test_huff_MINIMUM_LIQUIDITY() public {
        _MINIMUM_LIQUIDITY(lptoken);
    }
}
