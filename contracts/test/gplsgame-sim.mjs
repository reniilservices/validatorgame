import solc from 'solc'; import ganache from 'ganache'; import { ethers } from 'ethers'; import fs from 'fs';
const src = fs.readFileSync('../GplsGame.sol', 'utf8');
const tok = `// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;
contract Tok { string public name = "Game PLS"; mapping(address=>uint256) public balanceOf; mapping(address=>mapping(address=>uint256)) public allowance; uint256 public totalSupply;
  constructor(){ balanceOf[msg.sender] = 1e27; totalSupply = 1e27; }
  function transfer(address to, uint256 a) external returns (bool){ require(balanceOf[msg.sender] >= a, "bal"); balanceOf[msg.sender]-=a; balanceOf[to]+=a; return true; }
  function approve(address s, uint256 a) external returns (bool){ allowance[msg.sender][s]=a; return true; }
  function transferFrom(address f, address t, uint256 a) external returns (bool){ require(allowance[f][msg.sender] >= a, "allow"); require(balanceOf[f] >= a, "bal"); allowance[f][msg.sender]-=a; balanceOf[f]-=a; balanceOf[t]+=a; return true; } }`;
const out = JSON.parse(solc.compile(JSON.stringify({ language:'Solidity', sources:{ 'G.sol':{content:src}, 'T.sol':{content:tok} }, settings:{ optimizer:{enabled:true,runs:200}, outputSelection:{'*':{'*':['abi','evm.bytecode.object']}} } })));
const errs = (out.errors||[]).filter(e=>e.severity==='error'); if (errs.length){ console.log(errs.map(e=>e.formattedMessage).join('\n')); process.exit(1); }
console.log('compiled; warnings:', (out.errors||[]).length);
const G = out.contracts['G.sol'].GplsGame, T = out.contracts['T.sol'].Tok;

const g = ganache.provider({ chain:{ chainId:943 }, wallet:{ totalAccounts:4, defaultBalance:1e6 }, logging:{ quiet:true } });
const pr = new ethers.BrowserProvider(g); const [own, P, Q, TR] = await Promise.all([0,1,2,3].map(i=>pr.getSigner(i)));
const tk = await new ethers.ContractFactory(T.abi, T.evm.bytecode.object, own).deploy(); await tk.waitForDeployment();
const game = await new ethers.ContractFactory(G.abi, G.evm.bytecode.object, own).deploy(await tk.getAddress(), TR.address, 2500, 7*86400); await game.waitForDeployment();
const GA = await game.getAddress(), E = 10n**18n, f = x => ethers.formatEther(x);
await (await tk.transfer(P.address, 100000n*E)).wait(); await (await tk.transfer(Q.address, 50000n*E)).wait();
const item = ethers.encodeBytes32String('ceo_priya');
// pay without approval fails
try { await (await game.connect(P).pay(item, 1000n*E)).wait(); console.log('FAIL: paid without approval'); } catch { console.log('pay needs approval: OK'); }
await (await tk.connect(P).approve(GA, 1000n*E)).wait();
const rc = await (await game.connect(P).pay(item, 1000n*E, { gasLimit: 300000 })).wait();
const ev = rc.logs.map(l => { try { return game.interface.parseLog(l); } catch { return null; } }).find(x => x && x.name === 'Purchase');
console.log('purchase event:', ev.args.player === P.address, ethers.decodeBytes32String(ev.args.item), f(ev.args.amount), 'burned', f(ev.args.burned));
console.log('dead got', f(await tk.balanceOf('0x000000000000000000000000000000000000dEaD')), '| treasury got', f(await tk.balanceOf(TR.address)), '| contract keeps', f(await tk.balanceOf(GA)));
console.log('topic0 Purchase =', ev.topic, '| item bytes32 =', item);
// staking
await (await tk.connect(P).approve(GA, 20000n*E)).wait(); await (await game.connect(P).stake(20000n*E)).wait();
await (await tk.connect(Q).approve(GA, 5000n*E)).wait(); await (await game.connect(Q).stake(5000n*E)).wait();
console.log('staked P', f(await game.stakedOf(P.address)), 'Q', f(await game.stakedOf(Q.address)), 'total', f(await game.totalStaked()));
await (await game.connect(P).requestUnstake(8000n*E)).wait();
try { await (await game.connect(P).withdraw()).wait(); console.log('FAIL: early withdraw'); } catch { console.log('withdraw blocked during cooldown: OK'); }
try { await (await game.connect(P).requestUnstake(13000n*E)).wait(); console.log('FAIL: unstaked more than staked'); } catch { console.log('cannot unstake more than staked: OK'); }
{ const b = await pr.send('eth_getBlockByNumber', ['latest', false]); await pr.send('evm_mine', [{ timestamp: parseInt(b.timestamp, 16) + 8*86400 }]); }
const pb = await tk.balanceOf(P.address); await (await game.connect(P).withdraw({ gasLimit: 200000 })).wait();
console.log('P withdrew', f((await tk.balanceOf(P.address)) - pb), '| still staked', f(await game.stakedOf(P.address)), '| contract holds', f(await tk.balanceOf(GA)), '= total staked', f(await game.totalStaked()));
// owner limits
try { await (await game.connect(P).setBurnBps(0)).wait(); console.log('FAIL'); } catch { console.log('only owner sets burn: OK'); }
try { await (await game.setCooldown(31*86400)).wait(); console.log('FAIL'); } catch { console.log('cooldown capped at 30 days: OK'); }
await (await game.setBurnBps(10000)).wait(); await (await tk.connect(Q).approve(GA, 500n*E)).wait(); await (await game.connect(Q).pay(item, 500n*E, { gasLimit:300000 })).wait();
console.log('100% burn: totalBurned', f(await game.totalBurned()), 'treasury total', f(await game.totalToTreasury()));
console.log('owner has no way to move staked GPLS: functions =', game.interface.fragments.filter(x=>x.type==='function' && x.stateMutability!=='view' && x.stateMutability!=='pure').map(x=>x.name).join(', '));
process.exit(0);
