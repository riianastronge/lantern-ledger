# Lantern Ledger

**The guestbook where tips pay the author, not the keeper — with a new
lantern season every week.**

An on-chain guestbook for [Gno.land](https://gno.land): sign your name to
light a "lantern", and tip any lantern you like. Tips are forwarded to the
entry's author in the same transaction — the realm never custodies funds.
Every week is a season: the most-tipped lantern wins the week and is
archived on-chain forever.

Built for the Gnome Tavern Hackathon (Gno.land on DoraHacks).

- **Testnet realm:** `gno.land/r/<DEPLOYER_G1_ADDRESS>/lanternledger` — https://onyx.testnets.gno.land/r/<DEPLOYER_G1_ADDRESS>/lanternledger *(placeholder, fill after testnet deploy)*
- **Mainnet realm:** `gno.land/r/<DEPLOYER_G1_ADDRESS>/lanternledger` — https://gno.land/r/<DEPLOYER_G1_ADDRESS>/lanternledger *(placeholder, fill after mainnet deploy)*
- **Demo video:** *(placeholder)*

## What it does

| Function | What happens |
|---|---|
| `Sign(name, message)` | Appends a permanent guestbook entry signed by your wallet. Free; takes no coins. One entry per minute per wallet. |
| `TipEntry(id, note)` | Payable. Attach ugnot with `-send`; the full amount is forwarded to that entry's author immediately and recorded in a public tip ledger. You cannot tip your own lantern. |
| `Render("")` | Landing page: pitch, live stats, current season leader, how to play with copy-paste commands, latest 20 lanterns. |
| `Render("season")` | This week's leaderboard with season end time. |
| `Render("seasons")` | Permanent archive of finished seasons and their crowned winners. |
| `Render("top")` | All-time leaderboard of the most-tipped lanterns. |
| `CurrentSeason()` / `SeasonEndsAt()` / `SeasonTips(s)` / `ArchivedSeasons()` | Season state (season id = weeks since epoch). |
| `Render("<id>")` | One entry with its recent tips and notes. |
| `EntryCount()` / `TipCount()` / `TotalTips()` / `EntryTips(id)` | Read-only stats (amounts in ugnot; 1 GNOT = 1,000,000 ugnot). |

Unlike a plain tip jar that pays one keeper, Lantern Ledger pays the
**author of the entry you liked**, which turns the guestbook into a small
creator-tipping board. Weekly seasons add the recurring decision a plain
guestbook lacks: tip now to flip this week's board, or save it for the
next clean season. Seasons close lazily — the first sign or tip of a new
week archives the old winner on-chain, no keeper or cron required.

## Architecture

```
realm/
  gnomod.toml            module path (set to deployer namespace before deploy)
  lanternledger.gno      state, Sign, TipEntry, stats, helpers
  season.gno             weekly seasons: scores, lazy close, winner archive
  render.gno             landing / season / seasons / top / entry Markdown views
  lanternledger_test.gno unit tests (gno test)
```

- **State** lives in top-level variables (`entries`, `tips`, `totalTips`),
  which Gno persists across transactions automatically.
- **Identity** comes from `cur.Previous().Address()` — never from a
  caller-supplied address parameter.
- **Payments** follow the official Gno pattern: `TipEntry` requires a
  direct user call (`cur.Previous().IsUserCall()`) paired with the
  `unsafe.OriginSend()` envelope check (ugnot only, amount > 0). Only a
  direct `gnokey maketx call` guarantees the attached coins landed at the
  realm; intermediate realms and `maketx run` scripts are refused, which
  closes the phantom-payment bypass. Payout uses a
  `banker.BankerTypeRealmSend` banker minted from `cur`.
- **Effects before interaction:** tip accounting is written before
  `SendCoins`; if the send panics, the whole transaction reverts.
- **Render safety:** user text is passed through
  `gno.land/p/nt/markdown/sanitize/v0` (block text) and a small inline
  escaper (names), so entries cannot inject headings, links, or forms
  into the gnoweb page.
- **Anti-spam:** name ≤ 32 chars, message ≤ 280, tip note ≤ 140, and a
  60-second per-wallet sign cooldown.

## Develop locally

Install the toolchain (`gno`, `gnokey`, `gnodev`) per
https://docs.gno.land/builders/getting-started/ , then from `realm/`:

Verified locally with the Gno toolchain built from source: `gno fmt` clean,
`gno lint` clean, **6/6 tests pass** (sign/render, tip forwarding,
validation/cooldown, GNOT formatting, season leaderboard, season archive
rollover).

```bash
gno fmt ./...
gno lint ./...
gno test ./... -v
gnodev .            # local chain + gnoweb at http://localhost:8888
```

## Deploy

One key signs everything. The deployer address defines the namespace:
`gno.land/r/<your-g1-addr>/lanternledger`. Before deploying, set that path
in `realm/gnomod.toml` (`module = ...`) and `testPkgPath` in the test file.

### Testnet (Onyx, chain ID `onyx-1`)

1. Fund the deployer key from the faucet: https://faucet.gno.land
   (pick the current testnet, paste the `g1...` address).
2. Confirm the balance:

   ```bash
   gnokey query bank/balances/<your-g1-addr> \
     -remote https://rpc.onyx.testnets.gno.land:443
   ```

3. Deploy:

   ```bash
   cd realm
   gnokey maketx addpkg \
     -pkgpath "gno.land/r/<your-g1-addr>/lanternledger" \
     -pkgdir . \
     -gas-fee 5000ugnot -gas-wanted 5000000 \
     -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
     <key-name>
   ```

   Live at `https://onyx.testnets.gno.land/r/<your-g1-addr>/lanternledger`
   a few seconds after `addpkg` (the testnet enables new packages
   asynchronously; if a call says the package is unknown, wait and retry).

### Mainnet (chain ID `gnoland-1`)

Same command with mainnet flags — no faucet; the deployer key must hold
unlocked GNOT (for this hackathon, the organizer's deploy grant):

```bash
cd realm
gnokey maketx addpkg \
  -pkgpath "gno.land/r/<your-g1-addr>/lanternledger" \
  -pkgdir . \
  -gas-fee 5000ugnot -gas-wanted 5000000 \
  -chainid gnoland-1 -remote https://rpc.gno.land:443 \
  <key-name>
```

Live at `https://gno.land/r/<your-g1-addr>/lanternledger`.

> Deploying locks a storage deposit of 100 ugnot per byte of code/state
> on top of the gas fee. Add `-max-deposit <amount>ugnot` to cap it.

## Use it

Sign the guestbook:

```bash
gnokey maketx call \
  -pkgpath "gno.land/r/<your-g1-addr>/lanternledger" \
  -func "Sign" -args "Alice" -args "First lantern in the tavern!" \
  -gas-fee 2000ugnot -gas-wanted 2000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  <key-name>
```

Tip entry 0 with 0.1 GNOT (100000 ugnot):

```bash
gnokey maketx call \
  -pkgpath "gno.land/r/<your-g1-addr>/lanternledger" \
  -func "TipEntry" -args 0 -args "Lovely lantern!" \
  -send 100000ugnot \
  -gas-fee 2000ugnot -gas-wanted 2000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  <key-name>
```

For mainnet, swap `-chainid gnoland-1 -remote https://rpc.gno.land:443`.
You can also call `Sign`/`TipEntry` from the realm's **Actions** tab on
gnoweb with a browser wallet.

## Retention plan (why this realm stays alive)

Seasons are the retention engine: a fresh leaderboard every week gives
authors a reason to share their lantern and tippers a reason to return,
without any off-chain infrastructure. Committed cadence after launch:

- **Weekly**: season rollover is automatic on-chain; we post the crowned
  winner and seed the new season with a fresh lantern + opening tip.
- **Month 1**: themed season prompts (e.g. "best first lantern",
  "tavern jokes") announced in the season's opening entry; Render
  landing updates with the reigning champion.
- **Month 2–3**: per-author profile page (`Render("author/<addr>")`)
  with season wins; tip streaks/badges for repeat tippers.
- **Month 4–6**: season prize pool top-ups from our own GNOT for the
  weekly winner (paid out by us, realm stays non-custodial), plus a
  second realm only if season participation justifies it.

Success metric we will report publicly each month: lanterns lit, tips,
unique authors/tippers, and seasons archived — all readable from the
realm itself, nothing self-reported.

## License

MIT
