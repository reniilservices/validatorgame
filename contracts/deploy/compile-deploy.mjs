import solc from 'solc'; import fs from 'fs';
const C = '/home/claude/validatorgame/contracts/';
const testTok = `// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
/// Practice token for a dry run on PulseChain Testnet v4. Anyone can mint 1,000,000 to themselves.
contract TestGPLS is ERC20 {
    constructor() ERC20("Test GPLS", "tGPLS") { _mint(msg.sender, 100_000_000e18); }
    function faucet() external { _mint(msg.sender, 1_000_000e18); }
}`;
const settings = { optimizer:{ enabled:true, runs:200 }, evmVersion:'paris',
  outputSelection:{ '*':{ '*':['abi','evm.bytecode.object'] } } };
const find = p => { try { return { contents: fs.readFileSync('node_modules/' + p, 'utf8') }; } catch { return { error:'not found' }; } };
function compile(name, file, content){
  // gather every imported file so the standard-JSON input is complete for explorer verification
  const sources = {}; const visit = (path, text) => { if (sources[path]) return; sources[path] = { content:text };
    for (const m of text.matchAll(/import\s+(?:\{[^}]*\}\s+from\s+)?"([^"]+)"/g)){ let dep = m[1];
      if (dep.startsWith('.')){ const base = path.split('/').slice(0,-1); for (const part of dep.split('/')){ if (part === '..') base.pop(); else if (part !== '.') base.push(part); } dep = base.join('/'); }
      visit(dep, find(dep).contents); } };
  visit(file, content);
  const input = { language:'Solidity', sources, settings };
  const out = JSON.parse(solc.compile(JSON.stringify(input), { import:find }));
  const errs = (out.errors || []).filter(e => e.severity === 'error'); if (errs.length) throw new Error(errs.map(e => e.formattedMessage).join('\n'));
  const warn = (out.errors || []).filter(e => e.severity === 'warning' && !/node_modules|@openzeppelin/.test(e.sourceLocation?.file || '')); warn.forEach(w => console.log('warning', name, w.message));
  const c = out.contracts[file][name];
  const verify = { ...input, settings:{ ...settings, outputSelection:{ '*':{ '*':['abi','evm.bytecode','evm.deployedBytecode','metadata'] } } } };
  fs.writeFileSync(`/home/claude/deploypage/${name}.standard-input.json`, JSON.stringify(verify));
  return { abi:c.abi, bytecode:'0x' + c.evm.bytecode.object, file, size:c.evm.bytecode.object.length / 2 };
}
const art = {
  compiler: 'v' + solc.version(), optimizerRuns: 200, evmVersion: 'paris',
  SeasonPrizePool: compile('SeasonPrizePool', 'SeasonPrizePool.sol', fs.readFileSync(C + 'SeasonPrizePool.sol', 'utf8')),
  GplsGame: compile('GplsGame', 'GplsGame.sol', fs.readFileSync(C + 'GplsGame.sol', 'utf8')),
  TestGPLS: compile('TestGPLS', 'TestGPLS.sol', testTok),
};
// Cancun opcodes (MCOPY 0x5e, TLOAD 0x5c, TSTORE 0x5d) and PUSH0 (0x5f) would fail on chains without those upgrades; paris emits none.
fs.writeFileSync('/home/claude/deploypage/artifacts.json', JSON.stringify(art));
for (const k of ['SeasonPrizePool','GplsGame','TestGPLS']) console.log(k, art[k].size, 'bytes', '| abi fns', art[k].abi.filter(x=>x.type==='function').length);
console.log(art.compiler);
