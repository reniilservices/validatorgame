# Contract deployment

`/deploy` on the site (deploy.html) deploys both contracts from the owner's own wallet. No keys ever touch a server.

Steps it runs, in order: SeasonPrizePool(token) → GplsGame(token, treasury, rewardBps, penaltyBps, cooldown) →
GplsGame.setPrizePool(pool, prizeBps) → SeasonPrizePool.setPublisher(publisher, weeklyCap, vetoDelay).

- Compiler: solc v0.8.24+commit.e11b9ed9, optimizer on, 200 runs, EVM version `paris`, OpenZeppelin 5.6.1.
- `*.standard-input.json`: upload these to the explorer ("Via Standard Input JSON") to verify.
- Rebuild: `node compile-deploy.mjs` (in a folder with solc 0.8.24 and @openzeppelin/contracts 5.6.1), then reassemble deploy.html from `deploy.template.html`.
- `rehearse.mjs`: the same sequence on a local chain, plus a 1,000 GPLS purchase split check.
- `deploypage-test.mjs`: drives the real page in Chrome with a test wallet and checks everything on-chain.
