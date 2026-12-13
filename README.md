# Validator Tycoon

A 3D isometric idle/tycoon game about running a staking company on a PulseChain-style network.

## What's in here

| Path | What it is | Status |
|---|---|---|
| `index.html` | The whole playable game (Three.js, single file, no build step), with online play via Supabase | **Playable** |
| `chars/*.glb` | 12 Mixamo characters, converted and compressed (512px WebP textures + meshopt), ~0.4–0.75 MB each | Loaded on demand |
| `anims.js` | 32 Mixamo animations packed into one compact module (~1 MB) | Loaded at start |
| `contracts/ValidatorLicence.sol` | ERC-1155 limited-supply cosmetic company licences, paid in PLS | Compiles (solc 0.8.24, OpenZeppelin 5.0.2), not audited or deployed |
| `contracts/TycoonBadges.sol` | Soulbound achievement badges; server signs, player claims | Compiles, not deployed |
| `contracts/SeasonPrizePool.sol` | Stablecoin prize pool with Merkle-proof claims per season | Compiles, not deployed |
| `supabase/schema.sql` | Cloud saves with anti-cheat, guilds, leaderboards, RLS | **Applied** to the live project (run order: schema → multiplayer → 003); game not wired to it yet |
| `supabase/multiplayer.sql` | Public company profiles for the globe, staking between players, guild pools, realtime | **Applied** to the live project |
| `supabase/003_public_stats_invoker_views.sql` | Public stats on profiles; all public views respect row-level security | **Applied** to the live project |

## Game systems (all in `index.html`)

