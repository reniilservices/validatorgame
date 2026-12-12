// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/*
 * Validator Tycoon — GPLS game contract (checkout + staking lock).
 *
 * 1. Checkout: players pay for in-game items in GPLS. Each payment is split on-chain: `rewardBps` goes to the stakers'
 *    reward pool, `prizeBps` goes to the player rewards pool (SeasonPrizePool: free weekly prizes, achievements and
 *    real-validator rewards) and the rest to the treasury. A Purchase event records who bought what, so the game server can verify it.
 *    No burn here: GPLS is launched on Liberty Launch, which already burns 1% of every trade on its bonding curve, and
 *    anyone (including the treasury) can burn their own GPLS at any time.
 * 2. Staking: players lock GPLS for in-game power (income boost) and a pro-rata share of the reward pool, which is
 *    filled ONLY by player purchases (no minting, no promised rate: if nobody buys, nobody earns). Unstaking is free
 *    after a cooldown (24 hours by default), or instant for a penalty (5% by default) that goes to the treasury.
 *    GPLS in the unstake queue no longer earns.
 *
 * Owner can only: change the treasury, the stakers' share (max 50%), the instant-unstake penalty
 * (max 20%), the unstake cooldown (max 30 days, applies to new requests), and hand over ownership. Owner cannot touch staked GPLS, rewards, or pause withdrawals.
 */
interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

