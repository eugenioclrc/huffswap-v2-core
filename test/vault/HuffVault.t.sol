// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.25;

import {Test, Vm} from "forge-std/Test.sol";
import {MockERC20} from "forge-std/mocks/MockERC20.sol";
import {HuffSwapVault} from "src/vault/HuffSwapVault.sol";
import {VaultLedger} from "src/vault/VaultLedger.sol";
import {IVault} from "./IVault.sol";
import {deployVault} from "../Deploy.sol";
import {LedgerTest} from "./Ledger.t.sol";
import {FeeOnTransferToken, FlakyBalanceToken, FullFeeToken, ExtraInflowToken} from "./mocks.sol";

/// Same call on the Solidity reference and on the Huff port: same success, same return or revert data, same
/// vault logs. Each vault holds its own tokens, so token-side logs only match in count.
abstract contract VaultEquivalence is Test {
    HuffSwapVault sol;
    HuffSwapVault huff;

    function _setUpVaults() internal {
        sol = new HuffSwapVault();
        huff = HuffSwapVault(deployVault(vm));
    }

    function _same(address from, bytes memory data) internal returns (bytes memory ret) {
        (bool okS, bytes memory retS, Vm.Log[] memory logsS) = _call(sol, from, data);
        (bool okH, bytes memory retH, Vm.Log[] memory logsH) = _call(huff, from, data);
        assertEq(okH, okS, "success differs");
        assertEq(retH, retS, "return or revert data differs");
        assertEq(logsH.length, logsS.length, "log count differs");
        for (uint256 i; i < logsS.length; i++) {
            if (logsS[i].emitter != address(sol)) continue;
            assertEq(logsH[i].emitter, address(huff), "log emitter differs");
            assertEq(logsH[i].topics, logsS[i].topics, "log topics differ");
            assertEq(logsH[i].data, logsS[i].data, "log data differs");
        }
        return retS;
    }

    function _call(HuffSwapVault v, address from, bytes memory data)
        private
        returns (bool ok, bytes memory ret, Vm.Log[] memory logs)
    {
        vm.recordLogs();
        vm.prank(from);
        (ok, ret) = address(v).call(data);
        logs = vm.getRecordedLogs();
    }

    /// `amount` for each vault: every call runs twice, once per implementation.
    function _fund(address token, address who, uint256 amount) internal {
        deal(token, who, MockERC20(token).balanceOf(who) + 2 * amount);
        vm.startPrank(who);
        MockERC20(token).approve(address(sol), type(uint256).max);
        MockERC20(token).approve(address(huff), type(uint256).max);
        vm.stopPrank();
    }
}