- **Staking:** 32M stake = 1 validator, each needs a node. Own stake + staker delegation + whale.
- **Commission slider** trades profit per staker against how fast stakers arrive.
- **Rewards:** attestation each block, ~10% chance to propose a block for fees. Nothing is burned; the in-game market price moves with sentiment and events (bear market, meme-coin mania).
- **Hardware:** 3 node tiers, upgrade/sell/repair, 4 room eras (Back Room → Multi-Region Campus).
- **Power:** grid outages, UPS (30 blocks), diesel generator (fuel cost + smoke), solar (daytime savings), day/night cycle.
- **Internet:** fibre cuts, 4G backup (patchy), satellite (solid, costs per block).
- **Heat:** cooling levels vs. node heat; overheating multiplies failure rates.
- **Technicians:** walk to broken racks and repair them; 2+ auto-patch network upgrades.
- **Hot backup:** keeps a broken node validating but risks a double-sign **slash**.
- **Events:** outage, fibre cut, meme-coin mania, bridge scare, network upgrade deadline, whale offer + trial, bear market auction, heatwave.
- **Hard Fork prestige:** at 1B lifetime earnings, reset for permanent +25% per fork point.
- **Facility upgrades (real data-centre kit):** raised floor (+25% cooling), hot/cold aisle containment (+35%), precision CRAC units, structured cabling (−20% failures), FM-200 fire suppression (stops fires from overheating or electrical faults), CCTV + biometric access (stops night break-ins), NOC monitoring wall (2× faster repairs, +25% reputation growth), A+B power feeds (no crashes on switchover), automatic transfer switch (instant generator), DDoS protection, UPS lithium upgrades (30/60/120 blocks). All visible in the 3D room.
- **New nodes:** ARM Efficiency Node (heat 1, half power) and Liquid-Cooled Dual Rig (2 validators per rack, Data Hall and up). Validators are now counted in *slots*.
- **Server farms:** up to 5 remote sites in other cities (Colocation Cage 4 slots → Edge Farm 12 → Hyperscale Hall 40). They keep running when HQ power/internet fails but go down in their own city's grid outages; hosting fee per slot. Shown on the globe with dashed links to HQ.
- **Design tab:** floors (dark tiles, data-centre white, epoxy, oak, carbon, neon hex), wall colours, accent lights (incl. rainbow), rack paint, lighting mood, plus decorations: neon company sign, plants, coffee corner, trophy shelf (a cup per badge). Paid once, kept across Hard Forks.
- **Compound:** the room sits on a building plinth inside a walled yard: perimeter wall with razor wire, gate with boom barrier and guard booth, company sign at the gate, driveway, parking with cars, street lamps (lit at night), trees and a road.
- **Door:** real doorway in the left wall; the door swings open when visitors, the whale or the rival walk through.
- **Validator world (simulated):** 32 starting companies in 46 real cities (6 in Nigeria), growing to 90 as new ones join. They grow, propose blocks, get slashed, go offline in regional grid outages, and the weakest go bust in bear markets.
- **Staking with other companies:** put spare coins with any company; earn while they're online, minus their commission (60% of what your own validator would make). If they're slashed you lose 3%; if they go bust your stake is returned. 60-block unbonding.
- **Guilds:** 10 starting guilds, or found your own for 5M (other companies join over time based on your reputation). Members pool coins; every 32M pooled runs one guild validator on members' nodes; rewards split by contribution, minus the guild fee (founder collects it). Guild uptime = share of members online. Guild leaderboard in the Company tab.
- **3D globe (🌍 World button):** dot-matrix Earth, a pin per company at its city (pin colour = guild, height = validators), white ripples for blocks, red for slashes, orange for outages, green when a company joins. Arcs link your guild (or the selected company's guild). Click a pin to view and stake. Players choose a city; real location is never used.
- **Badges, season leaderboard** (top 10 + your rank out of every company), offline earnings (50%, max 8h), local saves.
- **Live chain heartbeat:** polls `https://rpc.pulsechain.com` for real block numbers and gives a +10% bonus per new real block. Blocked inside the claude.ai artifact (no outside network calls); works when hosted on your own domain.

## Online play (Supabase)

The game connects to the Supabase project `ieiluyjwhpjzofvasyck` (URL and publishable key are in `CLOUD` at the top of the online section of `index.html`; the publishable key is meant to be public).

- **Sign-in: wallet only (no email).** Sign-In with Ethereum (EIP-4361) via Supabase `signInWithWeb3`, with installed wallets found through EIP-6963 (Internet Money, Rabby, MetaMask…). The wallet is switched to PulseChain (369) and signs a free message; if the auth server only accepts chain ID 1 in the message, the game signs that instead. Optional WalletConnect QR for phone wallets: set `CLOUD.wcProjectId`. **Play as guest** (anonymous) and **Play offline** still work; a guest who connects a wallet keeps their company.
- **Real PulseChain validators:** wallet players paste validator numbers (or press *Find mine*) in the Company tab. The `validators` Edge Function checks the beacon chain (PublicNode, then g4mm4) and only links validators whose withdrawal credentials point at the signed-in wallet. It rechecks balance and status at most every 6 minutes, treats PulseChain's reward sweeps as payouts (not downtime) and tracks rewards since linking. Linked validators give +2% in-game rewards each while healthy (max +10%), a ⛓️ on the leaderboard, gold globe pins, a HUD chip, a line on the NOC screen and the *Mainnet Operator* badge.
- **Real Backer tiers (provider-neutral):** Bronze 1M, Silver 8M, Gold 32M, Diamond 320M PLS, counted from your own linked validators plus pledges to live guild validator projects. No staking provider is promoted.
- **Guild validator projects:** in a real guild, members start a project (the starter is its operator), pledge PLS amounts (non-binding notes), and the operator links the real validator once it runs. A coordination board only: the game never holds or moves PLS. Live projects give pledgers +2% in-game rewards and the *Co-op Validator* badge.
- **Privacy:** wallet addresses live in `player_wallets` (each player can only read their own row) and are never shown to other players. Linked validators and pledges are public, like the chain itself.
- **Cloud saves:** every 30 seconds and when the tab is hidden, via `submit_save` (rejects impossible progress). On sign-in the newer of cloud/local save wins; another account's local save is never uploaded.
- **Signed in = real players only:** the computer-run companies and guilds are hidden online (stakes with them are returned via unbonding). Offline play keeps the computer-run world.
- **Real players:** your company profile (name, chosen city, validators, reputation, commission, online) is published via `update_company`. Real players appear on the globe (white or guild-coloured pins), in the company list and on the leaderboard with 👤, alongside the computer-run companies.
- **Staking with real players:** `delegate` / `undelegate` run on the server first (coins checked there). Real players staking with *you* add to your total stake and pay you commission.
- **Real guilds:** found (5M coins), join, pool, withdraw and leave; pool changes go through `guild_pool`. Bot guilds still work locally.
- **Offline fallback:** if Supabase or the library CDN can't be reached (e.g. the claude.ai preview), the game runs exactly as before with local saves.

**One-time Supabase settings (dashboard):**
1. Authentication → Sign In / Providers → **Web3 Wallet** → enable **Ethereum**.
2. Authentication → Sign In / Providers → **Email**: turn off (wallet-only sign-in). Keep **Allow anonymous sign-ins** on for guest play.
3. Authentication → URL Configuration → **Site URL** = the live Vercel address (the wallet sign-in message is bound to this domain).

Database migrations: `supabase/schema.sql`, `multiplayer.sql`, `003_public_stats_invoker_views.sql`, `004_wallets_real_validators.sql`. Edge Function: `supabase/functions/validators` (deployed with JWT verification off because it checks the user itself).

**GPLS token (Liberty Launch):** GPLS is created on Liberty Launch (`launchpad.libertyswap.finance`): 1B fixed supply, 82% sold on a bonding curve, graduates to LibertySwap V3 at 192M PLS with liquidity locked forever, and the creator gets no tokens. The game never mints or sells GPLS. Players buy it there and spend it in the Company tab: the wallet sends an ERC-20 transfer to the treasury, and the `gpls` Edge Function checks the receipt on PulseChain (right token, from the player's wallet, to the treasury, at least the price, each transaction used once) before recording it in `gpls_purchases`. Items: Founder Pack (chrome racks, obsidian walls, PulseChain-pink accent, Founder badge), Night Shift Contract (16 h offline earnings), Crew Bunk (+1 technician). Before GPLS graduates, transfers are locked, so payments show a clear "unlocks at graduation" message.
- Switch it on after launch, in the Supabase table editor: `gpls_config` → set `token` (the GPLS contract address, lowercase) and `treasury` (lowercase; a multisig is best), optionally `buy_url` (the token's Liberty Launch page) and `season_prize_gpls`. Edit prices in `gpls_shop`. No new upload needed.
- Migration `supabase/005_gpls.sql`; function `supabase/functions/gpls` (JWT verification off; it checks the user itself); unit test in `supabase/functions/gpls/test`.
- **GplsGame contract** (`contracts/GplsGame.sol`, tested in `contracts/test/gplsgame-rewards-sim.mjs`): `pay(item, amount)` splits each purchase on-chain between the stakers' pool and the treasury, and emits `Purchase(player, item, amount)`; `rewardBps` of each purchase goes to a stakers' reward pool split by stake size (MasterChef-style, `earned` / `claim`; rewards come only from purchases, no minting); `stake` / `requestUnstake` / `withdraw` lock GPLS with a cooldown ≤ 30 days, and the owner can't move staked GPLS or rewards. Deploy it after GPLS graduates (constructor: GPLS address, treasury, stakers' share `1000` = 10% (max 50%), penalty `500` = 5%, cooldown `86400` = 24 hours). Tests: `contracts/test/gplsgame-rewards-sim.mjs`, then put its address in `gpls_config.checkout`. The game then approves exactly the price and pays through the contract, and the server verifies the `Purchase` event (migration `006_gpls_game.sql`).
- **Staking boost, any amount** (`gpls_config.stake_boost`, default `{"k":0.05,"max":25}`): income boost % = min(25, 0.05 × √GPLS staked), e.g. 100 → +0.5%, 1,000 → +1.6%, 10,000 → +5%, 100,000 → +15.8%, capped at +25% from 250,000.
- **Shop switch:** `gpls_config.shop_open` (default **true**; the shop still only works once `token` and `treasury` are set). Set it to false to pause all GPLS sales: the game then shows prices without buy buttons and the server refuses new sales.
- **Buying coins** (migration `007_coin_packs_boosts.sql`): players swap any amount of GPLS (minimum 1) for coins at `gpls_config.coins_per_gpls` (default **1000**, i.e. 5,000 GPLS = 5M coins). The server records the coins at the rate in force (`gpls_purchases.coins_granted`), so changing the rate never changes past purchases. Overclock (`boost_24h`) adds +50% income for 24 h real time and stacks. Each verified transaction is credited once (`S.gplsCredited`). Bought coins are subtracted from ranking net worth on the server (`submit_save`) and in the game's leaderboard; the deduction fades to zero over 24 h after each purchase, so buying can't put anyone on top but buyers aren't stuck at the bottom.
- **Setting the rate after launch:** decide what one rack should cost in GPLS. A Rack Server costs 2.5M coins, so if it should cost 100 GPLS, set `coins_per_gpls` to 25000. Set CEO, item and boost prices (`gpls_shop.price_gpls`) the same way, then flip `shop_open` to true.
- **Unstaking:** free after a 24-hour wait, or instant with a 5% penalty to the treasury (`instantUnstake`, penalty capped at 20%). Constructor: `(GPLS, treasury, 1000 stakers, 500 penalty, 86400 cooldown)`.
- **CEOs:** six characters, each with a skill: Mei (repairs ×2 faster), Zainab (+15% stakers), Daniel (+5% rewards), Priya (half the security incidents), Kai (hardware −10%), Lars (outages and fiber cuts 30% shorter). The first CEO is free; others are `ceo_<key>` items in `gpls_shop`. Only the CEO at the desk uses their skill. Old saves keep their chosen CEO free.
- The top-bar "Sim market" index is the game's simulated market, deliberately not shown in dollars so it can't be mistaken for GPLS's price.

**Community staking pool (draft):** `contracts/TycoonStakingPool.sol` + `docs/STAKING_POOL.md`: any-amount pooling into real validators at a 3% reward fee (5% cap). Unaudited, refuses to deploy on mainnet; simulation in `contracts/test/pool-sim.mjs`.

**Deploy:** Vercel → Add New → Project → import `reniilservices/validatorgame`, framework *Other*, no build command. Every push to `main` redeploys.

## Run it locally

Any static server works:

```bash
npx serve .        # or: python -m http.server
```

## Deploy (Vercel)

Drop the folder into a Vercel project (framework: "Other"). No build command needed.

## Next steps

1. **Cast (done):** technicians Bogdan, Kwame, Diego, Amara (hired in that order); CEO at the desk (Mei, Zainab, Daniel or Priya, picked in the Company tab); the whale Maximus Vane (sunglasses and gold chain added in code); rival CEO Victor Crane at season end; visitors Kai and Lars; Bogdan digging during fibre cuts. Display names are original; the model files keep their source names (`chars/pete.glb` etc.). Characters only download when they first appear. If the asset files are missing, the game falls back to simple figures.
   - To add a character: convert the Mixamo FBX with `FBX2glTF --binary`, then `gltf-transform optimize in.glb chars/<name>.glb --texture-compress webp --texture-size 512 --compress meshopt`, and add its key to the cast lists in `index.html`.
   - Bone names are normalised in code (`mixamorig:`, `mixamorig1:` … all become plain names), and each character's hip height is scaled so every animation fits every rig.
2. **Supabase:** run `schema.sql`, add Supabase Auth, and call `submit_save(state)` every 30s instead of `localStorage`. Compute offline earnings server-side.
3. **Real players (guilds, staking with others, the globe):** run `multiplayer.sql`. Every interaction with other companies already goes through the `NET` object in `index.html`, so only its methods change:
   - `NET.companies()` → `select * from world_companies` (subscribe to realtime on `players` for live pins)
   - `NET.guilds()` → `select * from guild_pools`
   - `NET.delegate / undelegate` → `rpc('delegate' | 'undelegate', { p_company, p_amount })`
   - `NET.joinGuild / leaveGuild / foundGuild` → insert/delete in `guild_members`, insert in `guilds`; pool changes → `rpc('guild_pool', { p_delta })`
   - every 30s: `rpc('update_company', …)` with your city, validators, reputation, commission and online state
   - Keep the simulated companies as "bots" while the player count is small, so the world never looks empty.
4. **Contracts:** test on PulseChain testnet v4 with Hardhat or Foundry, get an audit, then deploy to chain ID 369. Wire `wagmi`/`viem` for wallet connect. Use bridged USDC/DAI for the prize pool.
5. **Legal:** keep entry free and prizes skill-based. Get Nigerian legal advice (ISA 2025 treats digital assets, including NFTs, as securities) before selling licences or running a prize pool.

## Cities, privacy and terms

- 51 player cities, listed A–Z (Accra → Zurich), with a strong U.S. lineup (Atlanta, Austin, Boston, Chicago, Dallas, Denver, Las Vegas, Los Angeles, Miami, New York, Phoenix, San Francisco, Seattle, Washington DC). Lagos is the only Nigerian city; old saves in removed cities are moved automatically.
- `privacy.html` and `terms.html` are linked from the sign-in box, the Company tab and the help screen. **Before launch, replace `[Operator name]`, `[contact email]`, `[State]` and `[County, State]` in both files.**

## Visiting other companies

Open any company in the Network tab (or from the globe) and press **👀 Visit server room** to walk around their room, read-only. Your own company keeps running and catches up when you return.

- Real players publish a small room snapshot on each cloud sync: room size, nodes and their state, CEO, technicians, power/network kit, facility upgrades and decorations. No coins, stakes or wallet. Migration `008_rooms.sql` adds `players.room`, `publish_room` (signed-in, size-limited, one write per 20 s) and `get_room` (anyone can read).
- Computer-run companies, and players who haven't synced a room yet, get a room built from their public stats (same room on every visit).
- The game cleans every value from the network before drawing it.

## No burn in the game

The game contract doesn't burn GPLS. Liberty Launch already burns 1% of every buy and sell while GPLS is on its bonding curve (about 0.8% of supply in a typical launch). That burn stops at graduation, which is when the game starts taking GPLS. After graduation anyone can still burn their own tokens with Liberty Launch's manual burn, so the treasury can hold one-off community burns if it ever wants to. The simulated chain inside the game doesn't burn fees either.

## Website layout

- `/` is the landing page (`index.html`): trailer, features, CEOs, GPLS token info with calculators, live leaderboard and FAQ.
- `/play` is the game (`play.html`). Hosted on Cloudflare: `/play`, `/terms` and `/privacy` work without `.html`. `build.sh` copies only the website into `dist/` (contracts, supabase and docs stay private); `_headers` sets caching; `wrangler.jsonc` is the Cloudflare Worker `validatorgame` (custom domains validatortycoon.xyz + www) (build `sh build.sh`, deploy `npx wrangler deploy`). For Cloudflare Pages use build `sh build.sh`, output `dist`.
- The landing page reads live data with the publishable key: `gpls_config` (token address, buy link, coin rate, staking boost), `gpls_shop` (prices), `world_companies` and `leaderboard`. Anything it can't read falls back to the built-in text.
- When GPLS launches, set `gpls_config.token` (and `buy_url`) and the page switches from "Launching soon" to the contract address and a Buy button.
- Images in `img/` and `trailer.mp4` (720p web cut) come from the trailer scripts.

## Ranked seasons (GPLS entry, prize pool)

Optional weekly seasons for real players. Free play is unchanged; the old in-game hourly season is now the "practice season".

- **Entry fee:** set in coins (`gpls_config.ranked_fee_coins`, default 32M, one validator's stake) and paid in GPLS at the fixed ratio: 32,000 GPLS.
- **Prize money:** players pay `SeasonPrizePool.enter(season, amount)`. 100% of entry fees stay in the contract as that season's prize. Anyone can add more with `fund`. The owner has no withdraw: GPLS only leaves through winners' `claim`, and unclaimed prizes roll back into the pool after the claim window.
- **Ranking:** growth in net worth during the season (end minus net worth when you entered). `submit_save` already leaves bought coins out, so buying can't climb the board. Top 10 split the pot 30/20/12/9/7/6/5/4/4/3 % (`ranked_shares`); with fewer players the used shares are scaled up.
- **Dates:** global weekly seasons starting Monday 00:00 UTC (`ranked_anchor` 2026-12-14, `ranked_days` 7).

Setup after GPLS graduates:
1. Deploy `contracts/SeasonPrizePool.sol` with the GPLS address (constructor `token`). Make a multisig the owner.
2. Apply `supabase/009_ranked_seasons.sql`, deploy `supabase/functions/ranked` (`--no-verify-jwt`; it checks users itself), and set the secret `RANKED_ADMIN_KEY`.
3. Set `gpls_config.ranked_pool` to the contract address (lowercase).
4. Each Monday close last week's season: `POST /functions/v1/ranked` with header `x-admin-key` and body `{"action":"close","season":N}`. It returns the Merkle root and total. Then call `publishSeason(N, root, total, deadline)` from the owner wallet, and winners can claim in the game (Company tab).

Tests: `contracts/test/prizepool-test.mjs` (contract + Merkle claims on a local chain), the `ranked` function was tested against a fake database for wrong payments, reused transactions, season checks, ranking and closing.

Legal: paid-entry prize contests are restricted in some US states and countries. The Terms limit entry to adults where it's lawful; get a lawyer's view before opening ranked seasons.

## Prices are set in coins, not from GPLS's market price

Every GPLS price is set in in-game coins and converted at a fixed **1 GPLS = 1,000 coins** (migration `010_prices_in_coins.sql` locks `coins_per_gpls` at 1000). Edit `gpls_shop.price_coins` to change a price; `price_gpls` is worked out automatically. Nothing reads GPLS's market price, so prices don't move when GPLS goes up or down: a 1M-coin item is always 1,000 GPLS.

## Free GPLS rewards and automatic weekly payouts

**Money in:** `GplsGame.setPrizePool(pool, 2000)` sends 20% of every GPLS purchase straight to the rewards pool (SeasonPrizePool). Split per purchase: 10% stakers, 20% rewards pool, 70% treasury. Ranked entry fees also sit in the pool. The treasury can top it up by sending GPLS to the pool address.

**Free ways to earn** (migration `011_free_rewards_auto_payouts.sql`, all amounts in coins at 1 GPLS = 1,000 coins, editable in `gpls_config`):
- Free weekly prize: 10M coins (10,000 GPLS) for the 10 wallet players who grow most that week (`free_prize_coins`, `free_shares`). Growth counts from a Monday snapshot (or from when you join mid-week).
- Achievements, once per player and once per wallet (`achievements`): Server Rack Room 50 · Data Hall 250 · Campus 1,000 · 100 outages 100 · 500 blocks proposed 100 · 7-day streak 100 · first real validator 250 GPLS. Judged from the server's copy of the save and the server's own play-day log.
- Real validators: 100 GPLS per healthy linked validator per week, up to 10 (`validator_reward_coins`, `validator_reward_max`). The weekly job re-checks each one on the beacon chain (active, not slashed, full 32M PLS).
- Anti-bot: wallet only, account ≥ 7 days old, ≥ 3 days played that week (`min_account_days`, `min_active_days`); each achievement once per wallet.
- Budget: at most `free_spend_pct` (20%) of the pool's free money per week (free money = pool balance − promised payouts − ranked entry fees not yet paid). Priority: achievements (paid in full or wait), then validator rewards (shrink to fit), then the free prize (gets what's left).

**Automatic payouts:** every Monday 00:10 UTC pg_cron calls the `ranked` function (`close_due`). It closes every finished week, combines ranked prizes and free rewards into one amount per wallet, builds the Merkle tree and publishes it to the pool with the **publisher key**. It also retries failed publishes and catches up missed weeks. Players claim in the game (Company tab → Earn GPLS free).

Safety: the publisher key can only publish; it can't move GPLS. It can't publish more than a week's entry fees plus `publisherCap`. Its results only open for claims after `vetoDelay` (24 h), and in that window the owner (multisig) can `cancelSeason`. Unclaimed rewards return to the pool after 30 days (anyone can call `sweep`).

Setup:
1. Make a new wallet for the publisher, fund it with a little PLS for gas, and set it in Supabase secrets as `PUBLISHER_KEY`. Also set `RANKED_ADMIN_KEY` (any long random string).
2. From the pool owner: `setPublisher(<publisher address>, <cap in wei, e.g. 50,000 GPLS>, 86400)`.
3. From the GplsGame owner: `setPrizePool(<pool address>, 2000)`.
4. Apply migration 011 and deploy the `ranked` function (`--no-verify-jwt`), then run the `cron.schedule` block at the end of migration 011 (needs the pg_cron and pg_net extensions).
5. Watch each Monday's result in the `seasons` table (`publish_tx`, `publish_error`). To stop a wrong week, call `cancelSeason(week)` from the owner within 24 hours, fix, and run `close` for that week again after deleting its rows in `payouts` and `seasons`.

Tests: `contracts/test/rewards-test.mjs` (purchase split, publisher cap, veto, claims, sweep on a local chain) and `supabase/functions/ranked/test-weekly.mjs` (eligibility, bots, achievements, validators, budget, Merkle tree, publish retry).

## Audit fixes (Dec 2026)

- **Save checks (`012_save_checks.sql`):** every save is checked against the previous one and real time (4 blocks a second at most). Counted earnings can't grow faster than the most validators the player has paid for (judged from server-counted coins), each at 40,000 coins a block, times the Hard Fork bonus; anything above is not counted, but the save is kept so honest players are never stuck. Hard Fork points only rise at a real fork. Room size, outage and block counters are clamped the same way. The server keeps its own totals: `players.earned_total` (rankings), `saves.v_era`, `v_outages`, `v_proposed` (achievements). A first save starts them at zero.
- **Rankings use earnings, not net worth:** free weekly prize and ranked leagues rank by `earned_total` growth. Editing coins, selling assets or buying coins can't move anyone up.
- **Stakers qualify:** a wallet with at least `min_stake_coins` (100,000 coins = 100 GPLS) staked in GplsGame qualifies for all free rewards without the account-age and days-played checks. Set it to 0 to let any stake count (bots could then qualify with dust).
- **Anti-bot for achievements:** non-stakers also need `min_wallet_txs` (5) PulseChain transactions on their wallet.
- **Ranked leagues:** Bronze 1M coins (1,000 GPLS), Silver 8M (8,000), Gold 32M (32,000) — `gpls_config.ranked_leagues`. Each league has its own pot (`SeasonPrizePool.leagueEntries`), `enter(season, league, amount)`.
- **Alerts:** set `TELEGRAM_BOT_TOKEN` + `TELEGRAM_CHAT_ID` and/or `ALERT_WEBHOOK_URL` (Discord-style) as function secrets. Each Monday run sends what was posted, the total and the `cancelSeason` reminder, or the error.
- **Contracts:** SeasonPrizePool uses two-step ownership (Ownable2Step); GplsGame sends all GPLS through one safe-transfer helper and logs ownership offers. Unused contracts moved to `contracts/archive/`.
- **Known limit:** the game runs in the browser, so a cheater can still play at the best possible honest rate. Full protection would need the server to run the game itself. A staker can also stake just before a big purchase to share in it; that only dilutes other stakers' reward, nobody loses GPLS.

### Launch checklist (things code can't do)
1. Restore GitHub push access; connect the game's own Supabase account; apply migrations 005–012; deploy `gpls`, `ranked` and `validators`.
2. Legal review: staking reward share, ranked entry fees, free rewards, US state contest rules. Fill the placeholders in `terms.html` (operator name, contact email, state, county).
3. Outside review of `GplsGame.sol` and `SeasonPrizePool.sol`; deploy with a multisig owner.
4. Plan the Liberty Launch campaign: no GPLS feature works until graduation (192M PLS).
5. Seed the rewards pool (buy GPLS on the curve and send it to the pool), or announce that free rewards start after the first purchases.
6. Each month, compare GPLS's price with item prices; change coin prices in `gpls_shop.price_coins`, never the 1,000-coin ratio.

## Live on PulseChain (chain 369)

| | Address |
|---|---|
| GPLS token (Liberty Launch) | `0xe9cdc533173737c752effd7214f3c7f7ebca7707` |
| GplsGame (checkout + staking), verified | `0x736b33a7706823d480b122b426efe5ec728ae260` |
| SeasonPrizePool, verified | `0xf51bfe85be3be951c331cd62a6ed88fa59d945a7` |
| Treasury | `0xe8d918734fc5bd5677633c2f90e5a84a4f5fbd83` |
| Publisher (weekly payouts) | `0x184671698eb1b136ca86b9f56699680f74dcdce9` |
| Owner of both contracts | `0x306327b3d6188183cb23eaa9d2252ab79aa9116c` |

Settings: stakers 10%, prize pool 20%, treasury 70%; instant-unstake penalty 5%; unstake wait 24 h; publisher weekly limit 20,000 GPLS; cancel window 24 h. Explorer: https://api.scan.pulsechain.com
