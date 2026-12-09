import solc from 'solc'; import ganache from 'ganache'; import { ethers } from 'ethers'; import fs from 'fs';
const src = fs.readFileSync(process.argv[2] || '../GplsGame.sol', 'utf8');
const tok = `// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;
contract Tok { mapping(address=>uint256) public balanceOf; mapping(address=>mapping(address=>uint256)) public allowance;
  constructor(){ balanceOf[msg.sender] = 1e27; }
  function transfer(address to, uint256 a) external returns (bool){ require(balanceOf[msg.sender] >= a, "bal"); balanceOf[msg.sender]-=a; balanceOf[to]+=a; return true; }
  function approve(address s, uint256 a) external returns (bool){ allowance[msg.sender][s]=a; return true; }
  function transferFrom(address f, address t, uint256 a) external returns (bool){ require(allowance[f][msg.sender] >= a, "allow"); require(balanceOf[f] >= a, "bal"); allowance[f][msg.sender]-=a; balanceOf[f]-=a; balanceOf[t]+=a; return true; } }`;
const out = JSON.parse(solc.compile(JSON.stringify({ language:'Solidity', sources:{ 'G.sol':{content:src}, 'T.sol':{content:tok} }, settings:{ optimizer:{enabled:true,runs:200}, outputSelection:{'*':{'*':['abi','evm.bytecode.object']}} } })));
const errs = (out.errors||[]).filter(e=>e.severity==='error'); if (errs.length){ console.log(errs.map(e=>e.formattedMessage).join('\n')); process.exit(1); }
console.log('compiled; warnings:', (out.errors||[]).filter(e=>e.severity!=='error').length);
const G = out.contracts['G.sol'].GplsGame, T = out.contracts['T.sol'].Tok;
const g = ganache.provider({ chain:{ chainId:943 }, wallet:{ totalAccounts:6, defaultBalance:1e6 }, logging:{ quiet:true } });
const pr = new ethers.BrowserProvider(g); const [own, P, Q, B, TR, R] = await Promise.all([0,1,2,3,4,5].map(i=>pr.getSigner(i)));
const tk = await new ethers.ContractFactory(T.abi, T.evm.bytecode.object, own).deploy(); await tk.waitForDeployment();
const game = await new ethers.ContractFactory(G.abi, G.evm.bytecode.object, own).deploy(await tk.getAddress(), TR.address, 1000, 500, 86400); await game.waitForDeployment();
const GA = await game.getAddress(), E = 10n**18n, f = x => Number(ethers.formatEther(x)).toLocaleString('en-US', { maximumFractionDigits:4 }), GAS = { gasLimit: 400000 };
for (const [s, n] of [[P, 100000n], [Q, 50000n], [B, 100000n], [R, 10000n]]) await (await tk.transfer(s.address, n*E)).wait();
const item = ethers.encodeBytes32String('founder_pack');
const buy = async (who, n) => { await (await tk.connect(who).approve(GA, n*E)).wait(); await (await game.connect(who).pay(item, n*E, GAS)).wait(); };
const stake = async (who, n) => { await (await tk.connect(who).approve(GA, n*E)).wait(); await (await game.connect(who).stake(n*E, GAS)).wait(); };
const solvent = async () => { const bal = await tk.balanceOf(GA); let owed = await game.totalStaked();
  for (const s of [P,Q,B,R]) { owed += (await game.pendingOf(s.address)).amount + await game.earned(s.address); } return `contract holds ${f(bal)} ≥ owed ${f(owed)}: ${bal >= owed}`; };