contract HuffVaultSliceTest is VaultEquivalence {
    MockERC20 token;
    address alice = makeAddr("alice");

    function setUp() public {
        _setUpVaults();
        token = new MockERC20();
        token.initialize("T", "T", 18);
    }

    function _deposit(address who, address t, uint256 amount) internal returns (bytes memory) {
        return _same(who, abi.encodeCall(IVault.deposit, (t, amount)));
    }

    function test_depositAndViews() public {
        _fund(address(token), alice, 100e18);
        assertEq(abi.decode(_deposit(alice, address(token), 40e18), (uint256)), 40e18);
        _same(alice, abi.encodeCall(IVault.balanceOf, (alice, uint256(uint160(address(token))))));
        assertEq(huff.balanceOf(alice, uint256(uint160(address(token)))), 40e18);
        assertEq(token.balanceOf(address(huff)), 40e18);
        _same(alice, abi.encodeCall(IVault.allowance, (alice, address(this), 1)));
        _same(alice, abi.encodeCall(IVault.isOperator, (alice, address(this))));
        _same(alice, abi.encodeCall(IVault.totalSupply, (1)));
        _same(alice, abi.encodeCall(IVault.pools, (bytes32(uint256(7)))));
        _same(alice, abi.encodeCall(IVault.oracles, (bytes32(uint256(7)))));
        _same(alice, abi.encodeCall(IVault.poolId, (address(1), address(2))));
        _same(alice, abi.encodeCall(IVault.MINIMUM_LIQUIDITY, ()));
        _same(alice, abi.encodeCall(IVault.supportsInterface, (0x0f632fb3)));
        _same(alice, abi.encodeCall(IVault.supportsInterface, (0x01ffc9a7)));
        _same(alice, abi.encodeCall(IVault.supportsInterface, (0xdeadbeef)));
    }

    function test_withdraw() public {
        _fund(address(token), alice, 100e18);
        _deposit(alice, address(token), 100e18);
        _same(alice, abi.encodeCall(IVault.withdraw, (address(token), 30e18)));
        assertEq(token.balanceOf(alice), 30e18 * 2); // 30e18 back from each vault
        _same(alice, abi.encodeCall(IVault.withdraw, (address(token), 71e18))); // InsufficientBalance
    }

    function test_depositEdgeTokens() public {
        FeeOnTransferToken fot = new FeeOnTransferToken();
        fot.initialize("F", "F", 18);
        _fund(address(fot), alice, 100e18);
        _deposit(alice, address(fot), 100e18);

        FullFeeToken full = new FullFeeToken();
        full.initialize("Z", "Z", 18);
        _fund(address(full), alice, 10e18);
        _deposit(alice, address(full), 10e18); // InsufficientInputAmount

        _deposit(alice, makeAddr("eoa"), 1); // BalanceReadFailed

        ExtraInflowToken extra = new ExtraInflowToken();
        extra.initialize("X", "X", 18);
        _fund(address(extra), alice, 10e18);
        _deposit(alice, address(extra), 10e18); // credit capped at the requested amount

        _deposit(alice, address(token), 1); // TransferFromFailed: no balance
    }

    function test_malformedCallsRevertEmpty() public {
        bytes memory dirty = abi.encodeWithSelector(IVault.deposit.selector, uint256(1) << 160 | 1, 1);
        _same(alice, dirty);
        _same(alice, abi.encodeWithSelector(IVault.supportsInterface.selector, bytes32(uint256(1))));
        _same(alice, hex"deadbeef");
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        (bool ok, bytes memory ret) = address(huff).call{value: 1}(abi.encodeCall(IVault.MINIMUM_LIQUIDITY, ()));
        assertFalse(ok);
        assertEq(ret.length, 0);
    }
}

/// The whole Ledger suite on the Huff port.
contract LedgerTestHuff is LedgerTest {
    function _deployVault() internal override returns (HuffSwapVault) {
        return HuffSwapVault(deployVault(vm));
    }
}