contract GplsGame {
    uint256 public constant MAX_COOLDOWN = 30 days;

    IERC20 public immutable gpls;
    address public owner;
    address public pendingOwner;
    address public treasury;
    uint256 public constant MAX_REWARD_BPS = 5_000;
    uint256 public constant MAX_PENALTY_BPS = 2_000;
    uint256 public penaltyBps;         // instant-unstake penalty, to the treasury (500 = 5%)
    uint256 public rewardBps;          // share of each purchase paid to stakers (1000 = 10%)
    uint256 public constant MAX_PRIZE_BPS = 3_000;
    address public prizePool;          // player rewards pool (SeasonPrizePool)
    uint256 public prizeBps;           // share of each purchase sent to the rewards pool (2000 = 20%)
    uint256 public totalToPrizes;
    uint256 public cooldown;           // unstake waiting time

    uint256 public totalToTreasury;
    uint256 public totalStaked;
    mapping(address => uint256) public stakedOf;
    struct Pending { uint128 amount; uint64 unlockAt; }
    mapping(address => Pending) public pendingOf;

    // reward pool (MasterChef-style accumulator): rewards per staked GPLS, scaled by 1e18
    uint256 public accRewardPerToken;
    uint256 public totalRewards;
    mapping(address => uint256) public rewardDebt;
    mapping(address => uint256) public unclaimed;

    uint256 private locked = 1;

    event Purchase(address indexed player, bytes32 indexed item, uint256 amount);
    event RewardAdded(uint256 amount, uint256 totalStaked);
    event RewardClaimed(address indexed player, uint256 amount);
    event RewardShareChanged(uint256 bps);
    event InstantUnstake(address indexed player, uint256 amount, uint256 penalty);
    event PenaltyChanged(uint256 bps);
    event Staked(address indexed player, uint256 amount, uint256 total);
    event UnstakeRequested(address indexed player, uint256 amount, uint256 unlockAt);
    event Withdrawn(address indexed player, uint256 amount);
    event TreasuryChanged(address treasury);
    event PrizeShareChanged(address pool, uint256 bps);
    event CooldownChanged(uint256 secs);
    event OwnerChanged(address owner);
    event OwnershipOffered(address next);

    modifier onlyOwner() { require(msg.sender == owner, "owner only"); _; }
    modifier nonReentrant() { require(locked == 1, "reentrant"); locked = 2; _; locked = 1; }

    constructor(address gpls_, address treasury_, uint256 rewardBps_, uint256 penaltyBps_, uint256 cooldown_) {
        require(gpls_ != address(0) && treasury_ != address(0), "zero address");
        require(rewardBps_ <= MAX_REWARD_BPS && penaltyBps_ <= MAX_PENALTY_BPS && cooldown_ <= MAX_COOLDOWN, "bad params");
        gpls = IERC20(gpls_); owner = msg.sender; treasury = treasury_; rewardBps = rewardBps_; penaltyBps = penaltyBps_; cooldown = cooldown_;
    }

    // ------------------------------------------------------------ checkout
    /// @notice Pay `amount` GPLS for `item` (approve this contract first). Stakers' share to the reward pool, the rest to the treasury.
    function pay(bytes32 item, uint256 amount) external nonReentrant {
        require(amount > 0, "zero amount");
        uint256 reward = totalStaked > 0 ? amount * rewardBps / 10_000 : 0;   // nobody staked: that share goes to the treasury
        uint256 toPrizes = prizePool != address(0) ? amount * prizeBps / 10_000 : 0;
        uint256 toTreasury = amount - reward - toPrizes;
        if (reward > 0) {
            _pull(msg.sender, address(this), reward);
            accRewardPerToken += reward * 1e18 / totalStaked;
            totalRewards += reward;
            emit RewardAdded(reward, totalStaked);
        }
        if (toPrizes > 0) { _pull(msg.sender, prizePool, toPrizes); totalToPrizes += toPrizes; }
        if (toTreasury > 0) _pull(msg.sender, treasury, toTreasury);
        totalToTreasury += toTreasury;
        emit Purchase(msg.sender, item, amount);
    }

    // ------------------------------------------------------------ staking lock (no rewards)
    function stake(uint256 amount) external nonReentrant {
        require(amount > 0, "zero amount");
        _settle(msg.sender);
        _pull(msg.sender, address(this), amount);
        stakedOf[msg.sender] += amount; totalStaked += amount;
        rewardDebt[msg.sender] = stakedOf[msg.sender] * accRewardPerToken / 1e18;
        emit Staked(msg.sender, amount, stakedOf[msg.sender]);
    }

    /// @notice Starts the cooldown for `amount`. Adding to an existing request restarts its cooldown.
    function requestUnstake(uint256 amount) external nonReentrant {
        require(amount > 0 && amount <= stakedOf[msg.sender], "bad amount");
        _settle(msg.sender);
        stakedOf[msg.sender] -= amount; totalStaked -= amount;
        rewardDebt[msg.sender] = stakedOf[msg.sender] * accRewardPerToken / 1e18;
        Pending storage p = pendingOf[msg.sender];
        uint256 total = uint256(p.amount) + amount;
        require(total <= type(uint128).max, "too large");
        p.amount = uint128(total);
        p.unlockAt = uint64(block.timestamp + cooldown);
        emit UnstakeRequested(msg.sender, amount, p.unlockAt);
    }

    /// @notice Skip the cooldown: `amount` leaves the stake now, minus the penalty, which goes to the treasury.
    function instantUnstake(uint256 amount) external nonReentrant {
        require(amount > 0 && amount <= stakedOf[msg.sender], "bad amount");
        _settle(msg.sender);
        stakedOf[msg.sender] -= amount; totalStaked -= amount;
        rewardDebt[msg.sender] = stakedOf[msg.sender] * accRewardPerToken / 1e18;
        uint256 penalty = amount * penaltyBps / 10_000;
        if (penalty > 0) _send(treasury, penalty);
        _send(msg.sender, amount - penalty);
        emit InstantUnstake(msg.sender, amount, penalty);
    }

    function withdraw() external nonReentrant {
        Pending memory p = pendingOf[msg.sender];
        require(p.amount > 0, "nothing pending");
        require(block.timestamp >= p.unlockAt, "cooling down");
        delete pendingOf[msg.sender];
        _send(msg.sender, p.amount);
        emit Withdrawn(msg.sender, p.amount);
    }

    /// @notice GPLS rewards waiting for `who` (from the purchase-funded pool).
    function earned(address who) public view returns (uint256) {
        return unclaimed[who] + stakedOf[who] * accRewardPerToken / 1e18 - rewardDebt[who];
    }
    function claim() external nonReentrant {
        _settle(msg.sender);
        rewardDebt[msg.sender] = stakedOf[msg.sender] * accRewardPerToken / 1e18;
        uint256 amt = unclaimed[msg.sender];
        require(amt > 0, "nothing to claim");
        unclaimed[msg.sender] = 0;
        _send(msg.sender, amt);
        emit RewardClaimed(msg.sender, amt);
    }
    function _settle(address who) private {
        uint256 owed = stakedOf[who] * accRewardPerToken / 1e18 - rewardDebt[who];
        if (owed > 0) unclaimed[who] += owed;
    }

    // ------------------------------------------------------------ owner
    function setTreasury(address t) external onlyOwner { require(t != address(0), "zero"); treasury = t; emit TreasuryChanged(t); }
    function setRewardBps(uint256 bps) external onlyOwner { require(bps <= MAX_REWARD_BPS && bps + prizeBps <= 10_000, "bad share"); rewardBps = bps; emit RewardShareChanged(bps); }
    function setPrizePool(address pool, uint256 bps) external onlyOwner {
        require(bps <= MAX_PRIZE_BPS && rewardBps + bps <= 10_000 && (pool != address(0) || bps == 0), "bad share");
        prizePool = pool; prizeBps = bps; emit PrizeShareChanged(pool, bps);
    }
    function setPenaltyBps(uint256 bps) external onlyOwner { require(bps <= MAX_PENALTY_BPS, "max 20%"); penaltyBps = bps; emit PenaltyChanged(bps); }
    function setCooldown(uint256 secs) external onlyOwner { require(secs <= MAX_COOLDOWN, "max 30 days"); cooldown = secs; emit CooldownChanged(secs); }
    function transferOwnership(address next) external onlyOwner { pendingOwner = next; emit OwnershipOffered(next); }
    function acceptOwnership() external { require(msg.sender == pendingOwner, "not pending"); owner = msg.sender; pendingOwner = address(0); emit OwnerChanged(msg.sender); }

    // works with tokens that return true, return nothing, or revert
    function _send(address to, uint256 amount) private {
        (bool ok, bytes memory ret) = address(gpls).call(abi.encodeWithSelector(IERC20.transfer.selector, to, amount));
        require(ok && (ret.length == 0 || abi.decode(ret, (bool))), "GPLS transfer failed");
    }
    function _pull(address from, address to, uint256 amount) private {
        (bool ok, bytes memory ret) = address(gpls).call(abi.encodeWithSelector(IERC20.transferFrom.selector, from, to, amount));
        require(ok && (ret.length == 0 || abi.decode(ret, (bool))), "GPLS transfer failed");
    }
}
