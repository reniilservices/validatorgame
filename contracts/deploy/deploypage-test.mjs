// Drives the real deploy page in Chrome, with a test wallet backed by a local chain (chain ID 943).
import ganache from 'ganache'; import { chromium } from 'playwright'; import { spawn } from 'child_process'; import { ethers } from 'ethers'; import fs from 'fs';
const g = ganache.provider({ chain:{ chainId:943, hardfork:'merge' }, wallet:{ totalAccounts:4, defaultBalance:1e6 }, logging:{ quiet:true } });
const accts = await g.request({ method:'eth_accounts', params:[] }); const [owner, treasury, publisher] = accts;
const srv = spawn('python3', ['/home/claude/vt-scripts/cleanserve.py', '8790', '/home/claude/validatorgame/dist']); await new Promise(r => setTimeout(r, 800));
const b = await chromium.launch({ executablePath:'/usr/bin/google-chrome' }); const pg = await b.newPage({ viewport:{ width:1100, height:900 } });
const errs = []; pg.on('pageerror', e => errs.push(String(e)));
await pg.exposeFunction('__rpc', async (method, params) => {
  if (method === 'wallet_switchEthereumChain' || method === 'wallet_addEthereumChain') return null;
  if (method === 'eth_requestAccounts') method = 'eth_accounts';
  try { return { ok: await g.request({ method, params: params || [] }) }; } catch (e) { return { err: e.message }; } });
await pg.addInitScript(() => { window.ethereum = { request: async ({ method, params }) => { const r = await window.__rpc(method, params);
  if (r === null) return null; if (r.err) { const e = new Error(r.err); e.code = -32000; throw e; } return r.ok; }, on(){} };
  window.confirm = () => true; });
await pg.goto('http://127.0.0.1:8790/deploy'); await pg.waitForTimeout(500);
await pg.click('#connect'); await pg.waitForTimeout(1500);
console.log('wallet:', await pg.textContent('#wstatus'), '| log:', await pg.textContent('#log'), '| ethers:', await pg.evaluate('typeof ethers'));
if (!(await pg.textContent('#wstatus'))) { console.log(errs); process.exit(1); }
await pg.click('#mkToken'); await pg.waitForTimeout(2500);
console.log('token check:', await pg.textContent('#tokInfo'));
await pg.fill('#treasury', treasury); await pg.fill('#publisher', publisher); await pg.waitForTimeout(300);
console.log('warnings:', JSON.stringify(await pg.textContent('#setWarn')));
for (let i = 0; i < 4; i++){ const label = await pg.textContent('#runAll'); await pg.click('#runAll'); await pg.waitForTimeout(2500); console.log('ran:', label); }
console.log('steps done:', await pg.$$eval('.step.done', x => x.length), '/ 4 | results shown:', await pg.isVisible('#results'));
const res = JSON.parse(await pg.inputValue('#forClaude')); console.log('for Claude:', res);
// independent check on-chain
const pr = new ethers.BrowserProvider(g); const A = JSON.parse(fs.readFileSync('/home/claude/deploypage/artifacts.json'));
const game = new ethers.Contract(res.checkout, A.GplsGame.abi, pr), pool = new ethers.Contract(res.ranked_pool, A.SeasonPrizePool.abi, pr);
console.log('on-chain:', { gameToken: (await game.gpls()).toLowerCase() === res.token, poolToken: (await pool.token()).toLowerCase() === res.token, treasury: (await game.treasury()).toLowerCase() === treasury, prizePool: (await game.prizePool()).toLowerCase() === res.ranked_pool, prizeBps: Number(await game.prizeBps()), rewardBps: Number(await game.rewardBps()), penalty: Number(await game.penaltyBps()), cooldown: Number(await game.cooldown()), publisher: (await pool.publisher()).toLowerCase() === publisher, cap: ethers.formatEther(await pool.publisherCap()), veto: Number(await pool.vetoDelay()), owner: (await game.owner()).toLowerCase() === owner && (await pool.owner()).toLowerCase() === owner });
// the constructor arguments shown for verification must match what was deployed
const args = await pg.$$eval('#verify .mono', x => x.map(e => e.textContent));
const enc = ethers.AbiCoder.defaultAbiCoder();
console.log('verify args match:', args[0] === enc.encode(['address'], [res.token]).slice(2), args[1] === enc.encode(['address','address','uint256','uint256','uint256'], [res.token, treasury, 1000, 500, 86400]).slice(2));
// reload: progress must survive
await pg.reload(); await pg.click('#connect'); await pg.waitForTimeout(1500);
console.log('after reload, steps done:', await pg.$$eval('.step.done', x => x.length), '| button:', await pg.textContent('#runAll'));
await pg.screenshot({ path:'/tmp/deploy-page.png', fullPage:true });
console.log('page errors:', errs.length ? errs : 'none');
await b.close(); srv.kill(); process.exit(0);
