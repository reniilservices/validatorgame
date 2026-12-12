import solc from 'solc'; import ganache from 'ganache'; import { ethers } from 'ethers'; import fs from 'fs';
import { build, split } from './merkle.mjs';
const src = fs.readFileSync(process.argv[2], 'utf8');
const tok = `// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;
contract Tok { mapping(address=>uint256) public balanceOf; mapping(address=>mapping(address=>uint256)) public allowance;
  constructor(){ balanceOf[msg.sender] = 1e27; }
  function transfer(address to, uint256 a) external returns (bool){ require(balanceOf[msg.sender] >= a, "bal"); balanceOf[msg.sender]-=a; balanceOf[to]+=a; return true; }
  function approve(address s, uint256 a) external returns (bool){ allowance[msg.sender][s]=a; return true; }
  function transferFrom(address f, address t, uint256 a) external returns (bool){ require(allowance[f][msg.sender] >= a, "allow"); require(balanceOf[f] >= a, "bal"); allowance[f][msg.sender]-=a; balanceOf[f]-=a; balanceOf[t]+=a; return true; } }`;
const find = p => { try { return { contents: fs.readFileSync('node_modules/' + p, 'utf8') }; } catch { return { error: 'not found' }; } };
const out = JSON.parse(solc.compile(JSON.stringify({ language:'Solidity', sources:{ 'P.sol':{content:src}, 'T.sol':{content:tok} }, settings:{ optimizer:{enabled:true,runs:200}, outputSelection:{'*':{'*':['abi','evm.bytecode.object']}} } }), { import: find }));
const errs = (out.errors||[]).filter(e=>e.severity==='error'); if (errs.length){ console.log(errs.map(e=>e.formattedMessage).join('\n')); process.exit(1); }
const P = out.contracts['P.sol'].SeasonPrizePool, T = out.contracts['T.sol'].Tok;
const g = ganache.provider({ chain:{ chainId:943 }, wallet:{ totalAccounts:8, defaultBalance:1e6 }, logging:{ quiet:true } });
const pr = new ethers.BrowserProvider(g); const S = await Promise.all([0,1,2,3,4,5,6,7].map(i=>pr.getSigner(i))); const own = S[0], players = S.slice(1, 6), outsider = S[6];
const tk = await new ethers.ContractFactory(T.abi, T.evm.bytecode.object, own).deploy(); await tk.waitForDeployment();
const pool = await new ethers.ContractFactory(P.abi, P.evm.bytecode.object, own).deploy(await tk.getAddress()); await pool.waitForDeployment();
const PA = await pool.getAddress(), E = 10n**18n, GAS = { gasLimit: 500000 }, f = x => ethers.formatEther(x);
const ev = pool.interface.getEvent('Entered'); console.log('Entered topic', ev.topicHash, '| enter selector', pool.interface.getFunction('enter').selector, '| claim selector', pool.interface.getFunction('claim').selector);
// 5 players each enter season 1 with 32,000 GPLS
for (const p of players){ await (await tk.transfer(p.address, 40000n*E)).wait(); await (await tk.connect(p).approve(PA, 32000n*E)).wait();
  const r = await (await pool.connect(p).enter(1, 2, 32000n*E, GAS)).wait(); if (p === players[0]) console.log('Entered log topics', r.logs.find(l=>l.address===PA).topics.length, 'season topic', r.logs.find(l=>l.address===PA).topics[1]); }
console.log('season 1 entries', f(await pool.entries(1)), '| pool holds', f(await tk.balanceOf(PA)));
// server: 5 ranked players, 10-way split scaled to 5
const shares = [30,20,12,9,7,6,5,4,4,3], amounts = split(160000n*E, shares, players.length);
console.log('split', amounts.map(f).join(' / '), 'sum', f(amounts.reduce((a,b)=>a+b,0n)));
const rows = players.map((p, i) => ({ player: p.address, amount: amounts[i] }));
const { root, proofs } = build(b => ethers.getBytes(ethers.keccak256(b)), 1, rows);
const dl = Math.floor(Date.now()/1000) + 30*86400;
await (await pool.publishSeason(1, root, 160000n*E, dl, GAS)).wait();
for (let i = 0; i < players.length; i++){ const before = await tk.balanceOf(players[i].address);
  await (await pool.connect(players[i]).claim(1, amounts[i], proofs[i], GAS)).wait(); console.log(`player ${i+1} claimed`, f(await tk.balanceOf(players[i].address) - before)); }
try { await (await pool.connect(players[0]).claim(1, amounts[0], proofs[0], GAS)).wait(); console.log('FAIL double claim'); } catch { console.log('double claim blocked: OK'); }
try { await (await pool.connect(outsider).claim(1, amounts[0], proofs[0], GAS)).wait(); console.log('FAIL outsider'); } catch { console.log('outsider with stolen proof blocked: OK'); }
try { await (await pool.publishSeason(2, root, 1n*E, dl, GAS)).wait(); console.log('FAIL overspend'); } catch { console.log('owner cannot publish more than the pool holds: OK'); }
console.log('pool left', f(await tk.balanceOf(PA)), '| owner has no withdraw function:', !pool.interface.fragments.some(x => x.name === 'withdraw'));
process.exit(0);
