import ganache from 'ganache'; import { ethers } from 'ethers'; import fs from 'fs';
const A = JSON.parse(fs.readFileSync('/home/claude/deploypage/artifacts.json'));
const g = ganache.provider({ chain:{ chainId:943, hardfork:'merge' }, wallet:{ totalAccounts:6, defaultBalance:1e6 }, logging:{ quiet:true } });
const pr = new ethers.BrowserProvider(g); const [own, treasury, publisher, buyer, staker] = await Promise.all([0,1,2,3,4].map(i => pr.getSigner(i)));
const E = 10n**18n, f = x => ethers.formatEther(x), dep = async (k, ...args) => { const c = await new ethers.ContractFactory(A[k].abi, A[k].bytecode, own).deploy(...args); await c.waitForDeployment(); const r = await c.deploymentTransaction().wait(); console.log(`deployed ${k} gas ${r.gasUsed}`); return c; };
// the page's sequence
const tok = await dep('TestGPLS'); const T = await tok.getAddress();
console.log('token:', await tok.name(), await tok.symbol(), await tok.decimals());
const pool = await dep('SeasonPrizePool', T); const P = await pool.getAddress();
const game = await dep('GplsGame', T, treasury.address, 1000, 500, 86400); const G = await game.getAddress();
let r = await (await game.setPrizePool(P, 2000)).wait(); console.log('setPrizePool gas', r.gasUsed);
r = await (await pool.setPublisher(publisher.address, 20000n*E, 86400)).wait(); console.log('setPublisher gas', r.gasUsed);
console.log('read back:', { gameToken: await game.gpls() === T, poolToken: await pool.token() === T, prizePool: await game.prizePool() === P, prizeBps: await game.prizeBps(), rewardBps: await game.rewardBps(), publisher: await pool.publisher() === publisher.address, cap: f(await pool.publisherCap()), veto: await pool.vetoDelay(), gameOwner: await game.owner() === own.address, poolOwner: await pool.owner() === own.address });
// money flow: a staker stakes, a buyer pays 1,000
for (const w of [buyer, staker]) await (await tok.transfer(w.address, 100000n*E)).wait();
await (await tok.connect(staker).approve(G, 5000n*E)).wait(); await (await game.connect(staker).stake(5000n*E)).wait();
await (await tok.connect(buyer).approve(G, 1000n*E)).wait();
const id = ethers.encodeBytes32String('founder_pack'); await (await game.connect(buyer).pay(id, 1000n*E)).wait();
console.log('pay 1,000 → treasury', f(await tok.balanceOf(treasury.address)), '| prize pool', f(await tok.balanceOf(P)), '| staker can claim', f(await game.earned(staker.address)));
// ranked entry and a publisher post within its cap
await (await tok.connect(buyer).approve(P, 1000n*E)).wait(); await (await pool.connect(buyer).enter(1, 0, 1000n*E)).wait();
const dl = Math.floor(Date.now()/1000) + 30*86400;
await (await pool.connect(publisher).publishSeason(1, ethers.id('root'), 1100n*E, dl)).wait(); console.log('publisher posted week 1 (1,100 GPLS), claims open after', String((await pool.seasons(1)).claimFrom - BigInt((await pr.getBlock('latest')).timestamp)), 's');
try { await (await pool.connect(publisher).publishSeason(2, ethers.id('x'), 50000n*E, dl)).wait(); console.log('FAIL cap'); } catch { console.log('publisher over its cap: blocked OK'); }
try { await (await game.connect(buyer).setTreasury(buyer.address)).wait(); console.log('FAIL owner'); } catch { console.log('non-owner settings change: blocked OK'); }
process.exit(0);