// 1) purchase while nobody stakes: reward share goes to treasury
await buy(B, 1000n);
console.log('no stakers: dead address', f(await tk.balanceOf('0x000000000000000000000000000000000000dEaD')), '| treasury', f(await tk.balanceOf(TR.address)), '| pool', f(await game.totalRewards()));
// 2) P stakes 20k, Q stakes 5k (80% / 20%); B buys 1,000 → 100 to stakers, 900 treasury, nothing burned
await stake(P, 20000n); await stake(Q, 5000n);
await buy(B, 1000n);
console.log('split of a 1,000 buy: dead address total', f(await tk.balanceOf('0x000000000000000000000000000000000000dEaD')), '| treasury total', f(await tk.balanceOf(TR.address)), '| pool', f(await game.totalRewards()));
console.log('earned P', f(await game.earned(P.address)), '(80%) | Q', f(await game.earned(Q.address)), '(20%)');
// 3) late staker R only earns from purchases after joining
await stake(R, 5000n); await buy(B, 3000n);   // 300 to pool: P 20/30, Q 5/30, R 5/30
console.log('after R joins + 3,000 buy: P', f(await game.earned(P.address)), '| Q', f(await game.earned(Q.address)), '| R', f(await game.earned(R.address)));
// 4) P unstakes half: keeps what it earned, earns on 10k from now on; unstaking GPLS earns nothing
await (await game.connect(P).requestUnstake(10000n*E, GAS)).wait(); await buy(B, 2000n);   // 200: P 10/20, Q 5/20, R 5/20
console.log('after P unstakes 10k + 2,000 buy: P', f(await game.earned(P.address)), '| Q', f(await game.earned(Q.address)), '| R', f(await game.earned(R.address)));
// 5) claim
const qb = await tk.balanceOf(Q.address); await (await game.connect(Q).claim(GAS)).wait();
console.log('Q claimed', f((await tk.balanceOf(Q.address)) - qb), '| Q earned now', f(await game.earned(Q.address)));
try { await (await game.connect(Q).claim(GAS)).wait(); console.log('FAIL: double claim'); } catch { console.log('nothing to claim twice: OK'); }
// 6) full exit after cooldown: principal back in full, rewards still claimable
await (await game.connect(R).requestUnstake(5000n*E, GAS)).wait();
{ const b = await pr.send('eth_getBlockByNumber', ['latest', false]); await pr.send('evm_mine', [{ timestamp: parseInt(b.timestamp, 16) + 86400 + 60 }]); }
const rb = await tk.balanceOf(R.address); await (await game.connect(R).withdraw(GAS)).wait(); await (await game.connect(R).claim(GAS)).wait();
console.log('R got back', f((await tk.balanceOf(R.address)) - rb), '(5,000 stake + rewards)');
console.log(await solvent());
// 6b) instant unstake: 5% penalty to treasury, no wait; rewards earned so far stay claimable
await buy(B, 1000n);   // 100 to pool, P 10k and Q 5k staked → P +66.67, Q +33.33
const pB = await tk.balanceOf(P.address), tB = await tk.balanceOf(TR.address), pE = await game.earned(P.address);
await (await game.connect(P).instantUnstake(4000n*E, GAS)).wait();
console.log('P instant-unstaked 4,000: got', f((await tk.balanceOf(P.address)) - pB), '| treasury +', f((await tk.balanceOf(TR.address)) - tB), '| earned kept', f(await game.earned(P.address)), '=', f(pE), '| still staked', f(await game.stakedOf(P.address)));
try { await (await game.connect(P).instantUnstake(7000n*E, GAS)).wait(); console.log('FAIL: over-unstake'); } catch { console.log('cannot instant-unstake more than staked: OK'); }
try { await (await game.setPenaltyBps(2500, GAS)).wait(); console.log('FAIL: penalty >20%'); } catch { console.log('penalty capped at 20%: OK'); }
console.log(await solvent());
// 7) owner limits
try { await (await game.setRewardBps(6000, GAS)).wait(); console.log('FAIL: >50%'); } catch { console.log('stakers share capped at 50%: OK'); }
console.log('no burn function left:', typeof game.setBurnBps === 'undefined' && typeof game.burnBps === 'undefined');
await (await game.setRewardBps(0, GAS)).wait(); await buy(B, 1000n); console.log('rewards switched off: pool still', f(await game.totalRewards()));
console.log(await solvent());
const ev = game.interface.getEvent('Purchase'); console.log('Purchase topic', ev.topicHash, ev.format());
process.exit(0);
