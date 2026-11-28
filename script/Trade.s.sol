// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {FFIHelper} from "./FFIHelper.sol";
import {ApoloSwap} from "@apolo-swap/ApoloSwap.sol";
import {Router} from "@apolo-swap/Router.sol";
import {AsyncOrder} from "@apolo-swap/types/AsyncOrder.sol";
import {console} from "forge-std/Script.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {LPFeeLibrary} from "v4-core/libraries/LPFeeLibrary.sol";
import {StateLibrary} from "v4-core/libraries/StateLibrary.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {PoolIdLibrary, PoolKey} from "v4-core/types/PoolKey.sol";

/// @notice Submit an ApoloSwap order with token symbols + amount provided via env, pricing
///         resolved through `script/price.ts` over `vm.ffi`. Use this for live testing on
///         the deployed hook (e.g. ETH/USDC on Unichain mainnet) without baking values into
///         the script.
///
///         Required env:
///           PRIVATE_KEY      maker's key (forge --broadcast picks this up)
///           TOKEN_IN         symbol, e.g. "ETH" / "USDC"
///           TOKEN_OUT        symbol
///           AMOUNT           input amount, human-readable, e.g. "0.005"
///
///         Optional env:
///           SLIPPAGE_BPS     default 100 (1%)
///           PRIORITY_FEE     USDC base units; default is the hook's minimum, min($0.10, 0.1% of notional)
///           PRICE            tokenOut/tokenIn rate; bypasses Coinbase lookup in price.ts
///           POOL_FEE         default LPFeeLibrary.DYNAMIC_FEE_FLAG
///           POOL_TICK_SPACING default 60
///
///         Example:
///           TOKEN_IN=ETH TOKEN_OUT=USDC AMOUNT=0.005 \
///           forge script script/Trade.s.sol --rpc-url unichain --ffi --broadcast
contract TradeScript is FFIHelper {
    using StateLibrary for IPoolManager;
    using PoolIdLibrary for PoolKey;

    ApoloSwap hook;
    Router router;
    IPoolManager manager;

    function setUp() public {
        (address h, address r) = _getDeployedHook();
        hook = ApoloSwap(payable(h));
        router = Router(payable(r));
        manager = IPoolManager(_getDeployedPoolManager());
    }

    function run() public {
        (address inAddr, address outAddr, uint256 amountIn, uint256 amountOutMin) = _resolveTrade();
        (PoolKey memory key, bool zeroForOne) = _buildPoolKey(inAddr, outAddr);

        // Initialize the pool only when slot0 is unset. A try/catch around
        // `manager.initialize` under vm.startBroadcast() would record the call
        // for the replay, which then reverts with PoolAlreadyInitialized.
        (uint160 currentSqrtPrice,,,) = manager.getSlot0(key.toId());
        if (currentSqrtPrice == 0) {
            uint160 initSqrtPrice = uint160(vm.envOr("INIT_SQRT_PRICE_X96", uint256(2 ** 96)));
            vm.startBroadcast(OWNER);
            manager.initialize(key, initSqrtPrice);
            vm.stopBroadcast();
            console.log("Pool initialized at sqrtPriceX96:", uint256(initSqrtPrice));
        }

        // The hook rejects orders whose executor isn't pre-authorized by the maker
        // (NotAuthorizedExecutor). Grant the router on first use.
        if (!hook.isExecutor(key.toId(), OWNER, address(router))) {
            vm.startBroadcast(OWNER);
            hook.setExecutor(key.toId(), address(router), true);
            vm.stopBroadcast();
            console.log("Authorized router as executor for OWNER");
        }

        Currency input = zeroForOne ? key.currency0 : key.currency1;
        Currency numeraire = hook.numeraire();
        uint256 bid = _priorityFee(numeraire, input, amountIn, amountOutMin);

        AsyncOrder memory order = AsyncOrder({
            key: key,
            owner: OWNER,
            zeroForOne: zeroForOne,
            amountIn: amountIn,
            amountOutMin: amountOutMin,
            priorityFee: bid,
            sqrtPrice: 2 ** 96,
            // Hook auto-assigns the real salt on create; placeholder here.
            salt: bytes32(0)
        });
        bytes memory userData = abi.encode(
            ApoloSwap.UserParams({user: OWNER, executor: address(router), amountOutMin: amountOutMin, priorityFee: bid})
        );

        console.log("amountIn:    ", amountIn);
        console.log("amountOutMin:", amountOutMin);
        console.log("zeroForOne:  ", zeroForOne);
        console.log("priority bid (USDC base units):", bid);

        vm.startBroadcast(OWNER);
        _approveOrderFunds(address(router), numeraire, input, amountIn, bid);
        router.swap{value: inAddr == address(0) ? amountIn : 0}(order, userData);
        vm.stopBroadcast();

        console.log("submitted (salt auto-assigned by hook; see AsyncOrderCreated event)");
    }

    /// @dev FFIs `script/price.ts` and pulls the two amounts back into Solidity.
    function _resolveTrade()
        internal
        returns (address inAddr, address outAddr, uint256 amountIn, uint256 amountOutMin)
    {
        string memory inSym = vm.envOr("TOKEN_IN", string("ETH"));
        string memory outSym = vm.envOr("TOKEN_OUT", string("USDC"));
        string memory amountStr = vm.envOr("AMOUNT", string("0.0001"));
        uint256 slippageBps = vm.envOr("SLIPPAGE_BPS", uint256(100));

        (inAddr,) = _resolveToken(inSym);
        (outAddr,) = _resolveToken(outSym);
        require(inAddr != outAddr, "TOKEN_IN must differ from TOKEN_OUT");

        string[] memory cmd = new string[](7);
        cmd[0] = "bun";
        cmd[1] = "run";
        cmd[2] = "script/price.ts";
        cmd[3] = inSym;
        cmd[4] = outSym;
        cmd[5] = amountStr;
        cmd[6] = vm.toString(slippageBps);
        bytes memory raw = vm.ffi(cmd);
        (amountIn, amountOutMin) = abi.decode(raw, (uint256, uint256));
    }

    /// @dev Sorts the in/out addresses into v4's `currency0 < currency1` order
    ///      and assembles the PoolKey using the deployed ApoloSwap hook.
    function _buildPoolKey(address inAddr, address outAddr)
        internal
        view
        returns (PoolKey memory key, bool zeroForOne)
    {
        Currency c0;
        Currency c1;
        if (inAddr < outAddr) {
            c0 = Currency.wrap(inAddr);
            c1 = Currency.wrap(outAddr);
            zeroForOne = true;
        } else {
            c0 = Currency.wrap(outAddr);
            c1 = Currency.wrap(inAddr);
            zeroForOne = false;
        }
        key = PoolKey({
            currency0: c0,
            currency1: c1,
            fee: uint24(vm.envOr("POOL_FEE", uint256(LPFeeLibrary.DYNAMIC_FEE_FLAG))),
            tickSpacing: int24(int256(vm.envOr("POOL_TICK_SPACING", uint256(60)))),
            hooks: hook
        });
    }

    /* ------------------------------ token registry ----------------------------- */

    /// @dev Unichain mainnet (130) tokens. Extend per-chain as you add more.
    function _resolveToken(string memory sym) internal view returns (address, uint8) {
        require(block.chainid == 130, "Trade.s.sol: only Unichain mainnet token map for now");
        bytes32 h = keccak256(bytes(sym));
        if (h == keccak256("ETH")) return (address(0), 18);
        if (h == keccak256("WETH")) return (0x4200000000000000000000000000000000000006, 18);
        if (h == keccak256("USDC")) return (Currency.unwrap(hook.numeraire()), 6);
        if (h == keccak256("USDT")) return (0x9151434b16b9763660705744891fA906F660EcC5, 6);
        revert(string.concat("Trade.s.sol: unknown token symbol ", sym));
    }
}
