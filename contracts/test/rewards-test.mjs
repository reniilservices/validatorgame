import solc from 'solc'; import ganache from 'ganache'; import { ethers } from 'ethers'; import fs from 'fs';
import { build } from './merkle.mjs';
const [poolSrc, gameSrc] = [process.argv[2], process.argv[3]].map(p => fs.readFileSync(p, 'utf8'));
const tok = `// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;
contract Tok { mapping(address=>uint256) public balanceOf; mapping(address=>mapping(address=>uint256)) public allowance;
  constructor(){ balanceOf[msg.sender] = 1e27; }
  function transfer(address to, uint256 a) external returns (bool){ require(balanceOf[msg.sender] >= a, "bal"); balanceOf[msg.sender]-=a; balanceOf[to]+=a; return true; }
  function approve(address s, uint256 a) external returns (bool){ allowance[msg.sender][s]=a; return true; }
  function transferFrom(address f, address t, uint256 a) external returns (bool){ require(allowance[f][msg.sender] >= a, "allow"); require(balanceOf[f] >= a, "bal"); allowance[f][msg.sender]-=a; balanceOf[f]-=a; balanceOf[t]+=a; return true; } }`;
const find = p => { try { return { contents: fs.readFileSync('node_modules/' + p, 'utf8') }; } catch { return { error: 'not found' }; } };
const out = JSON.parse(solc.compile(JSON.stringify({ language:'Solidity', sources:{ 'P.sol':{content:poolSrc}, 'G.sol':{content:gameSrc}, 'T.sol':{content:tok} }, settings:{ optimizer:{enabled:true,runs:200}, outputSelection:{'*':{'*':['abi','evm.bytecode.object']}} } }), { import: find }));
const errs = (out.errors||[]).filter(e=>e.severity==='error'); if (errs.length){ console.log(errs.map(e=>e.formattedMessage).join('\n')); process.exit(1); }
const P = out.contracts['P.sol'].SeasonPrizePool, G = out.contracts['G.sol'].GplsGame, T = out.contracts['T.sol'].Tok;
const g = ganache.provider({ chain:{ chainId:943 }, wallet:{ totalAccounts:8, defaultBalance:1e6 }, logging:{ quiet:true } });
const pr = new ethers.BrowserProvider(g); const [own, PUB, TR, A, B, C, X] = await Promise.all([0,1,2,3,4,5,6].map(i=>pr.getSigner(i)));
const E = 10n**18n, GAS = { gasLimit: 600000 }, f = x => Number(ethers.formatEther(x)).toLocaleString('en-US');
const warp = async s => { await g.request({ method:'evm_increaseTime', params:[s] }); await g.request({ method:'evm_mine', params:[] }); };
const now = async () => (await pr.getBlock('latest')).timestamp;
const tk = await new ethers.ContractFactory(T.abi, T.evm.bytecode.object, own).deploy(); await tk.waitForDeployment();
const pool = await new ethers.ContractFactory(P.abi, P.evm.bytecode.object, own).deploy(await tk.getAddress()); await pool.waitForDeployment();
const game = await new ethers.ContractFactory(G.abi, G.evm.bytecode.object, own).deploy(await tk.getAddress(), TR.address, 1000, 500, 86400); await game.waitForDeployment();
const PA = await pool.getAddress(), GA = await game.getAddress();
// purchases fund the pool automatically: 10% stakers, 20% rewards pool, 70% treasury
await (await game.setPrizePool(PA, 2000)).wait();
try { await (await game.setPrizePool(PA, 3500, GAS)).wait(); console.log('FAIL >30%'); } catch { console.log('rewards share capped at 30%: OK'); }
for (const s of [A, B, C]) await (await tk.transfer(s.address, 100000n*E)).wait();
await (await tk.connect(C).approve(GA, 1000n*E)).wait(); await (await game.connect(C).stake(1000n*E, GAS)).wait();
await (await tk.connect(A).approve(GA, 10000n*E)).wait(); await (await game.connect(A).pay(ethers.encodeBytes32String('ceo_joe'), 10000n*E, GAS)).wait();
console.log('10,000 GPLS purchase → stakers', f(await game.totalRewards()), '| rewards pool', f(await tk.balanceOf(PA)), '| treasury', f(await tk.balanceOf(TR.address)));
// ranked entries for season 1
for (const s of [A, B]){ await (await tk.connect(s).approve(PA, 32000n*E)).wait(); await (await pool.connect(s).enter(1, 2, 32000n*E, GAS)).wait(); }
console.log('pool now', f(await tk.balanceOf(PA)), '(64,000 entries + 2,000 from purchases)');
await (await tk.connect(C).approve(PA, 1000n*E)).wait(); await (await pool.connect(C).enter(1, 0, 1000n*E, GAS)).wait();
console.log('leagues week 1: bronze', f(await pool.leagueEntries(1, 0)), '| gold', f(await pool.leagueEntries(1, 2)), '| all', f(await pool.entries(1)));
try { await (await tk.connect(C).approve(PA, 1000n*E)).wait(); await (await pool.connect(C).enter(1, 3, 1000n*E, GAS)).wait(); console.log('FAIL league 3'); } catch { console.log('unknown league refused: OK'); }
await (await pool.transferOwnership(X.address)).wait(); console.log('two-step ownership: owner still', (await pool.owner()) === own.address, '| pending', (await pool.pendingOwner()) === X.address);
await (await pool.connect(X).acceptOwnership()).wait(); await (await pool.connect(X).transferOwnership(own.address)).wait(); await (await pool.acceptOwnership()).wait(); console.log('ownership handed over and back: OK');
await (await pool.setPublisher(PUB.address, 1500n*E, 86400)).wait();
try { await (await pool.connect(X).setPublisher(X.address, 1n, 0, GAS)).wait(); console.log('FAIL'); } catch { console.log('only owner sets publisher: OK'); }
// week 1 payout: A ranked #1 + free stuff, B ranked #2, C free prize + validator reward
const rows = [{ player:A.address, amount:38400n*E + 300n*E }, { player:B.address, amount:25600n*E }, { player:C.address, amount:2000n*E }];
const total = rows.reduce((a, r) => a + r.amount, 0n), kk = b => ethers.getBytes(ethers.keccak256(b));
let t = build(kk, 1, rows), dl = (await now()) + 30*86400;
try { await (await pool.connect(PUB).publishSeason(1, t.root, total + 600n*E, dl, GAS)).wait(); console.log('FAIL over cap'); } catch { console.log('publisher over cap (entries + 1,500) blocked: OK'); }
try { await (await pool.connect(X).publishSeason(1, t.root, total, dl, GAS)).wait(); console.log('FAIL'); } catch { console.log('random wallet cannot publish: OK'); }
await (await pool.connect(PUB).publishSeason(1, t.root, total, dl, GAS)).wait(); console.log('publisher posted week 1:', f(total), 'GPLS');
try { await (await pool.connect(A).claim(1, rows[0].amount, t.proofs[0], GAS)).wait(); console.log('FAIL early'); } catch { console.log('claim during veto window blocked: OK'); }
await (await pool.cancelSeason(1, GAS)).wait(); console.log('owner vetoed week 1 → committed', f(await pool.committed()));
await (await pool.connect(PUB).publishSeason(1, t.root, total, dl, GAS)).wait(); console.log('republished');
await warp(86401);
try { await (await pool.cancelSeason(1, GAS)).wait(); console.log('FAIL late veto'); } catch { console.log('veto closed once claims open: OK'); }
for (const [i, s] of [[0, A], [1, B]].map(x => x)){ const b0 = await tk.balanceOf(s.address); await (await pool.connect(s).claim(1, rows[i].amount, t.proofs[i], GAS)).wait(); console.log('claimed', f(await tk.balanceOf(s.address) - b0)); }
await warp(31*86400);
try { await (await pool.connect(C).claim(1, rows[2].amount, t.proofs[2], GAS)).wait(); console.log('FAIL'); } catch { console.log('claim after deadline blocked: OK'); }
await (await pool.connect(X).sweep(1, GAS)).wait(); console.log('anyone swept unclaimed → available again', f(await pool.available()));
const ev = pool.interface.getEvent('Entered'); console.log('Entered topic', ev.topicHash, '| enter', pool.interface.getFunction('enter').selector, '| leagueEntries', pool.interface.getFunction('leagueEntries').selector);
process.exit(0);