contract HuffVaultLedgerTest is VaultEquivalence {
    MockERC20 token;
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address carol = makeAddr("carol");
    uint256 id;

    function setUp() public {
        _setUpVaults();
        token = new MockERC20();
        token.initialize("T", "T", 18);
        id = uint256(uint160(address(token)));
        _fund(address(token), alice, 100e18);
        _same(alice, abi.encodeCall(IVault.deposit, (address(token), 100e18)));
    }

    function _transfer(address from, address to, uint256 amount) internal returns (bytes memory) {
        return _same(from, abi.encodeCall(IVault.transfer, (to, id, amount)));
    }

    function _transferFrom(address from, address owner, address to, uint256 amount) internal returns (bytes memory) {
        return _same(from, abi.encodeCall(IVault.transferFrom, (owner, to, id, amount)));
    }

    function _balances(address who) internal view returns (uint256 s, uint256 h) {
        return (sol.balanceOf(who, id), huff.balanceOf(who, id));
    }

    function test_transfer() public {
        assertTrue(abi.decode(_transfer(alice, bob, 30e18), (bool)));
        (uint256 s, uint256 h) = _balances(bob);
        assertEq(h, 30e18);
        assertEq(s, h);
        _transfer(alice, bob, 0);
        _transfer(alice, alice, 5e18); // to self
        _transfer(alice, bob, 71e18); // InsufficientBalance
        _transfer(bob, alice, 31e18);
    }

    function test_transferReceiverGuard() public {
        _transfer(alice, address(0), 1);
        _same(alice, abi.encodeCall(IVault.transferFrom, (alice, address(0), id, 1)));
        // each vault rejects itself as receiver, with the same revert data
        for (uint256 i; i < 2; i++) {
            HuffSwapVault v = i == 0 ? sol : huff;
            vm.startPrank(alice);
            vm.expectRevert(VaultLedger.InvalidReceiver.selector);
            v.transfer(address(v), id, 1);
            vm.expectRevert(VaultLedger.InvalidReceiver.selector);
            v.transferFrom(alice, address(v), id, 1);
            vm.stopPrank();
        }
    }

    function test_transferFromOwnOperatorAndAllowance() public {
        _transferFrom(alice, alice, bob, 1e18); // own funds
        _transferFrom(bob, alice, carol, 1e18); // no permission: InsufficientPermission
        _same(alice, abi.encodeCall(IVault.approve, (bob, id, 10e18)));
        _transferFrom(bob, alice, carol, 4e18);
        assertEq(huff.allowance(alice, bob, id), 6e18);
        assertEq(sol.allowance(alice, bob, id), 6e18);
        _transferFrom(bob, alice, carol, 7e18); // allowance 6e18 < 7e18
        _transferFrom(bob, alice, carol, 6e18); // exactly the allowance
        assertEq(huff.allowance(alice, bob, id), 0);
        _same(alice, abi.encodeCall(IVault.setOperator, (bob, true)));
        _transferFrom(bob, alice, carol, 10e18); // operator
        _same(alice, abi.encodeCall(IVault.setOperator, (bob, false)));
        _transferFrom(bob, alice, carol, 1);
    }

    function test_transferFromMaxAllowanceNotSpent() public {
        _same(alice, abi.encodeCall(IVault.approve, (bob, id, type(uint256).max)));
        _transferFrom(bob, alice, carol, 10e18);
        assertEq(huff.allowance(alice, bob, id), type(uint256).max);
        assertEq(sol.allowance(alice, bob, id), type(uint256).max);
        _transferFrom(bob, alice, carol, 91e18); // InsufficientBalance, not permission
    }

    function test_allowanceIsPerIdAndSpender() public {
        _same(alice, abi.encodeCall(IVault.approve, (bob, id + 1, 10e18)));
        _transferFrom(bob, alice, carol, 1); // other id approved only
        _same(alice, abi.encodeCall(IVault.approve, (bob, id, 10e18)));
        _transferFrom(carol, alice, bob, 1); // other spender
    }

    function test_approve() public {
        _same(alice, abi.encodeCall(IVault.approve, (bob, id, 5)));
        _same(alice, abi.encodeCall(IVault.approve, (bob, id, 0)));
        _same(alice, abi.encodeCall(IVault.approve, (bob, id, type(uint256).max)));
        assertEq(huff.allowance(alice, bob, id), type(uint256).max);
        assertTrue(abi.decode(_same(alice, abi.encodeCall(IVault.approve, (address(0), 0, 1))), (bool)));
    }

    function test_setOperator() public {
        assertTrue(abi.decode(_same(alice, abi.encodeCall(IVault.setOperator, (bob, true))), (bool)));
        assertTrue(huff.isOperator(alice, bob));
        _same(alice, abi.encodeCall(IVault.setOperator, (bob, false)));
        assertFalse(huff.isOperator(alice, bob));
        // a bool above 1 reverts with empty data
        (bool ok, bytes memory ret) =
            address(huff).call(abi.encodeWithSelector(IVault.setOperator.selector, bob, uint256(2)));
        assertFalse(ok);
        assertEq(ret.length, 0);
        _same(alice, abi.encodeWithSelector(IVault.setOperator.selector, bob, uint256(2)));
        _same(alice, abi.encodeWithSelector(IVault.setOperator.selector, bob, type(uint256).max));
    }

    function test_dirtyAddressesRevertEmpty() public {
        uint256 dirty = uint256(1) << 160 | uint160(bob);
        _same(alice, abi.encodeWithSelector(IVault.transfer.selector, dirty, id, 1));
        _same(alice, abi.encodeWithSelector(IVault.transferFrom.selector, dirty, bob, id, 1));
        _same(alice, abi.encodeWithSelector(IVault.transferFrom.selector, alice, dirty, id, 1));
        _same(alice, abi.encodeWithSelector(IVault.approve.selector, dirty, id, 1));
        _same(alice, abi.encodeWithSelector(IVault.setOperator.selector, dirty, true));
    }

    function test_lockReleasedBetweenCalls() public {
        TwoCalls tc = new TwoCalls();
        // both vaults, two ledger calls in one transaction
        deal(address(token), address(tc), 0);
        tc.run(address(sol), id);
        tc.run(address(huff), id);
        assertEq(huff.balanceOf(address(tc), id), sol.balanceOf(address(tc), id));
    }
}

/// Two ledger calls in one transaction: the second only works if the first released the lock.
contract TwoCalls {
    function run(address vault, uint256 id) external {
        HuffSwapVault v = HuffSwapVault(vault);
        v.approve(address(this), id, 1);
        v.setOperator(address(this), true);
        v.approve(address(this), id, 2);
        v.transfer(address(0xbeef), id, 0);
    }
}
