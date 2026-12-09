// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/*
 * Validator Tycoon — GPLS game contract (checkout + staking lock).
 *
 * 1. Checkout: players pay for in-game items in GPLS. Each payment is split on-chain: `burnBps` goes to the dead address
 *    (burned forever) and the rest to the treasury. A Purchase event records who bought what, so the game server can
 *    verify it. The contract never keeps payment GPLS.
 * 2. Staking lock: players lock GPLS to get in-game power (income boost). Staking pays NO rewards: you always get back
 *    exactly what you locked, after a cooldown. Nobody — not even the owner — can move staked GPLS.
 *
 * Owner can only: change the treasury, change the burn share, change the unstake cooldown (max 30 days, applies to new
 * requests), and hand over ownership. Owner cannot touch staked GPLS or pause withdrawals.
 */
interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

contract GplsGame {
    address public constant DEAD = 0x000000000000000000000000000000000000dEaD;
    uint256 public constant MAX_COOLDOWN = 30 days;

    IERC20 public immutable gpls;
    address public owner;
    address public pendingOwner;
    address public treasury;
    uint256 public burnBps;            // share of each purchase burned, in basis points (2500 = 25%)
    uint256 public cooldown;           // unstake waiting time

    uint256 public totalBurned;
    uint256 public totalToTreasury;
    uint256 public totalStaked;
    mapping(address => uint256) public stakedOf;
    struct Pending { uint128 amount; uint64 unlockAt; }
    mapping(address => Pending) public pendingOf;

    uint256 private locked = 1;

    event Purchase(address indexed player, bytes32 indexed item, uint256 amount, uint256 burned);
    event Staked(address indexed player, uint256 amount, uint256 total);
    event UnstakeRequested(address indexed player, uint256 amount, uint256 unlockAt);
    event Withdrawn(address indexed player, uint256 amount);
    event TreasuryChanged(address treasury);
    event BurnChanged(uint256 bps);
    event CooldownChanged(uint256 secs);
    event OwnerChanged(address owner);

    modifier onlyOwner() { require(msg.sender == owner, "owner only"); _; }
    modifier nonReentrant() { require(locked == 1, "reentrant"); locked = 2; _; locked = 1; }

    constructor(address gpls_, address treasury_, uint256 burnBps_, uint256 cooldown_) {
        require(gpls_ != address(0) && treasury_ != address(0), "zero address");
        require(burnBps_ <= 10_000 && cooldown_ <= MAX_COOLDOWN, "bad params");
        gpls = IERC20(gpls_); owner = msg.sender; treasury = treasury_; burnBps = burnBps_; cooldown = cooldown_;
    }

    // ------------------------------------------------------------ checkout
    /// @notice Pay `amount` GPLS for `item` (approve this contract first). Burn share goes to 0xdEaD, the rest to the treasury.
    function pay(bytes32 item, uint256 amount) external nonReentrant {
        require(amount > 0, "zero amount");
        uint256 burned = amount * burnBps / 10_000;
        if (burned > 0) _pull(msg.sender, DEAD, burned);
        if (amount > burned) _pull(msg.sender, treasury, amount - burned);
        totalBurned += burned; totalToTreasury += amount - burned;
        emit Purchase(msg.sender, item, amount, burned);
    }

    // ------------------------------------------------------------ staking lock (no rewards)
    function stake(uint256 amount) external nonReentrant {
        require(amount > 0, "zero amount");
        _pull(msg.sender, address(this), amount);
        stakedOf[msg.sender] += amount; totalStaked += amount;
        emit Staked(msg.sender, amount, stakedOf[msg.sender]);
    }

    /// @notice Starts the cooldown for `amount`. Adding to an existing request restarts its cooldown.
    function requestUnstake(uint256 amount) external nonReentrant {
        require(amount > 0 && amount <= stakedOf[msg.sender], "bad amount");
        stakedOf[msg.sender] -= amount; totalStaked -= amount;
        Pending storage p = pendingOf[msg.sender];
        uint256 total = uint256(p.amount) + amount;
        require(total <= type(uint128).max, "too large");
        p.amount = uint128(total);
        p.unlockAt = uint64(block.timestamp + cooldown);
        emit UnstakeRequested(msg.sender, amount, p.unlockAt);
    }

    function withdraw() external nonReentrant {
        Pending memory p = pendingOf[msg.sender];
        require(p.amount > 0, "nothing pending");
        require(block.timestamp >= p.unlockAt, "cooling down");
        delete pendingOf[msg.sender];
        require(gpls.transfer(msg.sender, p.amount), "transfer failed");
        emit Withdrawn(msg.sender, p.amount);
    }

    // ------------------------------------------------------------ owner
    function setTreasury(address t) external onlyOwner { require(t != address(0), "zero"); treasury = t; emit TreasuryChanged(t); }
    function setBurnBps(uint256 bps) external onlyOwner { require(bps <= 10_000, "max 100%"); burnBps = bps; emit BurnChanged(bps); }
    function setCooldown(uint256 secs) external onlyOwner { require(secs <= MAX_COOLDOWN, "max 30 days"); cooldown = secs; emit CooldownChanged(secs); }
    function transferOwnership(address next) external onlyOwner { pendingOwner = next; }
    function acceptOwnership() external { require(msg.sender == pendingOwner, "not pending"); owner = msg.sender; pendingOwner = address(0); emit OwnerChanged(msg.sender); }

    function _pull(address from, address to, uint256 amount) private {
        (bool ok, bytes memory ret) = address(gpls).call(abi.encodeWithSelector(IERC20.transferFrom.selector, from, to, amount));
        require(ok && (ret.length == 0 || abi.decode(ret, (bool))), "GPLS transfer failed");
    }
}
